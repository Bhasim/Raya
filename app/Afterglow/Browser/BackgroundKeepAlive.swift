import AVFoundation
import WebKit
import UIKit

/// Keeps the app, and a WhatsApp Web page in it, running while the wearer is in the WhatsApp app
/// on the same phone to link it (phone round 13: iOS paused the app in the background within
/// seconds, the page stopped mid-link and WhatsApp said "Could not link device"). While a
/// WhatsApp Web page is open and the app goes to the background, the app plays silence (the
/// "audio" background mode) and the page an inaudible tone, so WebKit keeps the page going too;
/// both stop when the app comes back, or after ten minutes. Logs [Background].
@MainActor
final class BackgroundKeepAlive {
    private var player: AVAudioPlayer?
    private var task: UIBackgroundTaskIdentifier = .invalid
    private var stopper: Task<Void, Never>?
    private static let maxSeconds: Double = 600

    /// Starts keeping alive, if `pages` (the open pages that need it) is not empty.
    func start(pages: [WKWebView]) {
        guard !pages.isEmpty, player == nil else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)
            let player = try AVAudioPlayer(data: Self.silence())
            player.numberOfLoops = -1
            player.volume = 0
            player.play()
            self.player = player
        } catch {
            log("[Background] Could not start keeping the app awake: \(error.localizedDescription)")
            return
        }
        task = UIApplication.shared.beginBackgroundTask(withName: "linking") { [weak self] in
            MainActor.assumeIsolated { self?.stop(pages: []) }
        }
        for page in pages { page.evaluateJavaScript(Self.toneOn, completionHandler: nil) }
        log("[Background] Keeping the app and \(pages.count) WhatsApp page(s) awake in the background")
        stopper = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.maxSeconds))
            if !Task.isCancelled { self?.stop(pages: pages) }
        }
    }

    func stop(pages: [WKWebView]) {
        stopper?.cancel()
        stopper = nil
        guard player != nil else { return }
        player?.stop()
        player = nil
        for page in pages { page.evaluateJavaScript(Self.toneOff, completionHandler: nil) }
        if task != .invalid { UIApplication.shared.endBackgroundTask(task); task = .invalid }
        log("[Background] Stopped keeping the app awake")
    }

    /// An inaudible tone in the page: WebKit keeps a page that plays sound running.
    private static let toneOn = """
    (() => { try {
      const C = window.AudioContext || window.webkitAudioContext; if (!C || window.__agKeep) return;
      const c = new C(), o = c.createOscillator(), g = c.createGain();
      g.gain.value = 0.0005; o.frequency.value = 30; o.connect(g); g.connect(c.destination); o.start(); c.resume();
      window.__agKeep = c;
    } catch (e) {} })()
    """
    private static let toneOff = "(() => { try { if (window.__agKeep) { window.__agKeep.close(); window.__agKeep = null; } } catch (e) {} })()"

    /// One second of silence as a WAV file (8 kHz, 16-bit, mono).
    private static func silence() -> Data {
        let rate: UInt32 = 8000, samples = rate
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + samples * 2)
        d.append(contentsOf: Array("WAVE".utf8)); d.append(contentsOf: Array("fmt ".utf8))
        u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(samples * 2)
        d.append(Data(count: Int(samples) * 2))
        return d
    }
}
