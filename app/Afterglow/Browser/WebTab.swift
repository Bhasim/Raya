@preconcurrency import WebKit
import AVFoundation
import CoreImage
import Metal
import UIKit

/// One browser tab: a WKWebView kept in the window behind the Metal view (WebKit draws nothing
/// for a view outside a window), its page snapshotted into a Metal texture for the window in the
/// scene. Private tabs use a non-persistent data store and leave no history.
@MainActor
final class WebTab: NSObject, WKNavigationDelegate, WKUIDelegate {
    let id = UUID()
    let webView: WKWebView
    let isPrivate: Bool
    private(set) var texture: MTLTexture?
    private(set) var title = ""
    private(set) var url: URL?
    private(set) var pageSize = CGSize(width: 1280, height: 800)
    private var buffer: [UInt8] = []
    private var snapshotCount = 0
    private var snapshotMs: Double = 0
    private var lastLog: Double = 0
    private let device: MTLDevice
    /// Called when the page's URL or title changes.
    var onChange: ((WebTab) -> Void)?
    /// The site a tab opened from a site icon belongs to (an app's page: WhatsApp, YouTube...):
    /// it never leaves that site; a link to another site opens in a new tab (phone round 13,
    /// a stray search took WhatsApp's tab and it never came back).
    var pinnedSite: URL?
    /// A link in a pinned tab to another site, to be opened elsewhere.
    var onOpenElsewhere: ((URL) -> Void)?

    /// The registrable part of a host, roughly: the last two labels (m.youtube.com: youtube.com).
    static func baseDomain(_ host: String) -> String {
        host.lowercased().split(separator: ".").suffix(2).joined(separator: ".")
    }

    /// Whether `url` is on this tab's pinned site (always, for a tab with none).
    func isOnPinnedSite(_ url: URL) -> Bool {
        guard let site = pinnedSite?.host, let host = url.host else { return true }
        return Self.baseDomain(host) == Self.baseDomain(site)
    }

