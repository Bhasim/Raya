import SwiftUI
import GameController

/// The stereo view with one thing over it: a cog in the top-right corner, outside what the lenses
/// show, with the three settings that matter outside the viewer as checked items in its dropdown
/// (owner, 2026-11-08: instead of a strip hidden behind a two-finger tap). The rest of the
/// settings live in the Settings window inside the viewer.
struct ContentView: View {
    @StateObject private var settings = Settings.shared
    @StateObject private var model = StereoModel()
    @State private var editingKey = false
    @State private var editingModel = false
    @State private var keyText = ""
    @State private var modelText = ""
    @State private var editingCity = false
    @State private var cityText = ""
    @AppStorage("raya.diagnostic") private var rayaDiagnostic = false
    @AppStorage("raya.voiceSource") private var voiceSource = "phone"
    @AppStorage("raya.geminiVoice") private var geminiVoice = GeminiSpeech.defaultVoice
    @State private var voiceRevision = 0
    @State private var shortcutFor: RayaAssistant?
    @State private var shortcutText = ""

    private var rayaLanguage: RayaLanguage { RayaLanguage(rawValue: settings.rayaLanguage) ?? .arabic }

    /// The phone's voice for the chosen language: "" is automatic (a woman's voice, best quality).
    private var phoneVoice: Binding<String> {
        Binding(get: { _ = voiceRevision; return UserDefaults.standard.string(forKey: Raya.voiceKey(rayaLanguage)) ?? "" },
                set: { UserDefaults.standard.set($0, forKey: Raya.voiceKey(rayaLanguage)); voiceRevision += 1 })
    }

