@preconcurrency import WebKit
import Metal
import UIKit
import simd

/// The browser: tabs (each a web view of its own, so a tab keeps its scroll and forms), the page
/// hung in the scene as a window and snapshotted from a veiled web view, gaze hover and clicks
/// through the helper script, typing from the scene keyboard or dictation, logins saved to the
/// Keychain and offered back, history and bookmarks, and immersive WebXR sessions in which the
/// web view fills the screen and the app pushes the head pose and the hands into the page every
/// frame. The Unity app's `WebBrowserSession.cs` behaviour, on WebKit directly. Logs [WebXR].
@MainActor
final class Browser: NSObject, WKScriptMessageHandler, ObservableObject {
    enum Prompt: Equatable {
        case save(Credential)
        case fill(host: String, credentials: [Credential])
        /// A page asking for a WebXR session: may it have the wearer's hands?
        case hands(host: String, ar: Bool)
    }

    static let maxTabs = 6
    static let widths: [Float] = [0.8, 1.25, 1.9, 2.8]

    let device: MTLDevice
    let pageSize = CGSize(width: 1280, height: 800)
    private(set) var tabs: [WebTab] = []
    @Published private(set) var currentIndex = 0
    @Published private(set) var isImmersive = false
    /// The session is immersive-ar: the page draws over the app's passthrough, in 6DoF.
    private(set) var isAR = false
    /// What is being typed for the address bar, with its cursor.
    @Published private(set) var addressEdit = TextEdit()
    var typed: String {
        get { addressEdit.text }
        set { addressEdit = TextEdit(newValue) }
    }
    /// The focused page field as the page last reported it, split at its cursor (a password's
    /// characters are dots by then: the helper never reports them).
    private(set) var fieldBefore = ""
    private(set) var fieldAfter = ""
    /// What the keyboard's bar shows: the page's field, or the address being typed.
    var keyboardField: (before: String, after: String) {
        fieldFocused ? (fieldBefore, fieldAfter) : (addressEdit.before, addressEdit.after)
    }
    @Published private(set) var prompt: Prompt?
    @Published private(set) var fieldFocused = false
    @Published private(set) var keyboardShown = false
    @Published private(set) var placing = false
    var window = BrowserWindow()
    private(set) var state = BrowserStore.load()
    private var config: WebBridge.Config
    private var textScalePercent: Int
    private let veil = UIView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800))
    private var snapshotTimer: Timer?
    private var screenBounds = CGRect.zero
    private var lastHover: Double = 0
    private var hoverOff = false
    private var announcedHosts = Set<String>()
    private var lastHistoryCheck: Double = 0
    private var handsWereSent = false
    private var saveSoon: Task<Void, Never>?

    var current: WebTab? { tabs.indices.contains(currentIndex) ? tabs[currentIndex] : nil }
    var isOpen: Bool { !tabs.isEmpty }

    /// Tabs moved out into windows of their own (WindowKind.web2, .web3), shown beside the
    /// browser at the same time (phone round 12: YouTube on one side, Instagram on the other).
    private(set) var detached: [WindowKind: WebTab] = [:]
    /// The page window the gaze is on, refreshed at the full rate; the others at a third of it.
    var lookedAt: WindowKind?
    /// The page whose field takes the keyboard (the one last focused), else the current tab.
    private weak var focusedTab: WebTab?
    /// The page a login prompt is about.
    private weak var promptTab: WebTab?
    /// A page asked to close its window (window.close()) in a page window.
    var onCloseWindow: ((WindowKind) -> Void)?
    /// A page window remembered from last time is open again: its window should be hung.
    var onReopenWindow: ((WindowKind) -> Void)?
    private var snapshotTick = 0
    private var detachedHover: [WindowKind: Double] = [:]
    private var detachedHoverOff: Set<WindowKind> = []

    /// The window a tab is in: the browser's own, or a page window.
    func kind(of tab: WebTab) -> WindowKind {
        detached.first { $0.value === tab }?.key ?? .browser
    }

    /// The tab shown in a window.
    func tab(in kind: WindowKind) -> WebTab? {
        kind == .browser ? current : detached[kind]
    }

    /// The window whose field takes typing: where a field was last focused.
    var focusedKind: WindowKind {
        guard let focusedTab else { return .browser }
        return kind(of: focusedTab)
    }

    init(device: MTLDevice, config: WebBridge.Config, textScalePercent: Int) {
        self.device = device
        self.config = config
        self.textScalePercent = textScalePercent
        super.init()
        veil.alpha = 0.01
        veil.isUserInteractionEnabled = false
        veil.backgroundColor = .black
        // The open pages are saved when the wearer leaves the app.
        lifecycle.append(NotificationCenter.default.addObserver(forName: .afterglowLeaving, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.persist() }
        })
    }

    private var lifecycle: [NSObjectProtocol] = []

    // MARK: Opening and closing

    /// Puts the veil in the window (snapshots need a view in a window) and opens the saved tabs,
    /// or the start page.
    func open(in uiWindow: UIWindow, head: simd_float4x4, launchURL: URL? = nil) {
        screenBounds = uiWindow.bounds
        if veil.superview == nil {
            uiWindow.addSubview(veil)
            layoutVeil()
        }
        if tabs.isEmpty {
            let saved = state.tabs.filter { !$0.url.isEmpty }
            if let launchURL {
                _ = newTab(private: false, url: launchURL)
            } else if saved.isEmpty {
                _ = newTab(private: false, url: nil)
            } else {
                let mainRecords = saved.filter { $0.window == nil }
                let windowRecords = saved.filter { $0.window != nil }
                for record in mainRecords.prefix(Self.maxTabs) {
                    newTab(private: false, url: URL(string: record.url))?.pinnedSite = record.site.flatMap { URL(string: $0) }
                }
                // The page windows come back as windows.
                for record in windowRecords {
                    guard let kind = record.window.flatMap(WindowKind.init(rawValue:)), detached[kind] == nil,
                          let restored = newTab(private: false, url: URL(string: record.url), userAgent: record.url.contains("web.whatsapp.com") ? Self.desktopUserAgent : nil) else { continue }
                    restored.pinnedSite = record.site.flatMap { URL(string: $0) }
                    guard let moved = detachCurrent() else { continue }
                    onReopenWindow?(moved)
                }
                if tabs.isEmpty { newTab(private: false, url: nil) }
                switchTab(min(state.currentTab, tabs.count - 1))
            }
        }
        window.place(ahead: head)
        snapshotTimer?.invalidate()
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 12.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.snapshotAll() }
        }
        log("[WebXR] Browser open: \(tabs.count) tabs, text scale \(textScalePercent)%")
    }

    /// The current tab every tick; a page window every tick while looked at, else every third.
    private func snapshotAll() {
        snapshotTick += 1
        current?.snapshot()
        for (kind, tab) in detached where kind == lookedAt || snapshotTick % 3 == 0 { tab.snapshot() }
    }

    func close() {
        snapshotTimer?.invalidate()
        snapshotTimer = nil
        if isImmersive { endSession() }
        // The open pages are remembered for next time (they were forgotten, so the browser came
        // back on its start page every time, phone round 13).
        saveSoon?.cancel()
        persist()
        let remembered = state.tabs
        for tab in tabs { tab.webView.removeFromSuperview() }
        for tab in detached.values { tab.webView.removeFromSuperview() }
        detached.removeAll()
        tabs.removeAll()
        veil.removeFromSuperview()
        state.tabs = remembered
        BrowserStore.save(state)
        log("[WebXR] Browser closed")
    }

    private func layoutVeil() {
        veil.transform = .identity
        veil.frame = CGRect(origin: .zero, size: pageSize)
        veil.center = CGPoint(x: screenBounds.midX, y: screenBounds.midY)
    }

    // MARK: Tabs

    @discardableResult
    func newTab(private isPrivate: Bool, url: URL?, userAgent: String? = nil) -> WebTab? {
        guard tabs.count < Self.maxTabs else { log("[WebXR] No more than \(Self.maxTabs) tabs"); return nil }
        let configuration = WebTab.configuration(private: isPrivate, userScripts: WebBridge.userScripts(config: config), handler: self,
                                                 handlerNames: [WebBridge.handlerName])
        let tab = WebTab(device: device, isPrivate: isPrivate, configuration: configuration, pageSize: pageSize)
        tab.setTextScale(percent: textScalePercent)
        tab.onOpenElsewhere = { [weak self] url in _ = self?.newTab(private: isPrivate, url: url) }
        if let userAgent { tab.webView.customUserAgent = userAgent }
        tab.onChange = { [weak self] tab in self?.tabChanged(tab) }
        tabs.append(tab)
        switchTab(tabs.count - 1)
        if let url { tab.load(url) } else { loadStartPage(in: tab) }
        log("[WebXR] New \(isPrivate ? "private " : "")tab \(tabs.count)")
        return tab
    }

    /// Safari on a Mac, for sites that turn phones away (WhatsApp Web).
    static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    /// A site from Home's site tiles: its tab when one is open, else a new tab (fork).
    func openSite(_ url: URL, desktop: Bool) {
        let base = WebTab.baseDomain(url.host ?? "")
        if let i = tabs.firstIndex(where: { Self.belongs($0, to: base) }) {
            switchTab(i)
            Self.bringHome(tabs[i], to: url)
            return
        }
        newTab(private: false, url: url, userAgent: desktop ? Self.desktopUserAgent : nil)?.pinnedSite = url
    }

    /// A tab pinned to the site, or showing it.
    private static func belongs(_ tab: WebTab, to base: String) -> Bool {
        if let site = tab.pinnedSite?.host { return WebTab.baseDomain(site) == base }
        return WebTab.baseDomain(tab.webView.url?.host ?? "") == base
    }

    /// A site icon on a tab of the site: pinned to it, and back on the site if it had left it.
    private static func bringHome(_ tab: WebTab, to url: URL) {
        if tab.pinnedSite == nil { tab.pinnedSite = url }
        if let shown = tab.webView.url, shown.scheme?.hasPrefix("http") == true, tab.isOnPinnedSite(shown) { return }
        log("[WebXR] \(url.host ?? "?")'s tab was elsewhere; back on its site")
        tab.load(url)
    }

    /// A site icon (or Raya) when the browser is already showing a page: the site comes up in a
    /// window of its own beside it (phone round 12, "WhatsApp in its own window, Instagram in its
    /// own"). The window it is in when already open; the browser's own window when it shows only
    /// the start page or no page window is free. Returns the window it is in.
    func openSiteInWindow(_ url: URL, desktop: Bool) -> WindowKind {
        let base = WebTab.baseDomain(url.host ?? "")
        func shows(_ tab: WebTab) -> Bool { !base.isEmpty && Self.belongs(tab, to: base) }
        if let found = detached.first(where: { shows($0.value) }) { Self.bringHome(found.value, to: url); return found.key }
        if let tab = current, shows(tab) { Self.bringHome(tab, to: url); return .browser }
        let onStartPage = current.map { $0.webView.url == nil || $0.webView.url?.isFileURL == true } ?? true
        if onStartPage || detached.count >= WindowKind.pageWindows.count {
            openSite(url, desktop: desktop)
            return .browser
        }
        guard let tab = newTab(private: false, url: url, userAgent: desktop ? Self.desktopUserAgent : nil) else { return .browser }
        tab.pinnedSite = url
        guard let kind = detachCurrent() else { return .browser }
        return kind
    }

    func switchTab(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        for (i, tab) in tabs.enumerated() where i != index { tab.webView.removeFromSuperview() }
        currentIndex = index
        let tab = tabs[index]
        if tab.webView.superview !== veil {
            tab.setTextScale(percent: textScalePercent)
            veil.addSubview(tab.webView)
        }
        typed = ""
        persistSoon()
    }

    func closeTab() {
        guard let tab = current else { return }
        tab.webView.removeFromSuperview()
        tabs.remove(at: currentIndex)
        if tabs.isEmpty {
            close()
        } else {
            switchTab(min(currentIndex, tabs.count - 1))
        }
    }

    func cycleTab() {
        guard tabs.count > 1 else { return }
        switchTab((currentIndex + 1) % tabs.count)
    }

    // MARK: Page windows

    /// Moves the current tab out into a window of its own; the browser goes on with its other
    /// tabs (a start page if it had no other). Returns the window's kind, nil if both are in use.
    func detachCurrent() -> WindowKind? {
        guard !isImmersive, let tab = current else { return nil }
        guard let kind = WindowKind.pageWindows.first(where: { detached[$0] == nil }) else {
            log("[WebXR] No more than \(WindowKind.pageWindows.count) page windows")
            return nil
        }
        tabs.remove(at: currentIndex)
        detached[kind] = tab
        // It stays in the veil: WebKit draws nothing for a view out of a window.
        if tab.webView.superview !== veil { veil.addSubview(tab.webView) }
        if tabs.isEmpty { newTab(private: tab.isPrivate, url: nil) } else { switchTab(min(currentIndex, tabs.count - 1)) }
        log("[WebXR] Tab moved to its own window (\(kind.rawValue)): \(tab.url?.host ?? "start page")")
        persistSoon()
        return kind
    }

    /// The browser's own window closed while page windows stay open: its tabs go, the page
    /// windows carry on (phone round 13: closing one window closed them all).
    func closeMainTabs() {
        for tab in tabs {
            tab.webView.removeFromSuperview()
            if focusedTab === tab { focusedTab = nil; fieldFocused = false }
        }
        tabs.removeAll()
        currentIndex = 0
        log("[WebXR] The browser's own window closed; \(detached.count) page windows stay open")
        persistSoon()
    }

    /// A page window closed: its page goes with it.
    func closeDetached(_ kind: WindowKind) {
        guard let tab = detached.removeValue(forKey: kind) else { return }
        tab.webView.removeFromSuperview()
        if focusedTab === tab { focusedTab = nil; fieldFocused = false }
        log("[WebXR] Page window closed (\(kind.rawValue))")
        persistSoon()
    }

    /// The gaze on a page window: hovers its page and scrolls it at its top and bottom edges,
    /// as the browser's own window does; nil when the gaze has left it.
    func hover(_ kind: WindowKind, uv: SIMD2<Float>?, time: Double) {
        guard let tab = detached[kind] else { return }
        guard time - (detachedHover[kind] ?? 0) >= 1.0 / 12.0 else { return }
        detachedHover[kind] = time
        if let uv {
            detachedHoverOff.remove(kind)
            run(WebBridge.hover(uv.x, uv.y), in: tab)
            let edge: Float = 0.12
            if uv.y < edge { run(WebBridge.scroll(uv.x, uv.y, 0, -900 * (edge - uv.y) / edge / 12), in: tab) }
            if uv.y > 1 - edge { run(WebBridge.scroll(uv.x, uv.y, 0, 900 * (uv.y - (1 - edge)) / edge / 12), in: tab) }
        } else if !detachedHoverOff.contains(kind) {
            detachedHoverOff.insert(kind)
            run(WebBridge.hover(-1, -1), in: tab)
        }
    }

    private func loadStartPage(in tab: WebTab) {
        guard let page = WebBridge.startPage else { log("[WebXR] No start page in the bundle"); return }
        tab.webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }

    // MARK: Navigation

    func go(_ text: String) {
        let address = WebBridge.normalizeAddress(text)
        guard !address.isEmpty, let tab = current else { return }
        if address == WebBridge.startPageAddress { loadStartPage(in: tab); return }
        guard let url = URL(string: address) else { return }
        // A site's own tab (opened from its icon) keeps its site: an address or search typed
        // there opens in a new tab (a stray "u" took WhatsApp's tab off to a search, round 13).
        if tab.pinnedSite != nil, !tab.isOnPinnedSite(url) {
            log("[WebXR] Typed on \(tab.pinnedSite?.host ?? "?")'s own tab: opened in a new tab")
            newTab(private: tab.isPrivate, url: url)
            typed = ""
            return
        }
        tab.load(url)
        typed = ""
    }

    func back() { current?.webView.goBack() }
    func forward() { current?.webView.goForward() }
    func reload() { current?.webView.reload() }
    func home() { if let tab = current { loadStartPage(in: tab) } }

    func toggleBookmark() {
        guard let tab = current, let url = tab.url?.absoluteString, url.hasPrefix("http") else { return }
        let added = BrowserStore.toggleBookmark(BrowserRecord(url: url, title: tab.title), in: &state)
        log("[WebXR] \(added ? "Bookmarked" : "Unbookmarked") \(url)")
        persistSoon()
    }

    func isBookmarked() -> Bool {
        guard let url = current?.url?.absoluteString else { return false }
        return state.bookmarks.contains { $0.url == url }
    }

    func cycleSize() {
        let i = Self.widths.firstIndex { abs($0 - window.widthMeters) < 0.01 } ?? 1
        window.widthMeters = Self.widths[(i + 1) % Self.widths.count]
        log(String(format: "[WebXR] Window %.2f m wide", window.widthMeters))
    }

    func togglePlacing() { placing.toggle() }

    /// Scrolls the page at the gaze, or its middle, by `dy` CSS pixels (a controller's stick).
    func scroll(dy: Float) {
        run(WebBridge.scroll(0.5, 0.5, 0, dy))
    }

    /// Scrolls whatever is at `uv` on the page in `window` by `dy` CSS pixels (a pinch dragged on it).
    func scroll(at uv: SIMD2<Float>, dy: Float, in window: WindowKind = .browser) {
        guard let tab = tab(in: window) else { return }
        run(WebBridge.scroll(uv.x, uv.y, 0, dy), in: tab)
    }

    /// A tap at `uv` on the page in `window`: a pinch on it that ended where it began.
    func click(at uv: SIMD2<Float>, in window: WindowKind = .browser) {
        guard let tab = tab(in: window) else { return }
        run(WebBridge.click(uv.x, uv.y), in: tab)
        log(String(format: "[WebXR] Click at (%.3f, %.3f)%@", uv.x, uv.y, window == .browser ? "" : " in \(window.rawValue)"))
    }

    /// The visible height in CSS pixels of the page in `window`.
    func viewportHeight(in window: WindowKind = .browser) -> Float {
        Float(tab(in: window)?.webView.frame.height ?? 800)
    }

    /// The page's text size, applied live from the settings or the bar's buttons. Never during a
    /// WebXR session: a frame change there made a player end its session (2026-11-07).
    func setTextScale(_ percent: Int) {
        guard percent != textScalePercent, !isImmersive else { return }
        textScalePercent = percent
        for tab in tabs { tab.setTextScale(percent: percent) }
        for tab in detached.values { tab.setTextScale(percent: percent) }
        log("[WebXR] Text scale \(percent)%")
    }
    func toggleKeyboard() { keyboardShown.toggle() }

    /// The tabs whose video fills their window, by the helper script's report.
    private var fullscreenTabs: Set<ObjectIdentifier> = []

    /// Whether the current tab's video fills the window.
    var fullscreenHere: Bool { current.map { fullscreenTabs.contains(ObjectIdentifier($0)) } ?? false }

    /// The video of a tab (the current one, or a page window's) fills its window, or gives it back;
    /// nil toggles. False when the tab has no page.
    @discardableResult
    func setFullscreen(_ on: Bool?, window kind: WindowKind? = nil) -> Bool {
        guard let tab = kind.flatMap({ detached[$0] }) ?? current else { return false }
        let argument = on.map { $0 ? "true" : "false" } ?? ""
        tab.webView.evaluateJavaScript("window.__afterglowFullscreen ? window.__afterglowFullscreen.toggle(\(argument)) : null") { result, error in
            log("[WebXR] Full screen asked: \(result.map { "\($0)" } ?? error?.localizedDescription ?? "no helper")")
        }
        return true
    }

    func clearHistory() {
        state.history.removeAll()
        persist()
        sendLists()
        log("[WebXR] History cleared")
    }

    // MARK: Typing

    /// Text from the scene keyboard, a Bluetooth keyboard or dictation: into the page's focused
    /// field, else the address bar.
    func type(_ text: String) {
        if fieldFocused { run(WebBridge.type(text), in: focusedTab ?? current) } else { addressEdit.insert(text) }
    }

    func key(_ name: String) {
        if fieldFocused {
            run(WebBridge.key(name), in: focusedTab ?? current)
            return
        }
        switch name {
        case "Backspace", "Clear", "ArrowLeft", "ArrowRight": addressEdit.key(name)
        case "Enter": go(typed)
        default: break
        }
    }

    // MARK: Logins

    func answerPrompt(yes: Bool) {
        guard let prompt else { return }
        self.prompt = nil
        switch prompt {
        case .save(let credential):
            if yes {
                let ok = CredentialStore.save(credential)
                log("[WebXR] Password for \(credential.host) \(ok ? "saved" : "not saved")")
            }
        case .fill(_, let credentials):
            if yes, let first = credentials.first { run(WebBridge.fill(first.username, first.password), in: promptTab ?? current) }
        case .hands(let host, let ar):
            // "Not now": the session goes ahead, with the head pose and a plain select only.
            log("[WebXR] \(host): hand positions \(yes ? "allowed" : "not allowed") for this session")
            handsAllowed = yes
            startPreparedSession(ar: ar)
        }
    }

    /// "Always" on the hand question: this session, and from now on for this site.
    func allowHandsAlways() {
        guard case .hands(let host, let ar)? = prompt else { return }
        prompt = nil
        if current?.isPrivate != true { HandAccess.set(.always, for: host) }
        log("[WebXR] \(host): hand positions always allowed")
        handsAllowed = true
        startPreparedSession(ar: ar)
    }

    /// The site on the bar's hand setting, for the button there.
    var handAccessHere: HandAccess {
        guard let host = current?.url?.host, current?.isPrivate != true else { return .ask }
        return HandAccess.policy(for: host)
    }

    func cycleHandAccess() {
        guard let host = current?.url?.host, current?.isPrivate != true else { return }
        let next = HandAccess.policy(for: host).next
        HandAccess.set(next, for: host)
        log("[WebXR] \(host): hand positions set to \(next.rawValue)")
    }

    // MARK: Per frame

    /// What the gaze is on, for drawing the reticle: the page point, if the gaze is on the window.
    struct Gaze {
        var uv: SIMD2<Float>
        var point: SIMD3<Float>
    }

    /// Called every frame with the head and the hands. Pushes the pose during a session, hovers
    /// the page at the gaze, scrolls at the page's edges. `select` is a pinch starting or a
    /// double tap: a click on the page (windowed) or a select (immersive). `plainSelect` says it
    /// came from a controller or the watch, so a page holding the hands gets it as a select too.
    func frame(head: simd_float4x4, hands: [TrackedHandState], select: Bool, plainSelect: Bool = false, time: Double, deltaTime: Float,
               eyeAboveFloor: Float? = nil, room: RoomModel? = nil) -> Gaze? {
        guard let tab = current else { return nil }
        if isImmersive {
            // The page's world starts where the head is and faces where it faces: a page's
            // "forward" is -z, and the tracker's own zero (the motion sensor's, in 3DoF) can be
            // anywhere, which put one page's world behind the owner (2026-11-08).
            if xrOrigin == nil {
                let f = -head.columns.2.xyz
                let yaw = atan2(-f.x, -f.z)
                xrOrigin = simd_float4x4.translation(head.columns.3.xyz) * simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
                log(String(format: "[WebXR] Session world faces %.0f degrees", yaw * 180 / .pi))
            }
            let fromWorld = xrOrigin!.inverse
            let local = fromWorld * head
            let p = local.columns.3.xyz
            let q = simd_quatf(local.rotationOnly)
            sendRoom(head: local, fromWorld: fromWorld, eyeAboveFloor: eyeAboveFloor, room: room, time: time)
            let exit = placeExit(head: local, hands: hands.map { $0.pinchPoint }.map { (fromWorld * SIMD4($0, 1)).xyz }, time: time)
            run(WebBridge.pose(p, q) + ";" + WebBridge.exit(exit.centre, exit.orientation, size: Self.exitSize, hovered: exit.hovered))
            if select && exit.hovered {
                log("[WebXR] Session ended by the exit button at the feet")
                endSession()
                return nil
            }
            // A page has the hands only with the wearer's say-so; without it a pinch is a plain select.
            if handsAllowed {
                var values: [Float] = [Float(hands.count)]
                for hand in hands {
                    values.append(hand.isRight ? 1 : 0)
                    values.append(hand.pinched ? 1 : 0)
                    for joint in hand.joints { let j = (fromWorld * SIMD4(joint, 1)).xyz; values += [j.x, j.y, j.z] }
                }
                if !hands.isEmpty || handsWereSent { run(WebBridge.hands(values)) }
                handsWereSent = !hands.isEmpty
            }
            if select && (plainSelect || hands.isEmpty || !handsAllowed) { run(WebBridge.select) }
            return nil
        }
        if placing {
            window.place(ahead: head)
        }
        // The page that asked has gone: nothing to answer.
        if case .hands(let host, _)? = prompt, tab.url?.host != host { prompt = nil }
        let gaze = window.gaze(from: head)
        if time - lastHover >= 1.0 / 12.0 {
            lastHover = time
            if let gaze {
                run(WebBridge.hover(gaze.uv.x, gaze.uv.y))
                hoverOff = false
                // Looking within the top or bottom 12% of the page scrolls it.
                let edge: Float = 0.12
                if gaze.uv.y < edge { run(WebBridge.scroll(gaze.uv.x, gaze.uv.y, 0, -900 * (edge - gaze.uv.y) / edge / 12)) }
                if gaze.uv.y > 1 - edge { run(WebBridge.scroll(gaze.uv.x, gaze.uv.y, 0, 900 * (gaze.uv.y - (1 - edge)) / edge / 12)) }
            } else if !hoverOff {
                hoverOff = true
                run(WebBridge.hover(-1, -1))
            }
        }
        if select, let gaze {
            run(WebBridge.click(gaze.uv.x, gaze.uv.y))
            log(String(format: "[WebXR] Click at (%.3f, %.3f)", gaze.uv.x, gaze.uv.y))
        }
        if time - lastHistoryCheck > 0.5 {
            lastHistoryCheck = time
            noteVisit(tab)
        }
        return gaze.map { Gaze(uv: $0.uv, point: $0.point) }
    }

    // MARK: The real room, for a session

    /// How far the eyes are above the real floor, while it is known in the session (the last
    /// value stands through the switch to 3DoF, where the floor is no longer tracked).
    private var sessionEyeHeight: Float?
    private var lastPlanesSent: Double = 0

    /// The floor's height for local-floor and, in AR, the room's planes for hit tests.
    private func sendRoom(head: simd_float4x4, fromWorld: simd_float4x4, eyeAboveFloor: Float?, room: RoomModel?, time: Double) {
        if let eyeAboveFloor, eyeAboveFloor > 0.4, eyeAboveFloor < 2.4, abs(eyeAboveFloor - (sessionEyeHeight ?? -1)) > 0.02 {
            if sessionEyeHeight == nil { log(String(format: "[WebXR] Eyes %.2f m above the floor", eyeAboveFloor)) }
            sessionEyeHeight = eyeAboveFloor
            run(WebBridge.floor(eyeAbove: eyeAboveFloor))
        }
        guard isAR, time - lastPlanesSent > 0.5 else { return }
        lastPlanesSent = time
        var values: [Float] = []
        for surface in (room?.all ?? []).prefix(40) {
            let plane = fromWorld * surface.transform
            let locals = surface.vertices.map(\.local)
            guard let minX = locals.map(\.x).min(), let maxX = locals.map(\.x).max(),
                  let minZ = locals.map(\.y).min(), let maxZ = locals.map(\.y).max() else { continue }
            let c = plane.columns.3.xyz
            let q = simd_quatf(plane.rotationOnly)
            values += [c.x, c.y, c.z, q.vector.x, q.vector.y, q.vector.z, q.vector.w, minX, maxX, minZ, maxZ]
        }
        // The floor runs on past the planes found so far, so a reticle always has somewhere to land.
        let floorY = head.columns.3.y - (sessionEyeHeight ?? 1.5)
        values += [0, floorY, 0, 0, 0, 0, 1, -50, 50, -50, 50]
        run(WebBridge.planes(values))
    }

    // MARK: The exit button

    /// The exit button lies at the feet, a little ahead, tilted to face the eyes, and follows
    /// the user lazily: only once they have walked or turned well away from it, so looking down
    /// at it doesn't move it (owner, 2026-11-08: the pinch and hold to leave was unreliable; a
    /// button to pinch was wanted, always there). Looking at it and pinching or tapping, or
    /// pinching with the fingers on it, ends the session.
    static let exitSize = SIMD2<Float>(0.36, 0.12)
    private static let defaultExitDrop: Float = 1.2  // below the eyes, metres, with no floor known
    private static let exitAhead: Float = 0.55
    private var exitAnchor: (position: SIMD3<Float>, forward: SIMD3<Float>)?
    private var exitTarget: (position: SIMD3<Float>, forward: SIMD3<Float>)?
    private var exitLastTime: Double = 0
    private var exitLogged = false
    private var exitWasHovered = false

    private func placeExit(head: simd_float4x4, hands: [SIMD3<Float>], time: Double) -> (centre: SIMD3<Float>, orientation: simd_quatf, hovered: Bool) {
        let eye = head.columns.3.xyz
        // Where the body faces: the gaze's level part, plus the head's up vector's, which points
        // ahead when the head is bowed to look down (the gaze's alone spins then).
        var forward = -head.columns.2.xyz + head.columns.1.xyz
        forward.y = 0
        forward = simd_length(forward) > 1e-3 ? simd_normalize(forward) : (exitAnchor?.forward ?? SIMD3(0, 0, -1))
        // A hand's breadth or two above the real floor where it is known, sitting or standing,
        // and never too far down to look at.
        let drop = sessionEyeHeight.map { min(max($0 - 0.25, 0.6), 1.5) } ?? Self.defaultExitDrop
        let ground = SIMD3(eye.x, eye.y - drop, eye.z)
        if exitTarget == nil || !isImmersive || exitAnchor == nil {
            exitTarget = (ground, forward)
            exitAnchor = exitTarget
        } else if let target = exitTarget {
            let moved = simd_distance(SIMD2(ground.x, ground.z), SIMD2(target.position.x, target.position.z)) > 0.35
            let turned = simd_dot(forward, target.forward) < cos(Float.pi / 4)
            if moved || turned || abs(ground.y - target.position.y) > 0.3 { exitTarget = (ground, forward) }
        }
        // Glides to where it is wanted.
        let dt = Float(min(max(time - exitLastTime, 0), 0.1))
        exitLastTime = time
        if var anchor = exitAnchor, let target = exitTarget {
            let k = 1 - exp(-4 * dt)
            anchor.position += (target.position - anchor.position) * k
            let f = anchor.forward + (target.forward - anchor.forward) * k
            anchor.forward = simd_length(f) > 1e-3 ? simd_normalize(f) : target.forward
            exitAnchor = anchor
        }
        let anchor = exitAnchor!
        let centre = anchor.position + anchor.forward * Self.exitAhead
        // Faces the eyes, its top edge away from the user so the label reads upright.
        let normal = simd_normalize(eye - centre)
        let up = simd_normalize(anchor.forward - normal * simd_dot(anchor.forward, normal))
        let right = simd_cross(up, normal)
        let orientation = simd_quatf(simd_float3x3(columns: (right, up, normal)))

        // Hovered: the gaze on it, or a hand's pinch point on it.
        var hovered = false
        let direction = -head.columns.2.xyz
        let facing = simd_dot(direction, normal)
        if facing < -1e-3 {
            let t = simd_dot(centre - eye, normal) / facing
            if t > 0 {
                let hit = eye + direction * t - centre
                hovered = abs(simd_dot(hit, right)) < Self.exitSize.x / 2 + 0.03 && abs(simd_dot(hit, up)) < Self.exitSize.y / 2 + 0.03
            }
        }
        if !hovered { hovered = hands.contains { simd_distance($0, centre) < 0.12 } }
        if !exitLogged {
            exitLogged = true
            log(String(format: "[WebXR] Exit button at (%.2f, %.2f, %.2f), eyes at (%.2f, %.2f, %.2f)", centre.x, centre.y, centre.z, eye.x, eye.y, eye.z))
        }
        if hovered != exitWasHovered { exitWasHovered = hovered; log("[WebXR] Exit button \(hovered ? "looked at" : "left")") }
        return (centre, orientation, hovered)
    }

    // MARK: Sessions

    /// The session's world in the tracker's: set from the head on the session's first frame, and
    /// again after a tracking switch (the 3DoF switch comes a moment into a session).
    private var xrOrigin: simd_float4x4?
    func recentreSession() { if isImmersive { xrOrigin = nil } }

    /// The page's text zoom laid it out small and broke WebXR (owner, 2026-11-08): before a
    /// session starts the page is laid out at 1:1, and gets the owner's zoom back when it ends.
    /// The page waits for this (a resize during a session made a player end it, 2026-11-07).
    private var zoomHeldForSession = false
    private var handsAllowed = false

    /// A page asked for a session. It waits (a held request has no time limit) while the wearer
    /// says whether it may have their hands, unless the site already has an answer.
    private func sessionRequested(ar: Bool) {
        run(WebBridge.sessionHold)
        let host = current?.url?.host ?? String(localized: "This page")
        switch current?.isPrivate == true ? HandAccess.ask : HandAccess.policy(for: host) {
        case .always: handsAllowed = true; startPreparedSession(ar: ar)
        case .never: handsAllowed = false; startPreparedSession(ar: ar)
        case .ask:
            handsAllowed = false
            prompt = .hands(host: host, ar: ar)
            log("[WebXR] Asking whether \(host) may have the hand positions")
        }
    }

    private func startPreparedSession(ar: Bool) {
        if ar {
            current?.setTransparent(true)
            veil.backgroundColor = .clear
        }
        let zoomed = textScalePercent != 100
        if zoomed {
            current?.setTextScale(percent: 100)
            zoomHeldForSession = true
            log("[WebXR] Text scale 100% for the session (was \(textScalePercent)%)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (zoomed ? 0.3 : 0)) { [weak self] in self?.run(WebBridge.sessionReady) }
        // A page that asked and never started gets its zoom back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, !self.isImmersive else { return }
            if ar { self.current?.setTransparent(false); self.veil.backgroundColor = .black }
            guard self.zoomHeldForSession else { return }
            self.zoomHeldForSession = false
            for tab in self.tabs { tab.setTextScale(percent: self.textScalePercent) }
            log("[WebXR] No session after the request: text scale \(self.textScalePercent)% back")
        }
    }

    private func beginSession(ar: Bool) {
        guard !isImmersive else { return }
        isAR = ar
        sessionEyeHeight = nil
        lastPlanesSent = 0
        isImmersive = true
        xrOrigin = nil
        exitAnchor = nil
        exitTarget = nil
        exitLogged = false
        exitWasHovered = false
        // The page zoom that makes text readable in the window would show the session's canvas
        // at 1.5x, one eye across the screen and the other off its edge: the page draws at 1:1
        // for the session and gets its zoom back after.
        // The view keeps its layout size: changing it here fired a resize the owner's player
        // answered by disposing its renderer, ending the session 0.2 s in (2026-11-07). The veil
        // is scaled from whatever size the view has to the screen; the shim sizes the session's
        // framebuffer itself.
        if let bounds = veil.window?.bounds { screenBounds = bounds }
        let layout = current?.webView.frame.size ?? pageSize
        veil.alpha = 1
        veil.transform = CGAffineTransform(scaleX: screenBounds.width / max(layout.width, 1), y: screenBounds.height / max(layout.height, 1))
        veil.center = CGPoint(x: screenBounds.midX, y: screenBounds.midY)
        veil.superview?.bringSubviewToFront(veil)
        handsWereSent = false
        log("[WebXR] Immersive session started: " + (ar ? "AR, the page over the passthrough" : "the page has the screen"))
    }

    func endSession() {
        guard isImmersive else { return }
        run(WebBridge.endSession)
        sessionEnded(why: "the app ended it")
    }

    private func sessionEnded(why: String) {
        guard isImmersive else { return }
        isImmersive = false
        if isAR {
            isAR = false
            for tab in tabs { tab.setTransparent(false) }
            veil.backgroundColor = .black
        }
        if zoomHeldForSession {
            zoomHeldForSession = false
            for tab in tabs { tab.setTextScale(percent: textScalePercent) }
            log("[WebXR] Text scale \(textScalePercent)% back")
        }
        veil.alpha = 0.01
        layoutVeil()
        log("[WebXR] Session ended (\(why))")
    }

    // MARK: Messages from the page

    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // WKScriptMessage is delivered on the main thread; read its body there.
        MainActor.assumeIsolated {
            guard let body = message.body as? [String: Any], let event = body["event"] as? String else { return }
            let webView = message.webView
            let from = (self.tabs + Array(self.detached.values)).first { $0.webView === webView }
            self.handle(event, body, from: from)
        }
    }

    private func handle(_ event: String, _ body: [String: Any], from tab: WebTab? = nil) {
        // A page window's page: its WebXR requests are not taken (a session fills the browser's
        // own window), and its messages are logged with its window.
        let window = tab.map { kind(of: $0) } ?? .browser
        let mark = window == .browser ? "" : " [\(window.rawValue)]"
        if window != .browser, event.hasPrefix("session") {
            log("[WebXR] A page window's page asked for a WebXR session; open it in the browser's window for that")
            return
        }
        switch event {
        case "sessionrequest": sessionRequested(ar: body["mode"] as? String == "immersive-ar")
        case "sessionstart": beginSession(ar: body["mode"] as? String == "immersive-ar")
        case "sessionend":
            if let fps = (body["fps"] as? NSNumber)?.floatValue, fps > 0 {
                UserDefaults.standard.set(fps, forKey: "webxr.lastFps")
                log(String(format: "[WebXR] The session averaged %.1f frames a second", fps))
            }
            sessionEnded(why: (body["why"] as? String).map { String($0.prefix(120)) } ?? "the page ended it")
        case "fullscreen":
            // A page's player fills its window (the helper script's full-screen): which tabs, for the bar's button.
            guard let tab else { return }
            if body["on"] as? Bool == true { fullscreenTabs.insert(ObjectIdentifier(tab)) } else { fullscreenTabs.remove(ObjectIdentifier(tab)) }
            log("[WebXR] page\(mark) full screen \(body["on"] as? Bool == true ? "on" : "off")")
        case "startpage": sendLists()
        case "console":
            let level = body["level"] as? String ?? "log"
            let text = body["text"] as? String ?? ""
            log("[WebXR] page\(mark) \(level): \(text.prefix(300))")
        case "credentials":
            guard let host = body["host"] as? String, let pass = body["pass"] as? String, !pass.isEmpty else { return }
            let user = body["user"] as? String ?? ""
            let credential = Credential(host: host, username: user, password: pass)
            if !CredentialStore.credentials(for: host).contains(credential) {
                promptTab = tab
                prompt = .save(credential)
                log("[WebXR] Offering to save the password for \(host)")
            }
        case "login":
            guard let host = body["host"] as? String, !announcedHosts.contains(host) else { return }
            announcedHosts.insert(host)
            let saved = CredentialStore.credentials(for: host)
            if !saved.isEmpty {
                promptTab = tab
                prompt = .fill(host: host, credentials: saved)
                log("[WebXR] Offering the saved login for \(host)")
            }
        case "focus":
            let has = (body["has"] as? Int ?? 0) != 0
            // A field let go in one page does not take the keyboard from another's.
            if !has, let tab, let focusedTab, tab !== focusedTab { return }
            fieldFocused = has
            if has { keyboardShown = true; focusedTab = tab } else { fieldBefore = ""; fieldAfter = "" }
        case "field":
            // Never logged: this is what the wearer is typing.
            let text = body["text"] as? String ?? ""
            let units = Array(text.utf16)
            let caret = min(max(body["caret"] as? Int ?? units.count, 0), units.count)
            fieldBefore = String(decoding: units[0..<caret], as: UTF16.self)
            fieldAfter = String(decoding: units[caret...], as: UTF16.self)
        case "click":
            log("[WebXR] page\(mark) click: \(body["hit"] ?? "") \(body["note"] ?? "")")
        case "typed", "key":
            if let note = body["note"] as? String { log("[WebXR] page \(event): \(note)") }
        case "close":
            if window != .browser { onCloseWindow?(window) } else { close() }
        default:
            break
        }
    }

    // MARK: Store

    private func tabChanged(_ tab: WebTab) {
        if let url = tab.url?.absoluteString, url.hasPrefix("afterglow://") {
            if url == "afterglow://clear-history" { clearHistory() }
        }
        persistSoon()
    }

    private func noteVisit(_ tab: WebTab) {
        guard !tab.isPrivate, let url = tab.url?.absoluteString, url.hasPrefix("http") else { return }
        if let last = state.history.first, last.url == url, Date().timeIntervalSince(last.date) < 60 { return }
        BrowserStore.visited(BrowserRecord(url: url, title: tab.title), in: &state)
        persistSoon()
    }

    private func sendLists() {
        func items(_ records: [BrowserRecord]) -> [[String: Any]] {
            records.prefix(12).map { r in
                ["url": r.url, "label": r.title.isEmpty ? (URL(string: r.url)?.host ?? r.url) : r.title,
                 "host": URL(string: r.url)?.host ?? "", "when": ISO8601DateFormatter().string(from: r.date)]
            }
        }
        var lists: [String: Any] = ["bookmarks": items(state.bookmarks), "history": items(state.history)]
        let fps = UserDefaults.standard.float(forKey: "webxr.lastFps")
        if fps > 0 { lists["webxrFps"] = Int(fps.rounded()) }
        if let data = try? JSONSerialization.data(withJSONObject: lists), let json = String(data: data, encoding: .utf8) {
            run(WebBridge.lists(json))
        }
    }

    private func persistSoon() {
        saveSoon?.cancel()
        saveSoon = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { persist() }
        }
    }

    private func persist() {
        let pageWindows = WindowKind.pageWindows.compactMap { detached[$0] }
        state.tabs = (tabs + pageWindows).filter { !$0.isPrivate }.map { tab in
            BrowserRecord(url: tab.url?.absoluteString ?? WebBridge.startPageAddress, title: tab.title,
                          window: kind(of: tab) == .browser ? nil : kind(of: tab).rawValue, site: tab.pinnedSite?.absoluteString)
        }
            .map { $0.url.hasPrefix("file://") ? BrowserRecord(url: WebBridge.startPageAddress, title: "Start") : $0 }
        state.currentTab = currentIndex
        BrowserStore.save(state)
    }

    private func run(_ script: String) { run(script, in: current) }

    private func run(_ script: String, in tab: WebTab?) {
        tab?.webView.evaluateJavaScript(script) { _, error in
            if let error, (error as NSError).code != WKError.javaScriptExceptionOccurred.rawValue {
                // Pages without the shim (file errors, blank) raise; nothing to do.
            }
        }
    }
}