    static func configuration(private isPrivate: Bool, userScripts: [WKUserScript], handler: WKScriptMessageHandler?, handlerNames: [String]) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = isPrivate ? .nonPersistent() : .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = false
        let controller = WKUserContentController()
        for script in userScripts { controller.addUserScript(script) }
        if let handler { for name in handlerNames { controller.add(handler, name: name) } }
        configuration.userContentController = controller
        return configuration
    }

    /// 0-1 while a page loads, 1 when it is done; the chrome shows a loading pill under 1.
    private(set) var progress: Double = 1
    private var progressObservation: NSKeyValueObservation?

    init(device: MTLDevice, isPrivate: Bool, configuration: WKWebViewConfiguration, pageSize: CGSize) {
        self.device = device
        self.isPrivate = isPrivate
        self.pageSize = pageSize
        webView = WKWebView(frame: CGRect(origin: .zero, size: pageSize), configuration: configuration)
        webView.layer.anchorPoint = .zero
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = true
        webView.backgroundColor = .white
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsBackForwardNavigationGestures = false
        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated { guard let self else { return }; self.progress = view.isLoading ? view.estimatedProgress : 1; self.onChange?(self) }
        }
        webView.customUserAgent = Self.phoneUserAgent
    }

    /// Safari on an iPhone, which pages are laid out for.
    static let phoneUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1 Afterglow"
    /// Sites that turn phones away and work as on a computer: the tab switches to the computer's
    /// user agent there and back after (phone round 12, WhatsApp Web typed into the bar).
    private static let computerHosts: Set<String> = ["web.whatsapp.com"]
    private var computerForHost = false

    func load(_ url: URL) {
        webView.load(URLRequest(url: url))
    }

    /// See-through for an AR session, over the app's passthrough; back to white paper after.
    func setTransparent(_ clear: Bool) {
        webView.isOpaque = !clear
        webView.backgroundColor = clear ? .clear : .white
        webView.scrollView.backgroundColor = clear ? .clear : .white
    }

    /// The layout size for a text scale: the page's size over the scale.
    func setTextScale(percent: Int) {
        // Never below 100%: under it the page is laid out wider than the window and its picture
        // grows with the square (four times at 50%), and YouTube's page was ended by iOS for its
        // memory as soon as a video played, leaving it white (phone round 13).
        let zoom = max(CGFloat(percent) / 100, 1)
        webView.frame = CGRect(origin: .zero, size: CGSize(width: pageSize.width / zoom, height: pageSize.height / zoom))
        webView.pageZoom = 1
    }

    /// Asks WebKit for the next picture of the page (`takeSnapshot`, rendered by the web process
    /// off the main thread; `drawHierarchy` cost the frame loop 145 ms a time) and uploads it when
    /// it lands. One in flight at a time.
    private var snapshotting = false

    /// Whether a video is playing in the page (asked of the page once a second). Neither
    /// takeSnapshot nor drawHierarchy sees a playing video (its layer is composited out of
    /// process, so the picture stays black while the sound goes on: phone round 6, 2026-12-04).
    /// While one plays, the page draws the video's current frame into a canvas and hands it over
    /// as a JPEG with where it sits, and the frame is painted over the page picture.
    private var videoPlaying = false
    private var videoCheckedAt: Double = 0
    private var videoFrame: CGImage?
    private var videoRect = CGRect.zero
    private var videoViewportWidth: Double = 1
    private var grabbingVideo = false
    private var videoErrorLogged = false

    private func checkVideo() {
        let now = CACurrentMediaTime()
        guard now - videoCheckedAt >= 1 else { return }
        videoCheckedAt = now
        // Playing = not paused and not ended. readyState is left out: it fell under 3 a second
        // into every video while the sound went on, which stopped the frame copy (phone round 7).
        webView.evaluateJavaScript("(() => { const vs = [...document.querySelectorAll('video')]; const p = vs.filter(v => !v.ended && v.videoWidth > 0 && (!v.paused || v.currentTime > 0) && v.getBoundingClientRect().width > 0); window.__agVideoState = vs.map(v => `rs${v.readyState} t${v.currentTime.toFixed(1)} ${v.videoWidth}x${v.videoHeight}${v.paused ? ' paused' : ''}${v.muted ? ' muted' : ''}${v.volume < 1 ? ' vol' + v.volume.toFixed(2) : ''}`).join(', '); return p.length > 0 })()") { [weak self] result, _ in
            MainActor.assumeIsolated {
                let playing = result as? Bool ?? false
                if playing, let self { self.logVideoState() }
                guard let self, playing != self.videoPlaying else { return }
                self.videoPlaying = playing
                if !playing { self.videoFrame = nil; self.stopNative() }
                log("[WebXR] Video \(playing ? "on screen: copying its frames over the page" : "gone")")
            }
        }
    }

    private var videoStateLoggedAt: Double = 0
    private var framesSinceLog = 0
    private func logVideoState() {
        let now = CACurrentMediaTime()
        guard now - videoStateLoggedAt >= 3 else { return }
        videoStateLoggedAt = now
        let frames = framesSinceLog
        framesSinceLog = 0
        webView.evaluateJavaScript("window.__agVideoState || ''") { result, _ in
            MainActor.assumeIsolated { log("[WebXR] Video state: \(result as? String ?? "?"); \(frames) frames copied in 3 s") }
        }
    }

    /// The largest playing video on screen, drawn at up to 720 px wide: its JPEG and the rect
    /// its picture fills (object-fit contain) in CSS pixels of the viewport.
    private static let grabVideoScript = """
    (() => {
      const vs = [...document.querySelectorAll('video')].filter(v => !v.ended && v.readyState >= 2 && v.videoWidth > 0 && v.getBoundingClientRect().width > 0);
      if (!vs.length) return null;
      let v = vs[0], best = 0;
      for (const c of vs) { const r = c.getBoundingClientRect(); if (r.width * r.height > best) { best = r.width * r.height; v = c; } }
      const r = v.getBoundingClientRect();
      const ar = v.videoWidth / v.videoHeight;
      let w = r.width, h = r.width / ar;
      if (h > r.height) { h = r.height; w = h * ar; }
      const x = r.left + (r.width - w) / 2, y = r.top + (r.height - h) / 2;
      const cw = Math.min(720, v.videoWidth), ch = Math.round(cw / ar);
      const c = window.__agVideoCanvas || (window.__agVideoCanvas = document.createElement('canvas'));
      if (c.width !== cw || c.height !== ch) { c.width = cw; c.height = ch; }
      try {
        c.getContext('2d').drawImage(v, 0, 0, cw, ch);
        return { d: c.toDataURL('image/jpeg', 0.72), x, y, w, h, vw: window.innerWidth };
      } catch (e) {
        return { e: String(e), src: v.currentSrc || v.src || '', t: v.currentTime, paused: v.paused, rate: v.playbackRate, x, y, w, h, vw: window.innerWidth };
      }
    })()
    """

    // MARK: The silent player for videos the page may not read

    private var nativePlayer: AVPlayer?
    private var nativeOutput: AVPlayerItemVideoOutput?
    private var nativeSource = ""
    private var nativeStatusLogged = false
    private let ciContext = CIContext()

    private func followNatively(src: String, time: Double, paused: Bool, rate: Double) {
        guard let url = URL(string: src), url.scheme == "https" || url.scheme == "http" else {
            if src != nativeSource { nativeSource = src; log("[WebXR] Video source not playable here: \(src.prefix(40))") }
            return
        }
        if src != nativeSource || (nativePlayer == nil && !nativeFetching) {
            stopNative()
            nativeSource = src
            nativeFetching = true
            nativeStatusLogged = false
            // The video's server answers only a request that comes from the page (TikTok's said
            // "You do not have permission" to the player): AVPlayer streams it through
            // WebVideoLoader, which fetches each piece with the page's address as referrer, its
            // cookies and its user agent (phone rounds 9 and 10).
            let page = webView.url?.absoluteString ?? ""
            let agent = webView.customUserAgent
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                MainActor.assumeIsolated {
                    guard let self, self.nativeSource == src else { return }
                    var headers: [String: String] = [:]
                    if !page.isEmpty { headers["Referer"] = page }
                    if let agent { headers["User-Agent"] = agent }
                    let host = url.host ?? ""
                    let mine = cookies.filter { host.hasSuffix($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) }
                    for (k, v) in HTTPCookie.requestHeaderFields(with: mine) { headers[k] = v }
                    let loader = WebVideoLoader(realURL: url, headers: headers)
                    guard let assetURL = loader.assetURL else { return }
                    let asset = AVURLAsset(url: assetURL)
                    asset.resourceLoader.setDelegate(loader, queue: loader.queue)
                    self.nativeLoader = loader
                    self.startNative(item: AVPlayerItem(asset: asset))
                    log("[WebXR] Streaming the video to play it here: \(host)")
                }
            }
            return
        }
        guard let player = nativePlayer, let item = player.currentItem, let output = nativeOutput else { return }
        if item.status == .failed {
            if !nativeStatusLogged { nativeStatusLogged = true; log("[WebXR] The video would not play here: \(item.error?.localizedDescription ?? "?")") }
            return
        }
        // In step with the page: same pause, same rate, within a third of a second.
        let wanted = paused ? 0 : Float(rate > 0 ? rate : 1)
        if player.rate != wanted { player.rate = wanted }
        // Re-sync only when well apart and not already seeking: seeking on every frame kept the
        // player from ever playing on (one frame in three seconds, phone round 10).
        let now = player.currentTime().seconds
        if !nativeSeeking, CACurrentMediaTime() - nativeSeekAt > 1, !now.isFinite || abs(now - time) > 0.6 {
            nativeSeeking = true
            nativeSeekAt = CACurrentMediaTime()
            let target = CMTime(seconds: time + (paused ? 0 : 0.15), preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: CMTime(value: 1, timescale: 10), toleranceAfter: CMTime(value: 1, timescale: 10)) { [weak self] _ in
                Task { @MainActor in self?.nativeSeeking = false }
            }
        }
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: itemTime),
              let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil),
              let image = ciContext.createCGImage(CIImage(cvPixelBuffer: buffer), from: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))) else { return }
        if !nativeStatusLogged { nativeStatusLogged = true; log("[WebXR] The video plays here: \(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer))") }
        videoFrame = image
        framesSinceLog += 1
    }

    private var nativeFetching = false
    private var nativeLoader: WebVideoLoader?
    private var nativeSeeking = false
    private var nativeSeekAt: Double = 0

    private func startNative(item: AVPlayerItem) {
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        nativePlayer = player
        nativeOutput = output
        nativeFetching = false
    }

    private func stopNative() {
        nativeFetching = false
        nativeLoader = nil
        nativeSeeking = false
        guard nativePlayer != nil || !nativeSource.isEmpty else { return }
        nativePlayer?.pause()
        nativePlayer = nil
        nativeOutput = nil
        nativeSource = ""
    }

    private func grabVideoFrame() {
        guard !grabbingVideo else { return }
        grabbingVideo = true
        webView.evaluateJavaScript(Self.grabVideoScript) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.grabbingVideo = false
                // No frame ready this time (the page between frames): keep the last one on screen.
                guard let r = result as? [String: Any] else { return }
                let n = { (k: String) in (r[k] as? NSNumber)?.doubleValue ?? 0 }
                if let e = r["e"] as? String {
                    if !self.videoErrorLogged { self.videoErrorLogged = true; log("[WebXR] Video frame not readable: \(e); playing it here instead") }
                    // The video's server keeps the page from reading its frames (TikTok): the
                    // same video plays here, silent and in step, and its frames are used.
                    self.videoRect = CGRect(x: n("x"), y: n("y"), width: n("w"), height: n("h"))
                    self.videoViewportWidth = max(n("vw"), 1)
                    self.followNatively(src: r["src"] as? String ?? "", time: n("t"), paused: r["paused"] as? Bool ?? false, rate: n("rate"))
                    return
                }
                self.stopNative()
                guard let d = r["d"] as? String, let comma = d.firstIndex(of: ","),
                      let data = Data(base64Encoded: String(d[d.index(after: comma)...])),
                      let image = UIImage(data: data)?.cgImage else { return }
                self.videoFrame = image
                self.framesSinceLog += 1
                self.videoRect = CGRect(x: n("x"), y: n("y"), width: n("w"), height: n("h"))
                self.videoViewportWidth = max(n("vw"), 1)
            }
        }
    }

    func snapshot() {
        guard !snapshotting, webView.window != nil else { return }
        checkVideo()
        if videoPlaying { grabVideoFrame() }
        snapshotting = true
        let started = CACurrentMediaTime()
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        // snapshotWidth is in points and the image comes at the screen's scale: ask for the page's
        // pixel width over the scale, or the image is 3x the size (3840x2400, 37 MB a time).
        // The view is laid out at the page's size over the text scale (so a page that fills its
        // viewport fills the window) and the picture asked for at the page's size: the scale-up
        // is the text scale. pageZoom instead kept the layout at the view's size and scaled the
        // drawing, so a page sized to its viewport spilled past the window (owner, 2026-11-07).
        let scale = max(webView.traitCollection.displayScale, 1)
        configuration.snapshotWidth = NSNumber(value: Double(pageSize.width) / Double(scale))
        configuration.rect = webView.bounds
        webView.takeSnapshot(with: configuration) { [weak self] image, error in
            guard let self else { return }
            self.snapshotting = false
            guard let cgImage = image?.cgImage else {
                if let error, self.snapshotCount == 0 { log("[WebXR] Snapshot failed: \(error.localizedDescription)") }
                return
            }
            self.upload(cgImage)
            self.snapshotCount += 1
            self.snapshotMs += (CACurrentMediaTime() - started) * 1000
            let now = CACurrentMediaTime()
            if now - self.lastLog >= 5 {
                log(String(format: "[WebXR] Page snapshots %.1f/s, %.0f ms each in flight, %dx%d", Double(self.snapshotCount) / max(now - self.lastLog, 1),
                           self.snapshotMs / Double(max(self.snapshotCount, 1)), cgImage.width, cgImage.height))
                self.lastLog = now
                self.snapshotCount = 0
                self.snapshotMs = 0
            }
        }
    }

    private func upload(_ image: CGImage) {
        let width = image.width, height = image.height
        if texture == nil || texture!.width != width || texture!.height != height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            d.usage = .shaderRead
            d.storageMode = .shared
            texture = device.makeTexture(descriptor: d)
            texture?.label = "page"
            buffer = [UInt8](repeating: 0, count: width * height * 4)
        }
        guard let texture else { return }
        let bytesPerRow = width * 4
        buffer.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            if videoPlaying, let frame = videoFrame {
                // CSS pixels to image pixels; CoreGraphics counts y from the bottom.
                let k = Double(width) / videoViewportWidth
                let r = videoRect
                context.draw(frame, in: CGRect(x: r.minX * k, y: Double(height) - r.maxY * k, width: r.width * k, height: r.height * k))
            }
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes.baseAddress!, bytesPerRow: bytesPerRow)
        }
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        videoFrame = nil
        url = webView.url
        onChange?(self)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        url = webView.url
        title = webView.title ?? ""
        log("[WebXR] Loaded \(url?.absoluteString ?? "?")\(isPrivate ? " (private)" : "")")
        onChange?(self)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        log("[WebXR] Failed: \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { log("[WebXR] Failed to load: \(error.localizedDescription)") }
    }

    /// WebKit's "allow, but don't hand the link to an installed app" (WKNavigationActionPolicy
    /// value 3, `_WKNavigationActionPolicyAllowWithoutTryingAppLink`, not in the public header):
    /// Instagram, WhatsApp and the like stay in this tab instead of jumping to their own apps.
    static let allowWithoutAppLink = WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow
    private static let webSchemes: Set<String> = ["http", "https", "about", "blob", "data"]

    // Web pages stay in the headset: universal links open here, app-only links (whatsapp:,
    // fb:, intent:, itms-apps:) are dropped instead of leaving the app (the fifth phone round).
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
        // A pinned tab keeps its site: a link the wearer follows to another site opens in a new
        // tab. Redirects (a login through Google or Facebook) still go through.
        if pinnedSite != nil, navigationAction.navigationType == .linkActivated, navigationAction.targetFrame?.isMainFrame == true,
           let target = navigationAction.request.url, scheme == "https" || scheme == "http", !isOnPinnedSite(target) {
            log("[WebXR] A link from \(pinnedSite?.host ?? "?") to \(target.host ?? "?") opens in a new tab")
            onOpenElsewhere?(target)
            return .cancel
        }
        if navigationAction.targetFrame?.isMainFrame == true, scheme == "https" || scheme == "http",
           let host = navigationAction.request.url?.host?.lowercased() {
            let wantsComputer = Self.computerHosts.contains(host)
            if wantsComputer, webView.customUserAgent != Browser.desktopUserAgent {
                webView.customUserAgent = Browser.desktopUserAgent
                computerForHost = true
                log("[WebXR] \(host) opens as on a computer")
                webView.load(navigationAction.request)
                return .cancel
            }
            if !wantsComputer, computerForHost {
                webView.customUserAgent = Self.phoneUserAgent
                computerForHost = false
                webView.load(navigationAction.request)
                return .cancel
            }
        }
        // TikTok answers a swipe from a visitor without its app by leaving for its "get the app"
        // page, which only tries to open the App Store and leaves the tab broken (phone round 11).
        if let target = navigationAction.request.url, let host = target.host?.lowercased(),
           host == "tiktok.com" || host.hasSuffix(".tiktok.com"), target.path.hasPrefix("/download-link") {
            log("[WebXR] Kept on the page: TikTok's get-the-app page was not opened")
            return .cancel
        }
        if scheme.isEmpty || Self.webSchemes.contains(scheme) { return Self.allowWithoutAppLink }
        // The start page is a file inside the app: the rule above had left it out, so the
        // browser opened on a blank page (log "a file: link was not opened", phone round 11).
        if scheme == "file", let path = navigationAction.request.url?.standardizedFileURL.path,
           path.hasPrefix(Bundle.main.bundleURL.standardizedFileURL.path) { return .allow }
        log("[WebXR] Kept in the browser: a \(scheme): link was not opened")
        return .cancel
    }

    /// The page's own process stopped (WebKit ends it when it runs out of memory, and the tab goes
    /// white): load the page again rather than leave it white (phone round 11).
    private var lastProcessReload: Double = -100

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        videoFrame = nil
        videoPlaying = false
        stopNative()
        // Once in ten seconds at most: a page that brings its process down again at once stays
        // down rather than reloading forever.
        let now = CACurrentMediaTime()
        guard now - lastProcessReload > 10 else {
            log("[WebXR] The page's process stopped again (\(url?.host ?? "?")); not reloading")
            return
        }
        lastProcessReload = now
        log("[WebXR] The page's process stopped (\(url?.host ?? "?")); reloading it")
        webView.reload()
    }

    // Links that want a new window open in this tab instead.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }
}