    var body: some View {
        // An overlay, so its size never changes the Metal view's: as a sibling in a stack the old
        // strip stretched the view past the screen and SwiftUI animated the drawable's width.
        MetalView(model: model)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .overlay(alignment: .topTrailing) { cog }
            .background(Color.black)
            .alert("Gemini API key", isPresented: $editingKey) {
                SecureField("Paste the key", text: $keyText)
                Button("Save") {
                    RayaKeyStore.save(keyText)
                    keyText = ""
                }
                if RayaKeyStore.hasKey {
                    Button("Remove the key", role: .destructive) { RayaKeyStore.delete() }
                }
                Button("Cancel", role: .cancel) { keyText = "" }
            } message: {
                Text("Raya sends only the words you say to Gemini. The key stays in this iPhone's Keychain.")
            }
            .alert("Raya's weather city", isPresented: $editingCity) {
                TextField("Berlin" as String, text: $cityText)
                Button("Save") {
                    let trimmed = cityText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let city = RayaCommand.safeCity(trimmed) { UserDefaults.standard.set(city, forKey: "raya.city") }
                    else if trimmed.isEmpty { UserDefaults.standard.removeObject(forKey: "raya.city") }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Weather data by Open-Meteo.com, place names from GeoNames.")
            }
            .alert("Shortcut name", isPresented: Binding(get: { shortcutFor != nil }, set: { if !$0 { shortcutFor = nil } })) {
                TextField(shortcutFor?.defaultShortcut ?? "", text: $shortcutText)
                    .autocorrectionDisabled()
                Button("Save") {
                    if let assistant = shortcutFor {
                        let name = shortcutText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if name.isEmpty { UserDefaults.standard.removeObject(forKey: assistant.settingsKey) }
                        else { UserDefaults.standard.set(String(name.prefix(100)), forKey: assistant.settingsKey) }
                    }
                    shortcutFor = nil
                }
                Button("Cancel", role: .cancel) { shortcutFor = nil }
            } message: {
                Text("The exact name of your shortcut in the Shortcuts app.")
            }
            .alert("Gemini model", isPresented: $editingModel) {
                TextField(GeminiClient.defaultModel, text: $modelText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Save") {
                    let trimmed = modelText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty { UserDefaults.standard.removeObject(forKey: "raya.model") }
                    else { UserDefaults.standard.set(GeminiClient.safeModel(trimmed), forKey: "raya.model") }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Leave it empty for the default model.")
            }
    }

    private var cog: some View {
        Menu {
            Toggle("Passthrough", isOn: $settings.passthrough)
            Toggle("3DoF", isOn: Binding(get: { settings.degreesOfFreedom == 3 },
                                         set: { settings.degreesOfFreedom = $0 ? 3 : 6 }))
            Toggle("Phone view", isOn: $settings.phoneView)
            Toggle("Tap where you touch", isOn: $settings.tapAtPoint)
            Toggle("Heat and battery chip", isOn: $settings.statusChip)
            Section {
                Toggle("Raya voice assistant", isOn: $settings.rayaEnabled)
                Picker("Raya's language", selection: $settings.rayaLanguage) {
                    ForEach(RayaLanguage.allCases, id: \.rawValue) { Text(verbatim: $0.name).tag($0.rawValue) }
                }
                Picker("Voice source", selection: $voiceSource) {
                    Text("iPhone voice").tag("phone")
                    Text("Gemini voice").tag("gemini")
                }
                Picker("Raya's voice", selection: phoneVoice) {
                    Text("Automatic: a woman's voice").tag("")
                    ForEach(Raya.choices(for: rayaLanguage)) { Text(verbatim: $0.label).tag($0.id) }
                }
                Picker("Gemini voice", selection: $geminiVoice) {
                    ForEach(GeminiSpeech.voices) { Text(verbatim: $0.name + " · " + $0.style).tag($0.name) }
                }
                Button("Hear the voice") { model.renderer?.raya?.preview() }
                Button("ChatGPT shortcut…") { shortcutText = RayaAssistant.chatgpt.shortcutName; shortcutFor = .chatgpt }
                Button("Gemini shortcut…") { shortcutText = RayaAssistant.gemini.shortcutName; shortcutFor = .gemini }
                Button("Gemini API key…") { keyText = ""; editingKey = true }
                Button("Raya's weather city…") {
                    cityText = UserDefaults.standard.string(forKey: "raya.city") ?? ""
                    editingCity = true
                }
                Toggle("Raya diagnostic log", isOn: $rayaDiagnostic)
                Button("Gemini model…") {
                    modelText = UserDefaults.standard.string(forKey: "raya.model") ?? ""
                    editingModel = true
                }
            } header: {
                Text(verbatim: "Raya")
            }
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .accessibilityLabel("Settings")
        .padding(.top, 4)
        .padding(.trailing, 4)
    }
}

/// Owns the renderer and the AR session for the view's lifetime.
@MainActor
final class StereoModel: ObservableObject {
    let thermal = ThermalLog()
    let dictation = Dictation()
    private(set) var renderer: Renderer?
    private var started = false

    /// Builds the renderer for the screen the view landed on, then starts tracking. The screen's
    /// size is what the lens geometry is built from, so nothing can start before there is one.
    func start(on screen: UIScreen) {
        guard !started else { return }
        started = true
        renderer = Renderer(settings: Settings.shared, thermal: thermal, screen: screen)
        guard let renderer else { return }
        renderer.onDictate = { [weak self] in self?.dictate() }
        renderer.startSource()
        NotificationCenter.default.addObserver(forName: .afterglowBackground, object: nil, queue: .main) { _ in MainActor.assumeIsolated { renderer.appBackgrounded() } }
        NotificationCenter.default.addObserver(forName: .afterglowForeground, object: nil, queue: .main) { _ in MainActor.assumeIsolated { renderer.appForegrounded() } }
    }

    /// Push to talk: a press starts listening, the next stops it and types what was heard.
    func dictate() {
        guard let renderer else { return }
        if dictation.listening {
            dictation.stop()
            return
        }
        // Raya gives the microphone up while the dictation has it.
        renderer.raya?.setSuspended("dictation", true)
        Task { @MainActor in
            guard await dictation.requestPermission() else { renderer.raya?.setSuspended("dictation", false); return }
            dictation.start { text in
                renderer.raya?.setSuspended("dictation", false)
                guard !text.isEmpty else { return }
                if renderer.places != nil, renderer.isPromptingForPlace { renderer.places?.generate(prompt: text); renderer.endPlacePrompt() }
                else if let media = renderer.media, media.isFiles { media.type(text) } else { renderer.browser?.type(text) }
            }
            // It may not have started (no recogniser for the language): Raya takes the microphone back.
            if !dictation.listening { renderer.raya?.setSuspended("dictation", false) }
        }
    }
}

/// A UIView whose layer is a CAMetalLayer at the screen's native resolution, driven by a display
/// link at the frame rate the settings ask for.
struct MetalView: UIViewRepresentable {
    let model: StereoModel

    func makeUIView(context: Context) -> MetalLayerView {
        let view = MetalLayerView()
        view.model = model
        return view
    }

    func updateUIView(_ uiView: MetalLayerView, context: Context) {}
}

final class MetalLayerView: UIView, UIKeyInput, UIGestureRecognizerDelegate {
    var model: StereoModel?
    private var displayLink: CADisplayLink?
    private var frameRate = 0
    private var lastSizeLog: Double = 0

    override class var layerClass: AnyClass { CAMetalLayer.self }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        backgroundColor = .black
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        // Three drawables. With two the loop blocked a whole frame on every drawable and the rate
        // halved to 30 fps (measured 2026-11-06); with three it runs up to two frames ahead of the
        // display, and the renderer measures how late each frame really appears and predicts the
        // head pose to that moment instead.
        metalLayer.maximumDrawableCount = 3
        metalLayer.presentsWithTransaction = false
        metalLayer.device = MTLCreateSystemDefaultDevice()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window {
            model?.start(on: window.screen)
            model?.renderer?.attach(window: window)
            if let device = model?.renderer?.device { metalLayer.device = device }
            installGestures()
            updateDrawableSize()
            startDisplayLink()
        } else {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        guard let scale = window?.screen.nativeScale else { return }
        metalLayer.contentsScale = scale
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if size.width > 0 && size.height > 0 && metalLayer.drawableSize != size {
            metalLayer.drawableSize = size
            let now = CACurrentMediaTime()
            if now - lastSizeLog > 1 {
                lastSizeLog = now
                log("[Stereo] Drawable \(Int(size.width))x\(Int(size.height)) px (scale \(scale))")
            }
        }
    }

    private var gesturesInstalled = false
    private var lastPan = CGPoint.zero

    // A tap selects where it lands (the phone view) or at the gaze, a double tap brings up the
    // system keyboard for typing, a long press ends an immersive session, a drag turns the head
    // when nothing tracks it (the Simulator) and otherwise scrolls the page or swipes between
    // pictures.
    private func installGestures() {
        guard !gesturesInstalled else { return }
        gesturesInstalled = true
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.cancelsTouchesInView = false
        tap.require(toFail: doubleTap)
        addGestureRecognizer(tap)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 3.0
        addGestureRecognizer(hold)
        // The phone view's two-finger pinch resizes the window in the middle (this fork).
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)
        // Two fingers dragging move the window at the centre, at the same time as a pinch resizes it.
        let twoPan = UIPanGestureRecognizer(target: self, action: #selector(twoFingerPanned(_:)))
        twoPan.minimumNumberOfTouches = 2
        twoPan.maximumNumberOfTouches = 2
        twoPan.delegate = self
        addGestureRecognizer(twoPan)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let p = gesture.location(in: self)
        guard bounds.width > 0, bounds.height > 0 else { return }
        if Settings.shared.phoneView {
            model?.renderer?.screenTapped(at: SIMD2(Float(p.x / bounds.width), Float(p.y / bounds.height)))
        } else {
            model?.renderer?.screenTapped()
        }
    }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        // Only with a keyboard connected: the viewer's button taps the screen, and a double tap
        // brought up the phone's own keyboard, unseen in the viewer, whose keys the next taps
        // then pressed ("u", Enter: a search instead of WhatsApp, phone round 13).
        guard isFirstResponder || GCKeyboard.coalesced != nil else {
            log("[Phone] Double tap: no keyboard connected, the phone's keyboard stays hidden")
            return
        }
        if isFirstResponder { resignFirstResponder() } else { becomeFirstResponder() }
        log("[Phone] Keyboard \(isFirstResponder ? "shown" : "hidden")")
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        guard Settings.shared.phoneView else { return }
        let ended = gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed
        model?.renderer?.screenPinched(scale: Float(gesture.scale), ended: ended)
    }

    private var lastTwoPan = CGPoint.zero

    @objc private func twoFingerPanned(_ gesture: UIPanGestureRecognizer) {
        guard Settings.shared.phoneView, bounds.width > 0, bounds.height > 0 else { return }
        let t = gesture.translation(in: self)
        if gesture.state == .began { lastTwoPan = .zero }
        let dx = Float((t.x - lastTwoPan.x) / bounds.width), dy = Float((t.y - lastTwoPan.y) / bounds.height)
        lastTwoPan = t
        model?.renderer?.screenTwoFingerPanned(dx: dx, dy: dy)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        (gestureRecognizer is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
            || (gestureRecognizer is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
    }

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began { model?.renderer?.screenHeld() }
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.translation(in: self)
        if gesture.state == .began { lastPan = .zero }
        let dx = Float(point.x - lastPan.x), dy = Float(point.y - lastPan.y)
        lastPan = point
        model?.renderer?.panned(dx: dx, dy: dy, ended: gesture.state == .ended, totalDx: Float(point.x))
    }

    // The system keyboard's text, for the phone view's double tap.
    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }
    var keyboardType: UIKeyboardType = .webSearch
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    func insertText(_ text: String) {
        if text == "\n" { model?.renderer?.typedKey("Enter"); resignFirstResponder() } else { model?.renderer?.typed(text) }
    }
    func deleteBackward() { model?.renderer?.typedKey("Backspace") }

    private func startDisplayLink() {
        displayLink?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        applyFrameRate(force: true)
    }

    private func applyFrameRate(force: Bool = false) {
        guard let renderer = model?.renderer, let link = displayLink else { return }
        let fps = renderer.applySettings()
        if fps != frameRate || force {
            frameRate = fps
            link.preferredFrameRateRange = CAFrameRateRange(minimum: Float(fps), maximum: Float(fps), preferred: Float(fps))
            FrameTimingLog.displayHz = fps
            log("[Stereo] Target \(fps) fps, max queued frames 2, display link \(fps) Hz")
        }
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let renderer = model?.renderer else { return }
        applyFrameRate()
        renderer.draw(to: metalLayer, timestamp: link.timestamp, targetTimestamp: link.targetTimestamp)
    }
}
