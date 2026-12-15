@preconcurrency import Metal
import QuartzCore
import UIKit
import simd
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// The stereo rig. Each frame: the head pose predicted to the frame's display time, both eyes drawn
/// in one pass with vertex amplification into a two-slice texture array (the eye texture), then
/// that texture warped onto the screen through the viewer's lens distortion. The eye texture's
/// size follows the render scale; the lens geometry follows the screen's physical size.
@MainActor
final class Renderer {
    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let library: MTLLibrary
    private var skyPipeline: MTLRenderPipelineState!
    private var floorPipeline: MTLRenderPipelineState!
    private var passthroughPipeline: MTLRenderPipelineState!
    private var depthPassthroughPipeline: MTLRenderPipelineState!
    private var distortionPipeline: MTLRenderPipelineState!
    private var overlayPipeline: MTLRenderPipelineState!
    private var quadPipeline: MTLRenderPipelineState!
    private var mediaPipeline: MTLRenderPipelineState!
    private var mediaQuadPipeline: MTLRenderPipelineState!
    private var surfacePipeline: MTLRenderPipelineState!
    private var occlusionPipeline: MTLRenderPipelineState!
    private var overlayDepthPipeline: MTLRenderPipelineState!
    private var meshPipeline: MTLRenderPipelineState!
    private var meshBlendPipeline: MTLRenderPipelineState!
    private var glowPipeline: MTLRenderPipelineState!
    private var depthTestNoWriteState: MTLDepthStencilState!
    private var scene3D = Scene3D()
    private var glowBuffers: [MTLBuffer] = []
    private var glowBufferIndex = 0
    private var depthTexture: MTLTexture?
    private var depthTestState: MTLDepthStencilState!
    private var depthWriteState: MTLDepthStencilState!
    private var depthNoneState: MTLDepthStencilState!
    /// The hand hologram's "cover each pixel once" test (Shaders.metal, overlayMaskVertex).
    private var handMaskState: MTLDepthStencilState!
    private var handMaskPipeline: MTLRenderPipelineState!
    private var surfaceBuffers: [MTLBuffer] = []
    private var surfaceBufferIndex = 0
    private(set) var media: MediaApp?
    private(set) var places: PlacesApp?
    private var blitPipeline: MTLRenderPipelineState!
    private(set) var recorder: EyeRecorder?
    private(set) var games: GameHost?
    private let controllers = Controllers()
    private let watch = WatchReceiver()
    private(set) var windows: WindowManager?
    private var home: HomeMenu?
    private var settingsWindow: SettingsWindow?
    private var music: MusicApp?
    private(set) var lock: AppLock?
    /// Raya, the voice assistant (Voice/Raya.swift).
    private(set) var raya: Raya?
    /// Heat, battery and time high on the right (Home/StatusChip.swift).
    private var statusChip: StatusChip?
    /// The hand's ring menu: an open palm opens a ring of the apps round the hand (HandRingMenu).
    private var handRing: HandRingMenu?
    private let fingerPointer = FingerPointer()
    /// The finger laser is aiming this frame: the pointer follows it, and its dot is grey.
    private var fingerNow = false
    private var fingerDotAt: SIMD3<Float>?
    /// Whether the finger's dot is on a button or an icon (not on a page or a picture), and the
    /// dwell on it: half a second there opens it, once, until the dot moves away.
    private var fingerPressableNow = false
    private var fingerPageNow = false
    private var fingerToolbarNow = false
    private var fingerLoggedAt: Double = 0
    private var fingerDwellAnchor: SIMD3<Float>?
    private var fingerDwellStart: Double = 0
    private var fingerDwellFired = false
    private var fingerDwellProgress: Float = 0
    /// A resize with the hands or two fingers in progress, and a corner being dragged.
    private var zoom: ZoomGesture?
    private var cornerDrag: WindowKind?
    /// A pinch kept still on a window grabs it (blue glow) and it follows the hand (Hands/GrabGesture.swift).
    private var grab = GrabGesture()
    /// Smooths the grabbed window's centre: the hand's tremble, times the grab's gain, shook the
    /// window (phone round 7). Strong while the hand is nearly still, almost none on a fast move.
    private var grabSmoother = OneEuroFilter(minCutoff: 0.7, beta: 5)
    /// The phone view's two-finger pan since the last frame, in screen fractions.
    private var phonePan = SIMD2<Float>(0, 0)
    /// The phone view's two-finger pinch: its scale since it began, and whether it ended.
    private var phonePinch: (scale: Float, ended: Bool)?
    private var pinchHeldFrames = 0
    private var promptingForPlace = false
    private var placeEdit = TextEdit()
    private var placePrompt: String { placeEdit.text }
    private var gridColor = SIMD4<Float>(0, 0, 0, 0)
    private var floorScroll: Float = 0
    /// A synthetic hand for the Simulator (`fakehand` in the test script).
    private var fakeHand: (pinched: Bool, punchUntil: Double)?
    private var castEye = 0
    private var surfaceDrawLogged = false
    private var environment = PlacesApp.Choice.synthwave
    private var panoramaKeep: MTLTexture?
    private var nightAmount: Float = 0
    private var overlayUnoccludedStart = 0
    private var surfacesAppear: Float = 0
    private var quadBuffers: [MTLBuffer] = []
    private var quadBufferIndex = 0
    /// The browser and its panels in the scene; nil until opened.
    private(set) var browser: Browser?
    private var chrome: ChromePanel?
    private var keyboard: KeyboardPanel?
    private var uiWindow: UIWindow?
    private var toolbar: Toolbar?
    private(set) var openApp: AppKind?
    /// Input for the frame: a pinch that began, a tap, a double tap on the viewer.
    /// How many hands pinched last frame.
    private var pinchedHandsWas = 0
    private let tapRequests = LockedValue<Int>(0)
    private var watchSelectsSeen = 0
    private var doubleTapTarget: SIMD2<Float>?
    private var doubleTapPending = false
    /// Desk mode: with no tracking (the Simulator), a drag turns the head.
    private(set) var deskYaw: Float = 0
    private(set) var deskPitch: Float = 0
    var onDictate: (() -> Void)?
    private var overlay = HandOverlay()
    /// Whether a gaze pointer was drawn this frame; if none was, one is drawn straight ahead.
    private var reticleThisFrame = false
    /// A pinch begun on the page: a tap when it ends where it began, a scroll when it moves
    /// (phone round 12, like a finger on a phone: there was no way to scroll by hand).
    private struct PageTouch {
        var start: SIMD3<Float>
        var uv: SIMD2<Float>
        var lastAlong: Float = 0
        var scrolling = false
        var grabbed = false
        var seen: Double = 0
        /// The window whose page it is: the browser's own, or a page window.
        var target: WindowKind = .browser
        /// That window's up, along which the hand's movement scrolls.
        var up = SIMD3<Float>(0, 1, 0)
    }
    private var pageTouch: PageTouch?
    /// How far up or down the hand moves (metres) before a pinch on the page scrolls it.
    private static let scrollStart: Float = 0.012
    /// Metres of hand movement that scroll the page by one screen.
    private static let metresPerScreen: Float = 0.13
    private var grabDemo = GrabDemo()
    private var overlayBuffers: [MTLBuffer] = []
    private var overlayBufferIndex = 0

    private let screen: ScreenMetrics
    private let lens: LensDistortion
    private var meshBuffer: MTLBuffer!
    private var indexBuffer: MTLBuffer!
    private var indexCount = 0

    private var eyeTexture: MTLTexture?
    private var eyeTextureScale: Float = 0
    private var currentScale: Float = 1
    private var cappedScale: Float = 1

    private let inflight = DispatchSemaphore(value: 2)
    private let frames = FrameTimingLog()
    private let lastGpuMs = LockedValue<Double>(0)
    /// How long after the display link's target time frames actually reach the screen, smoothed:
    /// the drawable's presented time against the target it was built for. Added to the prediction
    /// horizon, so the head pose is predicted to when the picture is really seen.
    private let presentLagMs = LockedValue<Double>(0)
    private let launchTime = CACurrentMediaTime()
    private var lastPoseLog: Double = 0
    private var lastSettingsText = ""
    private var dumped = false
    private var homeOpened = false
    private var wasImmersive = false
    /// The running game, by identity: a different game is a change as much as a start or a stop.
    private var lastGameID: ObjectIdentifier?
    /// When to re-hang the windows after a 6DoF/3DoF switch.
    private var recentreAfterSwitch: Double?
    private var summaryShown = false
    private var dofBeforeGame: Int?
    private var lastDrawnFrameTime: Double = 0
    private var drawnFrames = 0
    private var immersiveSince: Double = 0
    private var dofBeforeSession: Int?
    private var handHzBeforeSession: Int?
    private var rideTransform = matrix_identity_float4x4
    /// Phone view: a tap this frame at a point on the screen (0-1 across and down), which is
    /// where the pointer goes for the frame; the pointer otherwise sits at the screen's centre.
    private var tapPoint: SIMD2<Float>?
    private var pendingTapPoint: SIMD2<Float>?
    private var phoneFov: SIMD2<Float> = SIMD2(1, 1)   // tan of the half angles, x and y
    private(set) var hasTracking = false
    private var eyeTexturePhone = false
    private let amplifies: Bool

    /// The camera and head pose source in use; swapped when the degrees of freedom change.
    private(set) var source: CameraSource
    private var sourceDof = 0
    let settings: Settings
    let thermal: ThermalLog

    /// The eyes' midpoint relative to the camera, in camera axes (x right, y up, z back), metres.
    private let cameraToEyes: SIMD3<Float>
    private let floorHeight: Float = -1.6
    /// How far the eyes have moved onto the camera (1) from their real place (0): with passthrough
    /// on they sit at the camera, so the hands and anything placed line up with the camera image,
    /// which is drawn as if seen from there. Eased over half a second, as the Unity app does.
    private var eyesAtCamera: Float = 0
    private var lastDrawTime: Double = 0
    private var headSmoother = HeadSmoother()
    private var ultraProbe: UltraWideProbe?

    init?(settings: Settings, thermal: ThermalLog, screen uiScreen: UIScreen) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else {
            SessionLog.shared.error("[Stereo] No Metal device")
            return nil
        }
        self.device = device
        self.commandQueue = queue
        self.library = library
        self.settings = settings
        self.thermal = thermal
        self.screen = ScreenMetrics.of(uiScreen)
        self.lens = LensDistortion(viewer: .afterglowViewer, screenWidthMeters: screen.widthMeters,
                                   screenHeightMeters: screen.heightMeters)
        self.cameraToEyes = SIMD3<Float>(settings.cameraToEyesMm) / 1000
        let hands = settings.hands ? HandTracker(hertz: settings.handHz, useDepth: settings.handDepth) : nil
        self.source = Self.makeSource(dof: settings.degreesOfFreedom, device: device, hands: hands, settings: settings)
        self.sourceDof = settings.degreesOfFreedom

        // The simulator's Metal has no vertex amplification: there each eye gets its own pass
        // into its slice (drawEyes), which is the same picture at twice the draw calls.
        amplifies = device.supportsVertexAmplificationCount(2)
        do {
            try buildPipelines()
        } catch {
            SessionLog.shared.error("[Stereo] Pipelines: \(error)")
            return nil
        }
        buildDistortionMesh()
        FrameTimingLog.screenMaximum = uiScreen.maximumFramesPerSecond
        logSetup()
    }

    private static func makeSource(dof: Int, device: MTLDevice, hands: HandTracker?, settings: Settings) -> CameraSource {
        if dof == 3 {
            return UltraWideController(device: device, hands: hands)
        }
        return ARController(device: device, preferUltraWide: settings.ultraWide, hands: hands, wantsDepth: settings.handDepth)
    }

    /// The window the app is in: the browser's veiled web view lives in it.
    /// The dock ahead of the head, below whatever hangs there: the windows' bottoms, and what
    /// hangs under them. Windows taller than the dock's usual height came down over it (owner,
    /// 2026-11-08).
    private func placeDock(_ head: simd_float4x4) {
        var ceiling: Float?
        let position = head.columns.3.xyz
        let forward = G.flat(-head.columns.2.xyz)
        for w in windows?.visible ?? [] {
            let to = G.flat(w.pane.centre - position)
            guard simd_dot(to, forward) > cos(Float.pi / 3.5) else { continue }
            var bottom = w.pane.centre.y - w.pane.heightMeters / 2
            let typing = (w.kind == .files && media?.screen == .items) || (w.kind == .browser && (browser?.keyboardShown ?? false)) || (w.kind == .places && promptingForPlace)
            if typing, let keyboard { bottom -= keyboard.panel.pane.heightMeters + 0.03 }
            if w.kind == .media || w.kind == .files, media?.screen == .viewing, let media { bottom -= media.controls.pane.heightMeters + 0.05 }
            ceiling = min(ceiling ?? bottom, bottom)
        }
        toolbar?.place(ahead: head, below: ceiling)
    }

    /// The places, made when first wanted: their window, the portal, or a place to bring back.
    @discardableResult
    private func makePlaces() -> PlacesApp {
        if let places { return places }
        let p = PlacesApp(device: device)
        p.onChoice = { [weak self, weak p] choice in
            self?.environment = choice
            if p?.restoring == true { return }
            self?.settings.passthrough = (choice == .room)
            if case .room = choice { self?.settings.surfaces = true }
        }
        p.onWantPrompt = { [weak self] in self?.promptingForPlace = true; self?.placeEdit = TextEdit() }
        p.onWantPhotos = { [weak self, weak p] in
            guard let root = self?.uiWindow?.rootViewController, let p else { return }
            PlacesPhotoPicker.shared.present(from: root) { urls in p.add(urls: urls) }
        }
        places = p
        return p
    }

    func attach(window: UIWindow) {
        uiWindow = window
        // The place chosen last time, with no window opened for it.
        if PlacesApp.hasSavedPlace, places == nil { makePlaces().restoreSaved() }
        keyboard = KeyboardPanel(device: device)
        controllers.start()
        watch.onSelect = { [weak self] in self?.tapRequests.value = 3 }
        watch.onScroll = { [weak self] dy in self?.crownTurned(dy: dy) }
        watch.start()
        let windows = WindowManager(device: device)
        windows.onClose = { [weak self] kind in self?.windowClosed(kind) }
        self.windows = windows
        let home = HomeMenu(device: device)
        // The app takes Home's place: Home closes first, so the window lands where it was.
        home.onLaunch = { [weak self] kind in self?.windows?.close(.home); self?.launch(kind) }
        home.onLock = { [weak self] in self?.lock?.lock(reason: "the menu") }
        home.onSite = { [weak self] site in self?.openSite(site) }
        home.onAssistant = { [weak self] assistant in self?.startAssistant(assistant) }
        self.home = home
        let lock = AppLock(device: device)
        self.lock = lock
        let settingsWindow = SettingsWindow(device: device, settings: settings)
        settingsWindow.hasPasscode = { [weak self] in self?.lock?.isSet ?? false }
        settingsWindow.onSetPasscode = { [weak self] in self?.lock?.beginSettingNew() }
        settingsWindow.onRemovePasscode = { [weak self] in self?.lock?.removePasscode() }
        self.settingsWindow = settingsWindow
        let raya = Raya(device: device, settings: settings)
        raya.perform = { [weak self] command in self?.performRaya(command) ?? false }
        self.raya = raya
        statusChip = StatusChip(device: device)
        let ring = HandRingMenu(device: device)
        ring.onChoose = { [weak self] choice in self?.handRingChose(choice) }
        handRing = ring
        wireSource()
        let toolbar = Toolbar(device: device, settings: settings)
        toolbar.onLaunch = { [weak self] app in self?.launch(app) }
        toolbar.onMore = { [weak self] in self?.launch(WindowKind.home) }
        toolbar.onRestore = { [weak self] kind in self?.launch(kind) }
        toolbar.onMusic = { [weak self] action in
            guard let self else { return }
            if self.music == nil { self.music = MusicApp(device: self.device) }
            switch action { case "prev": self.music?.press("prevTrack"); case "next": self.music?.press("nextTrack"); default: self.music?.press("play") }
        }
        toolbar.onRecentre = { [weak self] in self?.recentre() }
        toolbar.onCloseApp = { [weak self] in self?.closeApp() }
        toolbar.onRecord = { [weak self] eye in self?.toggleRecording(eye: eye) }
        toolbar.isRecording = { [weak self] in self?.isRecording ?? false }
        toolbar.place(ahead: lastHead)
        self.toolbar = toolbar
        source.predictor.onTap = { [weak self] kind in
            self?.tapRequests.value = kind
        }
    }

    func openBrowser() {
        guard browser == nil, let uiWindow else { return }
        let fovs = Eye.allCases.map { lens.fieldOfView($0) }
        let config = WebBridge.Config(screenMeters: SIMD2(screen.widthMeters, screen.heightMeters),
                                      screenToLens: lens.viewer.screenToLensDistance, interLens: lens.viewer.interLensDistance,
                                      yEyeOffset: lens.yEyeOffsetMeters, k: lens.viewer.distortionCoefficients, fov: fovs,
                                      hasPosition: source.degreesOfFreedom == 6,
                                      screenPixels: SIMD2(screen.pixelWidth, screen.pixelHeight), renderScale: settings.renderScalePercent)
        let browser = Browser(device: device, config: config, textScalePercent: settings.textScalePercent)
        browser.onCloseWindow = { [weak self] kind in self?.windows?.close(kind) }
        browser.onReopenWindow = { [weak self] kind in self?.launch(kind) }
        self.browser = browser
        chrome = ChromePanel(device: device)
        browser.open(in: uiWindow, head: lastHead, launchURL: settings.launchURL.flatMap { URL(string: WebBridge.normalizeAddress($0)) })
        layoutPanels()
    }

    func closeBrowser() {
        browser?.close()
        browser = nil
        chrome = nil
    }

    /// Opens an app as a window (several can be open at once).
    func launch(_ kind: WindowKind) {
        guard let windows else { return }
        let aspect: Float
        switch kind {
        case .browser, .web2, .web3: aspect = 1280.0 / 800.0
        case .media, .files: aspect = 1.6
        case .games: aspect = 1600.0 / 760.0
        case .gameControls: aspect = 1600.0 / 300.0
        case .places: aspect = 1600.0 / 900.0
        case .settings: aspect = 1.4
        case .music: aspect = 1400.0 / 760.0
        case .home: aspect = 1600.0 / 900.0
        }
        // Music is a small remote, not a wall (owner, 2026-11-08: still giant).
        // The browser's bar stands above its chrome, so it hangs lower for the whole to stay centred.
        let isNew = windows.window(kind) == nil
        let window = windows.open(kind, head: lastHead, aspect: aspect, width: kind == .music ? 1.0 : nil, headroom: kind == .browser ? 0.26 : 0)
        switch kind {
        case .browser:
            toolbar?.noteOpened(.browser)
            settings.browserOpen = true
            if browser == nil { openBrowser() }
            // Back after its own window was closed while page windows stayed: a fresh tab.
            if let browser, browser.tabs.isEmpty { browser.newTab(private: false, url: nil) }
            browser?.window = window.pane
            // The window's bar sits above the browser's own chrome.
            window.barGap = (chrome?.panel.pane.heightMeters ?? 0.23) + 0.03
        case .media, .files:
            toolbar?.noteOpened(kind == .media ? .media : .files)
            if media == nil || (media?.isFiles ?? false) != (kind == .files) {
                media?.close()
                let m = MediaApp(device: device)
                m.onPickFolder = { [weak self] in
                    guard let self, let root = self.uiWindow?.rootViewController, let files = self.media?.files else { return }
                    files.pickFolder(from: root)
                }
                if kind == .files { m.openFiles(head: lastHead) } else { m.open(head: lastHead) }
                media = m
            }
        case .games:
            toolbar?.noteOpened(.games)
            if games == nil {
                let g = GameHost(device: device)
                g.open(head: lastHead)
                if let ride = g.games.compactMap({ $0 as? GridRide }).first {
                    ride.onNextWorld = { [weak self] in
                        guard let self else { return }
                        if self.places == nil { self.launch(WindowKind.places); self.windows?.minimize(.places) }
                        self.places?.nextWorld()
                    }
                }
                if let portal = g.games.compactMap({ $0 as? PortalGame }).first {
                    // Through the gate is another place (a photosphere); back through is the room
                    // (owner, 2026-11-08: a colour change alone was lacklustre).
                    portal.onWorldChange = { [weak self] world in
                        guard let self else { return }
                        if world == 0 {
                            if let places = self.places { places.chooseRoom() } else { self.environment = .room; self.settings.passthrough = true }
                        } else {
                            if self.places == nil { self.launch(WindowKind.places); self.windows?.minimize(.places) }
                            self.places?.showWorld(world)
                        }
                    }
                }
                g.music = music
                games = g
            }
        case .places:
            toolbar?.noteOpened(.environments)
            makePlaces().open(head: lastHead)
        case .music:
            if music == nil { music = MusicApp(device: device) }
            games?.music = music
        case .settings, .home, .gameControls:
            break
        case .web2, .web3:
            // A new page window: the smallest size, its page already moved out of the browser.
            guard isNew else { break }
            window.sizeIndex = 0
            window.pane.widthMeters = AppWindow.widths[0] * AppWindow.openScale
            window.layoutBar()
            window.placeBar()
        }
        log("[Home] Opened \(kind.rawValue)")
    }

    private func windowClosed(_ kind: WindowKind) {
        switch kind {
        case .browser:
            // Only this window closes: page windows still open keep the browser going.
            if let browser, !browser.detached.isEmpty { browser.closeMainTabs() } else { settings.browserOpen = false; closeBrowser() }
        case .web2, .web3:
            browser?.closeDetached(kind)
            // The last of the browser's windows closed: the browser closes.
            if windows?.window(.browser) == nil, browser?.detached.isEmpty == true { settings.browserOpen = false; closeBrowser() }
        case .media, .files: media?.close(); media = nil
        case .games: games = nil; gridColor = SIMD4(0, 0, 0, 0)
        case .places: places = nil
        case .music: music = nil
        case .settings, .home: break
        case .gameControls: games?.press("stop")   // closing a game's controls ends the game
        }
    }

    func launch(_ app: AppKind) {
        switch app {
        case .browser: launch(WindowKind.browser)
        case .media: launch(WindowKind.media)
        case .files: launch(WindowKind.files)
        case .games: launch(WindowKind.games)
        case .environments: launch(WindowKind.places)
        case .settings: launch(WindowKind.settings)
        }
        }

    var isPromptingForPlace: Bool { promptingForPlace }
    func endPlacePrompt() { promptingForPlace = false }
    /// Leaving the app: Raya lets go of the microphone (nothing keeps the app running in the
    /// background any more), and listens again when the wearer comes back.
    func appBackgrounded() { lock?.backgrounded(); raya?.setSuspended("background", true) }
    func appForegrounded() { lock?.foregrounded(); raya?.setSuspended("background", false) }

    /// Carries out one of Raya's commands with the app's own window and browser calls. False when
    /// it names a window that isn't open.
    func performRaya(_ command: RayaCommand) -> Bool {
        guard let windows else { return false }
        switch command {
        case .open(let kind):
            if kind == .home { launch(WindowKind.home) } else { windows.close(.home); launch(kind) }
        case .goHome:
            launch(WindowKind.home)
        case .close(let kind):
            guard windows.window(kind) != nil else { return false }
            windows.close(kind)
        case .minimize(let kind):
            guard windows.window(kind) != nil else { return false }
            windows.minimize(kind)
        case .restore(let kind):
            guard windows.window(kind) != nil else { return false }
            launch(kind)
        case .resize(let kind, let larger):
            guard let w = windows.window(kind) else { return false }
            return resizeByStep(w, larger: larger)
        case .front(let action):
            guard let w = frontWindow() else { return false }
            switch action {
            case .close: windows.close(w.kind)
            case .minimize: windows.minimize(w.kind)
            case .larger: return resizeByStep(w, larger: true)
            case .smaller: return resizeByStep(w, larger: false)
            case .left: turn(w, left: true)
            case .right: turn(w, left: false)
            }
        case .move(let kind):
            guard let w = windows.window(kind) else { return false }
            w.minimized = false
            // In front, at the distance the wearer keeps it at (owner, 2026-12-15).
            w.pane.place(ahead: lastHead, distance: w.grabDistance)
            w.pane.centre.y += WindowManager.lift - w.barGap / 2
            w.placeBar()
        case .moveSide(let kind, let left):
            // "Open the browser on the right": opened first when it isn't.
            if windows.window(kind) == nil, kind != .home { windows.close(.home); launch(kind) }
            guard let w = windows.window(kind) else { return false }
            turn(w, left: left)
        case .recentre:
            windows.rearrange(head: lastHead)
            recentre()
        case .openURL(let url):
            openInBrowser(url)
        case .search(let query):
            guard let url = RayaCommand.searchURL(query) else { return false }
            openInBrowser(url)
        case .passthrough(let on):
            settings.passthrough = on ?? !settings.passthrough
        case .hands(let on):
            settings.showHandsLive = on ?? !settings.showHandsLive
        case .surfaces(let on):
            settings.surfaces = on ?? !settings.surfaces
        case .openSite(let site):
            openSite(site)
        case .startAssistant(let assistant):
            return startAssistant(assistant)
        case .screen(let choice):
            // The window in front when its screen can be shaped, else the browser's or the media
            // viewer's, whichever is open.
            let target = frontWindow().flatMap { ScreenShape.shapeable($0.kind) ? $0 : nil }
                ?? windows.visible.last { ScreenShape.shapeable($0.kind) }
            guard let target else { return false }
            target.setShape(choice)
        case .fullscreen(let on):
            // The video of the page looked at (a page window's, else the browser's).
            let looked = frontWindow()?.kind
            let page = looked.flatMap { WindowKind.pageWindows.contains($0) ? $0 : nil }
            guard let browser, windows.window(.browser) != nil || page != nil else { return false }
            return browser.setFullscreen(on, window: page)
        case .time, .date, .weather:
            return false   // Raya answers these herself
        }
        return true
    }

    /// Two hands pinching and moving apart or together resize the window looked at (or, looking at
    /// a browser page, the page's text); one hand pinching a window's lower right corner drags it;
    /// the phone view's two-finger pinch does what two hands do (this fork, owner 2026-11-30).
    private func resizeWithHands(windows: WindowManager, tracked: [TrackedHandState], origin: SIMD3<Float>, direction: SIMD3<Float>,
                                 select: inout Bool, pinchHeld: Bool) {
        let pinches = tracked.filter(\.pinched).map(\.pinchPoint)
        var distance: Float?
        var ended = false
        if pinches.count >= 2 {
            distance = simd_distance(pinches[0], pinches[1])
        } else if let p = phonePinch {
            // Kept between the recogniser's updates; gone once the fingers lift.
            distance = p.scale
            ended = p.ended
            if p.ended { phonePinch = nil }
        }
        if let d = distance {
            if zoom == nil, d > (pinches.count >= 2 ? ZoomGesture.minStartDistance : 0) {
                let looked = windows.visible.first { $0.pane.hit(origin: origin, direction: direction) != nil || $0.titleBar.pane.hit(origin: origin, direction: direction) != nil }
                let mid = pinches.count >= 2 ? (pinches[0] + pinches[1]) / 2 : origin + direction
                let target = looked ?? windows.visible.min { simd_distance($0.pane.centre, mid) < simd_distance($1.pane.centre, mid) }
                if let target {
                    let onPage = target.kind == .browser && target.pane.hit(origin: origin, direction: direction) != nil
                    zoom = ZoomGesture(kind: target.kind, startWidth: target.pane.widthMeters, startDistance: d, content: onPage, startText: settings.textScaleLive)
                    windows.cancelDrag()
                    cornerDrag = nil
                    log("[Hands] Resize \(target.kind.rawValue)\(onPage ? " page text" : "") with \(pinches.count >= 2 ? "two hands" : "two fingers")")
                }
            }
            if let z = zoom, let w = windows.window(z.kind) {
                let ratio = d / z.startDistance
                if z.content {
                    let text = ZoomGesture.textScale(start: z.startText, ratio: ratio)
                    if text != settings.textScaleLive { settings.textScaleLive = text }
                } else {
                    w.pane.widthMeters = ZoomGesture.width(start: z.startWidth, ratio: ratio)
                    w.placeBar()
                }
            }
            select = false
            if ended { zoom = nil }
            return
        }
        if zoom != nil { zoom = nil; log("[Hands] Resize ended") }
        // One hand on a corner, or on the handle drawn just outside it (this fork, owner
        // 2026-12-15): the window grows or shrinks round its centre and keeps its distance.
        if cornerDrag == nil, select, pinches.count == 1,
           let w = windows.visible.first(where: { onCorner($0, origin: origin, direction: direction) }) {
            cornerDrag = w.kind
            windows.cancelDrag()
            select = false
            log("[Hands] Corner resize of \(w.kind.rawValue)")
        }
        if let kind = cornerDrag {
            guard pinchHeld, let w = windows.window(kind) else { cornerDrag = nil; return }
            let shown = shownPane(w)
            if let wanted = shown.widthReaching(origin: origin, direction: direction), shown.widthMeters > 0.01 {
                // The window's width for the shown pane (a picture inside it) to reach the pointer.
                w.pane.widthMeters = min(max(w.pane.widthMeters * wanted / shown.widthMeters, ZoomGesture.minWidth), ZoomGesture.maxWidth)
                w.placeBar()
            }
            select = false
        }
    }

    /// What a window shows: its pane, or the media viewer's picture in it.
    private func shownPane(_ w: AppWindow) -> BrowserWindow {
        if w.kind == .media || w.kind == .files, let media, media.screen == .viewing, !media.isProjected { return media.flatPane() }
        return w.pane
    }

    /// Whether the pointer is on a window's lower right corner or its handle.
    private func onCorner(_ w: AppWindow, origin: SIMD3<Float>, direction: SIMD3<Float>) -> Bool {
        let shown = shownPane(w)
        if let hit = shown.hit(origin: origin, direction: direction), ZoomGesture.isCorner(hit.uv) { return true }
        let handle = shown.cornerHandle()
        return Self.aimed(at: handle[handle.count / 2], from: origin, along: direction, within: 3)
    }

    /// The resize handle (this fork): a light arc round the lower right corner of the window the
    /// pointer is on, brighter on the corner and while it is dragged.
    private func addCornerHandles(windows: WindowManager, origin: SIMD3<Float>, direction: SIMD3<Float>) {
        for w in windows.visible where w.kind != .gameControls {
            let shown = shownPane(w)
            let dragging = cornerDrag == w.kind
            let hot = dragging || onCorner(w, origin: origin, direction: direction)
            guard hot || shown.hit(origin: origin, direction: direction) != nil || w.titleBar.pane.hit(origin: origin, direction: direction) != nil else { continue }
            let points = shown.cornerHandle()
            let width: Float = (hot ? 0.014 : 0.009) * max(simd_distance(shown.centre, origin) / 2, 0.6)
            let color = SIMD4<Float>(1, 1, 1, hot ? 0.95 : 0.6)
            for i in 0..<(points.count - 1) {
                let a = points[i], b = points[i + 1]
                let lift = simd_normalize(origin - a) * 0.004
                overlay.addBone(a + lift, b + lift, width: width, eye: origin, color: color)
            }
        }
    }

    /// The window the pointer is on, else the one nearest where it points.
    private func windowAtPointer(_ windows: WindowManager, origin: SIMD3<Float>, direction: SIMD3<Float>) -> AppWindow? {
        if let looked = windows.visible.first(where: { $0.pane.hit(origin: origin, direction: direction) != nil || $0.titleBar.pane.hit(origin: origin, direction: direction) != nil }) { return looked }
        let ahead = origin + direction * AppWindow.openDistance
        return windows.visible.min { simd_distance($0.pane.centre, ahead) < simd_distance($1.pane.centre, ahead) }
    }

    /// Moving a window: a pinch kept still on it for 0.7 s grabs it (a glass rim lights up) and it follows
    /// the hand, turning round the user, until the pinch is let go; in the phone view two fingers
    /// dragging on the screen move the window at its centre (this fork, owner 2026-11-30).
    private func moveWithHands(windows: WindowManager, tracked: [TrackedHandState], origin: SIMD3<Float>, direction: SIMD3<Float>,
                               time: Double, select: inout Bool) {
        if settings.phoneView, phonePan != .zero {
            let pan = phonePan
            phonePan = .zero
            if let w = windowAtPointer(windows, origin: origin, direction: direction) {
                let to = w.pane.centre - origin
                var flat = to
                flat.y = 0
                let distance = max(simd_length(flat), 0.5)
                let yaw = atan2(to.x, -to.z) + pan.x * 2 * atan(phoneFov.x)
                let height = to.y - pan.y * 2 * phoneFov.y * distance
                let forward = SIMD3<Float>(sin(yaw), 0, -cos(yaw))
                w.pane.centre = origin + forward * distance + SIMD3(0, height, 0)
                let f = GrabGesture.facing(centre: w.pane.centre, head: origin)
                w.pane.right = f.right
                w.pane.up = f.up
                w.minimized = false
                w.placeBar()
            }
        }
        // One hand's pinch, on a window, not already a resize or a title-bar drag.
        let pinches = tracked.filter(\.pinched).map(\.pinchPoint)
        var pinch: SIMD3<Float>?
        if pinches.count == 1, zoom == nil, cornerDrag == nil, !windows.isDragging { pinch = pinches[0] }
        // A pinch scrolling the page is not a hold to move the window.
        if pageTouch?.scrolling == true { pinch = nil }
        var under: (kind: WindowKind, centre: SIMD3<Float>)?
        if pinch != nil {
            for w in windows.visible where w.kind != .gameControls {
                var hit = w.pane.hit(origin: origin, direction: direction) != nil
                if !hit, w.kind == .media || w.kind == .files, let media, media.screen == .viewing, !media.isProjected {
                    hit = media.flatPane().hit(origin: origin, direction: direction) != nil
                }
                if hit { under = (w.kind, w.pane.centre); break }
            }
        }
        let before = grab.phase
        let result = grab.update(time: time, pinch: pinch, under: under, head: origin, centreOf: { windows.window($0)?.pane.centre })
        for w in windows.windows {
            w.grabbed = result.phase == .grabbed && result.kind == w.kind
            // The distance pushed or pulled to is the window's from now on (this fork, owner 2026-12-15).
            if !w.grabbed {
                w.depthNote = nil
            } else if result.distance > 0 {
                w.grabDistance = result.distance
                w.depthNote = String(format: "%.1f م", result.distance)
            }
        }
        if result.phase != before { log("[Hands] Window \(result.kind?.rawValue ?? "-"): \(before) -> \(result.phase)") }
        guard let kind = result.kind, let w = windows.window(kind), result.phase != .idle else { return }
        if result.phase == .grabbed && before != .grabbed { grabSmoother.reset() }
        if let raw = result.centre {
            let centre = grabSmoother.filter(raw, time: time)
            w.pane.centre = centre
            let f = GrabGesture.facing(centre: centre, head: origin)
            w.pane.right = f.right
            w.pane.up = f.up
            w.placeBar()
        }
        if result.swallowSelect { select = false }
        // The glass rim round the window (or the picture), brightening while the pinch is held.
        var width = w.pane.widthMeters, height = w.pane.heightMeters
        if w.kind == .media || w.kind == .files, let media, media.screen == .viewing, !media.isProjected {
            let size = media.flatSize()
            width = size.width
            height = size.height
        }
        // The rim goes round the whole window: the picture and the bar with its buttons above it.
        var top = w.pane.heightMeters / 2
        if !w.barHidden { top += w.barGap + w.titleBar.pane.heightMeters }
        let bottom = -height / 2
        width = max(width, w.pane.widthMeters)
        let rimCentre = w.pane.centre + w.pane.up * ((top + bottom) / 2)
        addGlassRim(centre: rimCentre, right: w.pane.right, up: w.pane.up, width: width, height: top - bottom,
                    strength: Float(0.35 + 0.65 * result.holdProgress), time: time, eye: origin)
    }

    /// A pinch begun on the page, followed until it ends: past `scrollStart` up or down it
    /// scrolls the page, a screen per `metresPerScreen` (the page goes with the hand, as under a
    /// finger); ended where it began it taps; held still into a window grab it does neither.
    private func followPageTouch(browser: Browser, tracked: [TrackedHandState], time: Double) {
        guard var touch = pageTouch else { return }
        // A touch the browser stopped seeing (closed, hidden) is dropped, not tapped.
        guard time - touch.seen < 0.3, !browser.isImmersive else { pageTouch = nil; return }
        touch.seen = time
        if grab.phase == .grabbed { touch.grabbed = true }
        guard let hand = tracked.first(where: \.pinched) else {
            if !touch.scrolling && !touch.grabbed { browser.click(at: touch.uv, in: touch.target) }
            pageTouch = nil
            return
        }
        let along = simd_dot(hand.pinchPoint - touch.start, touch.up)
        if !touch.scrolling, !touch.grabbed, abs(along) > Self.scrollStart {
            touch.scrolling = true
            touch.lastAlong = along
            log("[WebXR] Pinch dragged on the page: scrolling")
        }
        if touch.scrolling {
            let step = along - touch.lastAlong
            if abs(step) > 0.0005 {
                touch.lastAlong = along
                browser.scroll(at: touch.uv, dy: step / Self.metresPerScreen * browser.viewportHeight(in: touch.target), in: touch.target)
            }
        }
        pageTouch = touch
    }

    /// The gaze pointer: a light dot inside a dark ring, which shows on any background, magenta
    /// on something that can be pressed (phone round 12: a small flat square, lost on bright scenes).
    private func addReticle(_ p: SIMD3<Float>, hot: Bool, eye: SIMD3<Float>) {
        reticleThisFrame = true
        let size: Float = hot ? 0.022 : 0.018
        let pinching = pinchedHandsWas > 0
        if fingerNow {
            // The finger's dot: light grey and see-through, so what is behind it still shows.
            if fingerDotAt == nil { fingerDotAt = p }
            if pinching {
                overlay.addDot(p, size: size * 2.6, eye: eye, color: SIMD4(1, 0.25, 0.85, 0.3))
                overlay.addDot(p, size: size * 1.3, eye: eye, color: SIMD4(1, 0.25, 0.85, 0.85))
                return
            }
            // The dot swells as the half second passes.
            let grown = size * (1 + 0.7 * fingerDwellProgress)
            overlay.addDot(p, size: grown * 2.1, eye: eye, color: SIMD4(0.03, 0.03, 0.06, 0.22))
            overlay.addDot(p, size: grown, eye: eye, color: SIMD4(0.82, 0.84, 0.88, 0.55))
            return
        }
        overlay.addDot(p, size: size * 2.1, eye: eye, color: SIMD4(0.03, 0.02, 0.08, 0.55))
        overlay.addDot(p, size: size, eye: eye, color: (hot || pinching) ? HandOverlay.pinchColor : SIMD4(1, 1, 1, 0.95))
    }

    /// Whether a ray from `origin` along `direction` passes within `degrees` of `target`.
    private static func aimed(at target: SIMD3<Float>, from origin: SIMD3<Float>, along direction: SIMD3<Float>, within degrees: Float) -> Bool {
        let to = target - origin
        let length = simd_length(to), d = simd_length(direction)
        guard length > 1e-3, d > 1e-6 else { return false }
        return simd_dot(to / length, direction / d) > cos(degrees * .pi / 180)
    }

    /// The grab's "liquid glass" (the owner's choice, 2026-12-02): a thin bright rim with rounded
    /// corners, a faint halo outside it and a light sweeping round it, instead of a thick blue frame.
    private func addGlassRim(centre c: SIMD3<Float>, right r: SIMD3<Float>, up u: SIMD3<Float>, width: Float, height: Float,
                             strength: Float, time: Double, eye: SIMD3<Float>) {
        let margin: Float = 0.012
        let hw = width / 2 + margin, hh = height / 2 + margin
        let radius = min(0.045, min(hw, hh) * 0.3)
        // The rounded rectangle, corner by corner.
        var corners: [SIMD3<Float>] = []
        let signs: [(Float, Float)] = [(1, 1), (-1, 1), (-1, -1), (1, -1)]
        for (k, s) in signs.enumerated() {
            let cc = c + r * (s.0 * (hw - radius)) + u * (s.1 * (hh - radius))
            for step in 0...4 {
                let angle = Float(k) * .pi / 2 + Float(step) * .pi / 8
                corners.append(cc + r * (radius * cos(angle)) + u * (radius * sin(angle)))
            }
        }
        // One continuous flat band in the window's plane: a crisp line and a glow fading outward.
        // It was ~100 short soft ribbons turned to the eye, whose overlapping ends made bright
        // beads that twinkled as the window moved, read as an electric flicker (phone round 9).
        let n = corners.count
        let paneNormal = simd_normalize(simd_cross(r, u))
        var outward: [SIMD3<Float>] = []
        for i in 0..<n {
            let tangent = corners[(i + 1) % n] - corners[(i + n - 1) % n]
            var o = simd_normalize(simd_cross(tangent, paneNormal))
            if simd_dot(o, corners[i] - c) < 0 { o = -o }
            outward.append(o)
        }
        let line: Float = 0.006, glow: Float = 0.03
        let lineColor = SIMD4<Float>(0.72, 0.98, 1.0, 0.9 * strength)
        let glowColor = SIMD4<Float>(0.45, 0.88, 1.0, 0.3 * strength)
        let clear = SIMD4<Float>(0.45, 0.88, 1.0, 0)
        // A hair in front of the window so the band is not lost in it.
        let lift = paneNormal * (simd_dot(eye - c, paneNormal) >= 0 ? 0.002 : -0.002)
        for i in 0..<n {
            let k = (i + 1) % n
            let a0 = corners[i] + lift, b0 = corners[k] + lift
            let a1 = a0 + outward[i] * line, b1 = b0 + outward[k] * line
            let a2 = a1 + outward[i] * glow, b2 = b1 + outward[k] * glow
            overlay.addTriangle(a0, a1, b1, lineColor, lineColor, lineColor)
            overlay.addTriangle(a0, b1, b0, lineColor, lineColor, lineColor)
            overlay.addTriangle(a1, a2, b2, glowColor, clear, clear)
            overlay.addTriangle(a1, b2, b1, glowColor, clear, glowColor)
        }
    }

    /// ChatGPT's or Gemini's voice conversation through the user's Shortcut: the pass lets the
    /// user's "When ChatGPT is opened" automation bring Raya back (Voice/RayaAssistant.swift).
    @discardableResult
    func startAssistant(_ assistant: RayaAssistant) -> Bool {
        guard let url = assistant.runURL else { return false }
        RayaAssistantPass.arm()
        log("[Assistant] Starting \(assistant.rawValue) through its Shortcut")
        UIApplication.shared.open(url) { opened in
            if !opened { log("[Assistant] Shortcuts did not open") }
        }
        return true
    }

    /// An icon of the hand's ring chosen: the same as its tile in the Home menu.
    private func handRingChose(_ choice: HandRingMenu.Choice) {
        switch choice {
        case .app(let kind): launch(kind)
        case .site(let site): openSite(site)
        case .assistant(let assistant): startAssistant(assistant)
        case .lock: lock?.lock(reason: "the hand menu")
        }
    }

    /// A site tile or Raya: the browser opens (or comes back) on the site's own tab.
    func openSite(_ site: RayaSite) {
        windows?.close(.home)
        launch(WindowKind.browser)
        if let browser, browser.current != nil {
            let kind = browser.openSiteInWindow(site.url, desktop: site.wantsDesktop)
            if kind != .browser { launch(kind) }
            return
        }
        Task { @MainActor [weak self] in
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(300))
                if let browser = self?.browser, browser.current != nil { browser.openSite(site.url, desktop: site.wantsDesktop); return }
            }
            log("[Home] The browser had no tab for \(site.rawValue)")
        }
    }

    /// The next size in the window's steps, or the size that fits the step's width.
    private func resizeByStep(_ w: AppWindow, larger: Bool) -> Bool {
        if w.shape.cinema > 0 { w.stepCinema(larger: larger); return true }
        let steps = AppWindow.widths
        // From the window's real width (it may be anything after a resize by hand) to the next step.
        let width = w.pane.widthMeters
        let target = larger ? steps.first(where: { $0 > width + 0.05 }) : steps.last(where: { $0 < width - 0.05 })
        guard let new = target else { return false }
        w.sizeIndex = steps.firstIndex(of: new) ?? w.sizeIndex
        w.pane.widthMeters = new
        w.layoutBar()
        w.placeBar()
        return true
    }

    /// Turns a window round the user by 40 degrees, at the same distance and height.
    private func turn(_ w: AppWindow, left: Bool) {
        w.minimized = false
        let head = lastHead.columns.3.xyz
        var to = w.pane.centre - head
        let height = to.y
        to.y = 0
        let distance = max(simd_length(to), 0.8)
        let yaw = atan2(to.x, -to.z) + (left ? -0.7 : 0.7)
        let forward = SIMD3<Float>(sin(yaw), 0, -cos(yaw))
        w.pane.centre = head + forward * distance + SIMD3(0, height, 0)
        w.pane.right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
        w.pane.up = SIMD3(0, 1, 0)
        w.placeBar()
    }

    /// The window the user is looking at, else the last one opened.
    private func frontWindow() -> AppWindow? {
        guard let windows else { return nil }
        let head = lastHead.columns.3.xyz
        let forward = -lastHead.columns.2.xyz
        let candidates = windows.visible.filter { $0.kind != .home && $0.kind != .gameControls }
        if let looked = candidates.first(where: { $0.pane.hit(origin: head, direction: forward) != nil || $0.titleBar.pane.hit(origin: head, direction: forward) != nil }) { return looked }
        return candidates.last
    }

    /// The browser opens (or comes back) and loads the address; a moment later when it was just
    /// made and has no tab yet.
    private func openInBrowser(_ url: URL) {
        windows?.close(.home)
        launch(WindowKind.browser)
        let address = url.absoluteString
        if let browser, browser.current != nil { browser.go(address); return }
        Task { @MainActor [weak self] in
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(300))
                if let browser = self?.browser, browser.current != nil { browser.go(address); return }
            }
            log("[Raya] The browser had no tab to load the page in")
        }
    }

    func closeApp() {
        if let last = windows?.visible.last { windows?.close(last.kind) }
    }

    /// Re-hangs the window and the toolbar where the head looks now.
    func recentre() {
        browser?.window.place(ahead: lastHead)
        placeDock(lastHead)
        layoutPanels()
        log("[Home] Recentred")
    }

    /// Starts or stops recording one eye to a movie in Documents/Recordings.
    func toggleRecording(eye: Int) {
        if let recorder, recorder.isRecording {
            recorder.stop(saveToPhotos: true)
            return
        }
        guard let eyeTexture else { return }
        let recorder = EyeRecorder(device: device)
        recorder.start(eye: eye, width: eyeTexture.width, height: eyeTexture.height, frameRate: settings.targetFrameRate)
        self.recorder = recorder
    }

    var isRecording: Bool { recorder?.isRecording ?? false }

    /// A tap on the screen (desk mode, or the viewer's button): a select.
    func screenTapped() { tapRequests.value = 2 }
    /// A tap at a point on the screen (0-1 across and down): the phone view's select.
    func screenTapped(at point: SIMD2<Float>) { pendingTapPoint = point; tapRequests.value = 2 }
    /// Text from the system keyboard (the phone view's double tap) goes where dictation does.
    func typed(_ text: String) {
        if places != nil, promptingForPlace { placeEdit.insert(text); return }
        if let media, media.isFiles { media.type(text) } else { browser?.type(text) }
    }
    func typedKey(_ key: String) {
        if places != nil, promptingForPlace {
            placeEdit.key(key)
            if key == "Enter" { promptingForPlace = false; places?.generate(prompt: placePrompt) }
            return
        }
        if let media, media.isFiles { media.key(key) } else { browser?.key(key) }
    }
    /// A drag on the screen: the desk look without tracking; with it, a scroll of the page or a
    /// swipe between the media viewer's items.
    func panned(dx: Float, dy: Float, ended: Bool, totalDx: Float) {
        if !hasTracking { deskLook(yawDelta: -dx * 0.004, pitchDelta: -dy * 0.004); return }
        if let media, media.screen == .viewing {
            if ended, abs(totalDx) > 80 { media.press(totalDx < 0 ? "nextItem" : "prevItem") }
        } else if let media, windows?.window(.media)?.minimized == false || windows?.window(.files)?.minimized == false {
            media.scrollBy(pixels: dy)
        } else {
            browser?.scroll(dy: -dy * 2)
        }
    }
    /// The watch's Digital Crown: scrolls the media grid while one is open, otherwise the page.
    /// `dy` is in CSS pixels, down the page when positive. A photo being viewed has nothing to scroll.
    private func crownTurned(dy: Float) {
        if let media, windows?.window(.media)?.minimized == false || windows?.window(.files)?.minimized == false {
            if media.screen != .viewing { media.scrollBy(pixels: -dy) }
        } else if let browser, !browser.isImmersive {
            browser.scroll(dy: dy)
        }
    }
    /// A long press on the screen ends an immersive session.
    /// The phone view's two-finger pinch on the screen (MetalLayerView).
    func screenPinched(scale: Float, ended: Bool) { phonePinch = (scale, ended) }

    /// The phone view's two-finger drag: it moves the window at the centre of the screen.
    func screenTwoFingerPanned(dx: Float, dy: Float) { phonePan += SIMD2(dx, dy) }

    func screenHeld() { browser?.endSession() }
    func deskLook(yawDelta: Float, pitchDelta: Float) {
        deskYaw += yawDelta
        deskPitch = min(max(deskPitch + pitchDelta, -1.4), 1.4)
    }

    private var lastHead = matrix_identity_float4x4
    private var actionIndex = 0
    private var actionWaitUntil: Double = 0

    /// Runs the next step of the `actions` script when its time has come (the Simulator harness).
    private func runActions(now: Double) {
        guard actionIndex < settings.actions.count, now >= actionWaitUntil else { return }
        let step = settings.actions[actionIndex]
        actionIndex += 1
        let parts = step.split(separator: " ", maxSplits: 1).map(String.init)
        let verb = parts.first ?? ""
        let argument = parts.count > 1 ? parts[1] : ""
        log("[Actions] \(step)")
        switch verb {
        case "wait": actionWaitUntil = now + (Double(argument) ?? 1)
        case "press":
            if let keyboard, keyboard.panel.buttons.contains(where: { $0.id == argument }) {
                if let media, media.isFiles {
                    switch keyboard.press(argument) {
                    case .text(let t): media.type(t)
                    case .key(let k): media.key(k)
                    default: break
                    }
                } else {
                    pressPanel(keyboard.panel, id: argument)
                }
            }
            else if let chrome, chrome.panel.buttons.contains(where: { $0.id == argument }) { pressPanel(chrome.panel, id: argument) }
            else if let media, (media.screen == .viewing ? media.controls : media.grid).buttons.contains(where: { $0.id == argument }) { media.press(argument) }
            else if let places, places.panel.buttons.contains(where: { $0.id == argument }) { if places.press(argument) { settings.surfaces.toggle() } }
            else if let games, games.panel.buttons.contains(where: { $0.id == argument }) || games.controlsPanel.buttons.contains(where: { $0.id == argument })
                        || games.summaryPanel.buttons.contains(where: { $0.id == argument }) { games.press(argument) }
            else if let home, windows?.window(.home)?.minimized == false, home.panel.buttons.contains(where: { $0.id == argument }) { if home.press(argument) { windows?.close(.home) } }
            else if let settingsWindow, windows?.window(.settings)?.minimized == false, settingsWindow.panel.buttons.contains(where: { $0.id == argument }) { settingsWindow.press(argument) }
            else if let music, music.panel.buttons.contains(where: { $0.id == argument }) { music.press(argument) }
            else if let lock, lock.locked, lock.panel.buttons.contains(where: { $0.id == argument }) { lock.press(argument) }
            else if argument.hasPrefix("win:"), let windows {
                // win:<kind>:<button>
                let parts = argument.split(separator: ":").map(String.init)
                if parts.count == 3, let kind = WindowKind(rawValue: parts[1]), let w = windows.window(kind) { windows.press(w, id: parts[2]) }
                else { toolbar?.press(argument) }   // win:<kind> is a dock tray chip
            }
            else if let toolbar { log("[Actions] press \(argument): no panel has it; the dock (summary has \(games?.summaryPanel.buttons.map(\.id) ?? []))"); toolbar.press(argument) }
        case "type": if let media, media.isFiles { media.type(argument) } else { browser?.type(argument) }
        case "key": if let media, media.isFiles { media.key(argument) } else { browser?.key(argument) }
        case "look":
            let numbers = argument.split(separator: " ").compactMap { Float($0) }
            if numbers.count == 2 { deskYaw = numbers[0] * .pi / 180; deskPitch = numbers[1] * .pi / 180 }
        case "tap": tapRequests.value = 2
        case "dump": dumped = false; actionWaitUntil = now + 0.5; dumpNext = true
        case "screenshot": log("[Actions] screenshot")
        case "immersive":
            // The page's Enter VR control: a button or link whose text mentions VR or XR.
            let script = "(function(){var els=Array.from(document.querySelectorAll('button,a,[role=button]'));"
                + "var b=els.find(function(e){return /\\b(vr|xr)\\b/i.test(e.textContent||'');})||els.find(function(e){return e.tagName==='BUTTON';});"
                + "if(b){b.click();return 'clicked '+(b.textContent||'').trim().slice(0,40);}return 'no button';})()"
            browser?.current?.webView.evaluateJavaScript(script) { result, _ in log("[Actions] immersive: \(result ?? "?")") }
        case "end": browser?.endSession()
        case "record": toggleRecording(eye: Int(argument) ?? 0)
        case "fakehand":
            if argument == "off" { fakeHand = nil }
            else if argument == "punch" { fakeHand = (fakeHand?.pinched ?? false, now + 0.2) }
            else { fakeHand = (argument == "1", 0) }
        case "open": if let kind = WindowKind(rawValue: argument) { launch(kind) }
        case "dock": placeDock(lastHead); toolbar?.showDock(time: CACurrentMediaTime())
        case "lock": lock?.lock(reason: "the script")
        case "voice": lock?.press("voice")
        case "shot":
            // A named picture of the left eye for the gallery (Tools/capture_gallery.sh).
            shotName = argument
            actionWaitUntil = now + 0.5
        case "world": if let places, let n = Int(argument) { places.showWorld(n) }
        case "tempo":
            // tempo <title>|<artist>: the catalogue lookup itself, for checking it from the Mac.
            let parts = argument.split(separator: "|", maxSplits: 1).map(String.init)
            Task { let bpm = await TempoAnalyzer.lookup(title: parts.first ?? "", artist: parts.count > 1 ? parts[1] : ""); log("[Actions] tempo \(argument): \(bpm.map { String($0) } ?? "none")") }
        case "tower": if let n = Int(argument) { (games?.current as? TowerGame)?.stackUp(n) }
        case "place": places?.choose(named: argument)
        case "fakeplanes": (source as? ARController)?.room.addFake(floorY: floorHeight); settings.surfaces = true
        case "js":
            browser?.current?.webView.evaluateJavaScript(argument) { result, error in
                log("[Actions] js: \(result.map { "\($0)" } ?? error?.localizedDescription ?? "nil")")
            }
        default: break
        }
    }
    private var dumpNext = false
    private var shotName: String?

    private func layoutPanels() {
        guard let browser, let chrome, let keyboard else { return }
        let w = browser.window
        chrome.panel.pane.widthMeters = w.widthMeters
        chrome.panel.pane.right = w.right
        chrome.panel.pane.up = w.up
        chrome.panel.pane.centre = w.centre + w.up * (w.heightMeters / 2 + chrome.panel.pane.heightMeters / 2 + 0.02)
        keyboard.panel.pane.widthMeters = w.widthMeters
        keyboard.panel.pane.right = w.right
        let hung = w.hanging(height: keyboard.panel.pane.heightMeters)
        keyboard.panel.pane.up = hung.up
        keyboard.panel.pane.centre = hung.centre
    }

    /// The predictor's callbacks (the lock's motion, the viewer's taps): set on whichever source
    /// is current, since a 6DoF/3DoF switch makes a new predictor (taps were lost in 3DoF, so a
    /// WebXR session could not be ended, 2026-11-07).
    private func wireSource() {
        source.predictor.onMotion = { [weak self] gravity, rate, time in
            Task { @MainActor in self?.lock?.motion(gravity: gravity, rotationRate: rate, time: time) }
        }
    }

    /// Starts the source; also swaps it when the setting changed (the strip's switch).
    func startSource() {
        if sourceDof != settings.degreesOfFreedom {
            source.stop()
            let hands = source.hands
            source = Self.makeSource(dof: settings.degreesOfFreedom, device: device, hands: hands, settings: settings)
            sourceDof = settings.degreesOfFreedom
            log("[Pose] Switched to \(sourceDof)DoF (\(source.cameraName) camera)")
            wireSource()
            // The new tracker has its own frame: once its first poses are in, the windows and
            // any WebXR session are hung again round the way the head faces.
            recentreAfterSwitch = CACurrentMediaTime() + 0.6
        }
        source.start()
    }

    private func logSetup() {
        let fov = lens.fieldOfView(.left)
        let degrees = 180 / Float.pi
        log(String(format: "[Stereo] %@: screen %.4f x %.4f m (iOS %@ %dx%d px at %.0f dpi (%@ screen)), left eye fov L%.1f R%.1f B%.1f T%.1f",
                   lens.viewer.model, screen.widthMeters, screen.heightMeters, screen.modelIdentifier,
                   screen.pixelWidth, screen.pixelHeight, screen.pixelsPerInch, screen.known ? "known" : "assumed",
                   fov.x * degrees, fov.y * degrees, fov.z * degrees, fov.w * degrees))
        let v = lens.viewer
        log(String(format: "[Stereo] Viewer lens: screenToLens %.4f interLens %.4f trayToLens %.4f alignment %d fov %.2f,%.2f,%.2f,%.2f k %@",
                   v.screenToLensDistance, v.interLensDistance, v.trayToLensDistance, v.verticalAlignment.rawValue,
                   v.leftEyeFieldOfViewAngles[0], v.leftEyeFieldOfViewAngles[1], v.leftEyeFieldOfViewAngles[2], v.leftEyeFieldOfViewAngles[3],
                   v.distortionCoefficients.map { String(format: "%.5f", $0) }.joined(separator: ",")))
        log(String(format: "[Stereo] Camera to eyes (%.3f, %.3f, %.3f) m in camera axes; rendering both eyes in one pass with vertex amplification, lens warp mesh %dx%d per eye",
                   cameraToEyes.x, cameraToEyes.y, cameraToEyes.z, LensDistortion.meshResolution, LensDistortion.meshResolution))
        if !amplifies {
            log("[Stereo] No vertex amplification on this GPU (the simulator): one pass per eye instead")
        }
    }

    private func buildPipelines() throws {
        func scene(_ vertex: String, _ fragment: String, blend: Bool = false, depthOnly: Bool = false, additive: Bool = false) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            d.depthAttachmentPixelFormat = .depth32Float
            if depthOnly { d.colorAttachments[0].writeMask = [] }
            if blend {
                d.colorAttachments[0].isBlendingEnabled = true
                d.colorAttachments[0].sourceRGBBlendFactor = .one
                d.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                d.colorAttachments[0].sourceAlphaBlendFactor = .one
                d.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            if additive {
                d.colorAttachments[0].isBlendingEnabled = true
                d.colorAttachments[0].sourceRGBBlendFactor = .one
                d.colorAttachments[0].destinationRGBBlendFactor = .one
                d.colorAttachments[0].sourceAlphaBlendFactor = .zero
                d.colorAttachments[0].destinationAlphaBlendFactor = .one
            }
            if amplifies { d.maxVertexAmplificationCount = 2 }
            // Writing render_target_array_index needs the topology stated up front.
            d.inputPrimitiveTopology = .triangle
            d.label = fragment
            return try device.makeRenderPipelineState(descriptor: d)
        }
        skyPipeline = try scene("fullscreenVertex", "skyFragment")
        floorPipeline = try scene("floorVertex", "floorFragment")
        passthroughPipeline = try scene("fullscreenVertex", "passthroughFragment")
        depthPassthroughPipeline = try scene("depthPassthroughVertex", "depthPassthroughFragment")
        overlayPipeline = try scene("overlayVertex", "overlayFragment", blend: true)
        quadPipeline = try scene("quadVertex", "quadFragment", blend: true)
        mediaPipeline = try scene("fullscreenVertex", "mediaFragment")
        mediaQuadPipeline = try scene("quadVertex", "mediaQuadFragment", blend: true)   // rounded corners (this fork)
        surfacePipeline = try scene("surfaceVertex", "surfaceFragment", blend: true)
        occlusionPipeline = try scene("fullscreenVertex", "occlusionFragment", depthOnly: true)
        overlayDepthPipeline = try scene("overlayVertex", "overlayFragment", blend: true)
        handMaskPipeline = try scene("overlayMaskVertex", "overlayFragment", blend: true)
        meshPipeline = try scene("meshVertex", "meshFragment")
        meshBlendPipeline = try scene("meshVertex", "meshFragment", blend: true)
        glowPipeline = try scene("overlayVertex", "glowFragment", additive: true)
        let b = MTLRenderPipelineDescriptor()
        b.vertexFunction = library.makeFunction(name: "blitVertex")
        b.fragmentFunction = library.makeFunction(name: "blitFragment")
        b.colorAttachments[0].pixelFormat = .bgra8Unorm
        b.label = "blit"
        blitPipeline = try device.makeRenderPipelineState(descriptor: b)
        let test = MTLDepthStencilDescriptor()
        test.depthCompareFunction = .lessEqual
        test.isDepthWriteEnabled = true
        depthTestState = device.makeDepthStencilState(descriptor: test)
        let write = MTLDepthStencilDescriptor()
        write.depthCompareFunction = .always
        write.isDepthWriteEnabled = true
        depthWriteState = device.makeDepthStencilState(descriptor: write)
        let none = MTLDepthStencilDescriptor()
        none.depthCompareFunction = .always
        none.isDepthWriteEnabled = false
        depthNoneState = device.makeDepthStencilState(descriptor: none)
        let mask = MTLDepthStencilDescriptor()
        mask.depthCompareFunction = .notEqual
        mask.isDepthWriteEnabled = true
        handMaskState = device.makeDepthStencilState(descriptor: mask)
        let testOnly = MTLDepthStencilDescriptor()
        testOnly.depthCompareFunction = .lessEqual
        testOnly.isDepthWriteEnabled = false
        depthTestNoWriteState = device.makeDepthStencilState(descriptor: testOnly)

        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "distortionVertex")
        d.fragmentFunction = library.makeFunction(name: "distortionFragment")
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        d.label = "distortion"
        distortionPipeline = try device.makeRenderPipelineState(descriptor: d)
    }

    // Both eyes' meshes in one buffer, drawn in one call; each vertex carries its eye.
    private func buildDistortionMesh() {
        var vertices: [DistortionVertex] = []
        var indices: [UInt32] = []
        for eye in Eye.allCases {
            let mesh = lens.distortionMesh(eye)
            let base = UInt32(vertices.count)
            vertices += mesh.vertices.map { DistortionVertex(position: $0.position, uv: $0.uv, eye: $0.eye) }
            indices += mesh.indices.map { $0 + base }
        }
        meshBuffer = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<DistortionVertex>.stride, options: .storageModeShared)
        indexBuffer = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt32>.stride, options: .storageModeShared)
        indexCount = indices.count
    }

    /// The render scale in use after the thermal cap, and the frame rate to ask for.
    func applySettings() -> Int {
        var scale = Float(settings.renderScalePercent) / 100
        var fps = settings.targetFrameRate
        if settings.thermalCap {
            switch thermal.currentState {
            case "serious": scale = min(scale, 0.8)
            case "critical": scale = min(scale, 0.6); fps = min(fps, 30)
            default: break
            }
        }
        cappedScale = scale
        let text = String(format: "target %d fps, render scale %.2f, passthrough %@, thermal %@", fps, scale,
                          settings.passthrough ? "on" : "off", thermal.currentState)
        if text != lastSettingsText {
            lastSettingsText = text
            log("[Stereo] Settings applied: \(text)")
        }
        frames.targetFrameRate = fps
        return fps
    }

    private func ensureEyeTexture() {
        let scale = cappedScale
        let phone = settings.phoneView
        if eyeTexture != nil && eyeTextureScale == scale && eyeTexturePhone == phone { return }
        eyeTexturePhone = phone
        // The phone view draws the whole screen from one eye; the viewer half of it per eye.
        let width = max(16, Int((Float(screen.pixelWidth) * (phone ? 1 : 0.5) * scale).rounded()))
        let height = max(16, Int((Float(screen.pixelHeight) * scale).rounded()))
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.arrayLength = 2
        d.pixelFormat = .bgra8Unorm
        d.width = width
        d.height = height
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        eyeTexture = device.makeTexture(descriptor: d)
        eyeTexture?.label = "eyes"
        let dd = MTLTextureDescriptor()
        dd.textureType = .type2DArray
        dd.arrayLength = 2
        dd.pixelFormat = .depth32Float
        dd.width = width
        dd.height = height
        dd.usage = .renderTarget
        dd.storageMode = amplifies ? .memoryless : .private
        depthTexture = device.makeTexture(descriptor: dd)
        depthTexture?.label = "eye depth"
        eyeTextureScale = scale
        log(String(format: "[Stereo] Eye textures %dx%d each (render scale %.2f), two slices of one array", width, height, scale))
    }

    /// One frame. `timestamp` is the display link's time for this callback and `targetTimestamp`
    /// when the frame is due on the screen, which is what the head pose is predicted to.
    func draw(to layer: CAMetalLayer, timestamp: Double, targetTimestamp: Double) {
        let t0 = CACurrentMediaTime()
        inflight.wait()
        guard let drawable = layer.nextDrawable() else {
            inflight.signal()
            return
        }
        let t2 = CACurrentMediaTime()
        ensureEyeTexture()
        guard let eyeTexture, let commandBuffer = commandQueue.makeCommandBuffer() else {
            inflight.signal()
            return
        }

        // The head: the latest pose predicted ahead to the display time.
        if sourceDof != settings.degreesOfFreedom { startSource() }
        let frame = source.latestFrame
        let measuredLag = presentLagMs.value
        let predictTo = targetTimestamp + (measuredLag + Double(settings.extraPredictionMs)) / 1000 + HeadSmoother.lead(percent: settings.headSmoothing)
        var cameraInWorld = matrix_identity_float4x4
        var horizonMs = 0.0
        if let predicted = source.predictedCameraTransform(at: predictTo) {
            // The rotation smoothed, the position as it is.
            let smoothed = headSmoother.filter(simd_quatf(predicted.rotationOnly), time: targetTimestamp, percent: settings.headSmoothing)
            cameraInWorld = simd_float4x4(smoothed)
            cameraInWorld.columns.3 = predicted.columns.3
            if let frame { horizonMs = (predictTo - frame.pose.timestamp) * 1000 }
        } else {
            // No tracking (the Simulator): the desk look.
            let yaw = simd_quatf(angle: deskYaw, axis: SIMD3(0, 1, 0))
            let pitch = simd_quatf(angle: deskPitch, axis: SIMD3(1, 0, 0))
            cameraInWorld = simd_float4x4(yaw * pitch)
        }
        // The coaster carries the rider: its car's pose moves the camera through the world.
        cameraInWorld = rideTransform * cameraInWorld
        let frameDt = Float(min(max(t2 - lastDrawTime, 0), 0.1))
        let step = frameDt / 0.5
        lastDrawTime = t2
        // Passthrough for this frame: the setting, except on the coaster, which is a ride through
        // the scene and makes no sense over the room (owner, 2026-11-07).
        // A game that is its own world hides the room; an AR session always shows it.
        let arNow = browser?.isAR ?? false
        let passthroughNow = arNow || (settings.passthrough && !(games?.current?.hidesRoom ?? false))
        let target: Float = passthroughNow ? 1 : 0
        eyesAtCamera += min(max(target - eyesAtCamera, -step), step)
        let headInWorld = cameraInWorld * simd_float4x4.translation(cameraToEyes * (1 - eyesAtCamera))

        var uniforms = FrameUniforms()
        let phone = settings.phoneView
        hasTracking = source.predictedCameraTransform(at: predictTo) != nil
        for eye in Eye.allCases {
            // The phone view: one eye at the camera, a symmetric frustum the screen's shape, 58
            // degrees tall (the wide camera's, so passthrough fills it at its true scale).
            let eyeInWorld = phone ? headInWorld : headInWorld * simd_float4x4.translation(lens.eyeOffset(eye))
            let projection: simd_float4x4
            if phone {
                let tanV = tan(Float(29) * .pi / 180)
                let tanH = tanV * Float(eyeTexture.width) / Float(eyeTexture.height)
                phoneFov = SIMD2(tanH, tanV)
                projection = LensDistortion.frustum(left: -tanH * 0.05, right: tanH * 0.05, bottom: -tanV * 0.05, top: tanV * 0.05, near: 0.05, far: 500)
            } else {
                projection = lens.projectionMatrix(eye, near: 0.05, far: 500)
            }
            let view = eyeInWorld.inverse
            var worldFromView = eyeInWorld
            worldFromView.columns.3 = SIMD4(0, 0, 0, 1)
            let eyeUniforms = EyeUniforms(viewProjection: projection * view, inverseProjection: projection.inverse,
                                          worldFromView: worldFromView, eyePosition: eyeInWorld.columns.3)
            if eye == .left { uniforms.eyes.0 = eyeUniforms } else { uniforms.eyes.1 = eyeUniforms }
        }
        if let frame {
            // Rotation only, inverted: a rotation's inverse is its transpose.
            var captureFromWorld = frame.pose.transform.transpose
            captureFromWorld.columns.0.w = 0
            captureFromWorld.columns.1.w = 0
            captureFromWorld.columns.2.w = 0
            captureFromWorld.columns.3 = SIMD4(0, 0, 0, 1)
            uniforms.captureFromWorld = captureFromWorld
            uniforms.worldFromCapture = frame.pose.transform
            let k = frame.intrinsics
            uniforms.captureIntrinsics = SIMD4(k.columns.0.x / Float(frame.imageWidth), k.columns.1.y / Float(frame.imageHeight),
                                               k.columns.2.x / Float(frame.imageWidth), k.columns.2.y / Float(frame.imageHeight))
            uniforms.captureVideoRange = frame.videoRange ? 1 : 0
        }
        uniforms.time = Float(t2 - launchTime)
        uniforms.floorHeight = (source as? ARController)?.room.floorHeight ?? floorHeight
        uniforms.gridColor = gridColor
        uniforms.floorScroll = floorScroll
        if case .place(let kind) = environment { uniforms.environment = Int32(kind) } else { uniforms.environment = 0 }
        nightAmount += ((places?.night ?? false) ? 1 : -1) * frameDt / 2
        nightAmount = min(max(nightAmount, 0), 1)
        uniforms.night = nightAmount
        uniforms.passthroughBlend = passthroughNow ? 1 : 0

        lastHead = headInWorld
        // A WebXR session runs on the ultra-wide camera in 3DoF (its wider view makes the hands
        // easier to use, owner 2026-11-07); the mode comes back when the session ends.
        let immersiveNow = browser?.isImmersive ?? false
        if immersiveNow != wasImmersive {
            wasImmersive = immersiveNow
            if immersiveNow {
                immersiveSince = t2
                source.hands?.pinchStartResults = 4
                dofBeforeSession = settings.degreesOfFreedom
                // AR is world-locked over the room and hits its planes: that takes 6DoF.
                if arNow, settings.degreesOfFreedom != 6 { settings.degreesOfFreedom = 6; log("[WebXR] 6DoF for the AR session") }
                handHzBeforeSession = settings.handHzLive
                // More hand images a second while a page's pointer rides on them.
                settings.handHzLive = min(settings.handHzLive, 20)
            } else {
                if t2 - immersiveSince < 3 { log(String(format: "[WebXR] The session ended %.1f s after it began: the page's doing; see the Session ended line for its reason", t2 - immersiveSince)) }
                if let before = dofBeforeSession, before != settings.degreesOfFreedom { settings.degreesOfFreedom = before; log("[WebXR] Back to \(before)DoF") }
                if let hz = handHzBeforeSession { settings.handHzLive = hz }
                source.hands?.pinchStartResults = 3
                dofBeforeSession = nil
            }
        }
        // The switch to the ultra-wide 3DoF camera waits two seconds, so a session that is still
        // settling is not disturbed by the camera changing under it.
        if immersiveNow, !arNow, dofBeforeSession != nil, settings.degreesOfFreedom != 3, t2 - immersiveSince > 2 {
            settings.degreesOfFreedom = 3
            log("[WebXR] 3DoF ultra-wide for the session")
        }
        // The pointer: the gaze, or in the phone view the point tapped this frame.
        tapPoint = pendingTapPoint
        pendingTapPoint = nil
        var pointerHead = headInWorld
        // The phone view's cursor sits at the screen's centre and a tap selects what it is on
        // (owner, 2026-11-07: easier to steer than tapping the element); `tapAtPoint` keeps the
        // older behaviour for a script.
        if phone, settings.tapAtPoint, let tap = tapPoint {
            let local = simd_normalize(SIMD3((tap.x * 2 - 1) * phoneFov.x, (1 - tap.y * 2) * phoneFov.y, -1))
            let worldDir = simd_normalize((headInWorld * SIMD4(local, 0)).xyz)
            let up = headInWorld.columns.1.xyz
            let right = simd_normalize(simd_cross(worldDir, up))
            let trueUp = simd_cross(right, worldDir)
            pointerHead.columns.0 = SIMD4(right, 0)
            pointerHead.columns.1 = SIMD4(trueUp, 0)
            pointerHead.columns.2 = SIMD4(-worldDir, 0)
        }
        var pointerOrigin = pointerHead.columns.3.xyz
        var pointerDirection = -pointerHead.columns.2.xyz
        // Home opens on its own a second in, over the surroundings: the launcher is the first thing seen.
        if !homeOpened, t2 - launchTime > 1, uiWindow != nil, lock?.locked != true { homeOpened = true; launch(WindowKind.home) }
        if settings.browserOpen && browser == nil && uiWindow != nil && windows?.window(.browser) == nil { launch(WindowKind.browser) }
        if !settings.browserOpen && browser != nil && windows?.window(.browser) != nil { windows?.close(.browser) }

        // The hands as of this frame, and the grab demo they drive.
        overlay.clear()
        reticleThisFrame = false
        var toolbarQuads: [(MTLTexture, Int)] = []
        var tracked: [TrackedHandState] = []
        if let hands = source.hands {
            tracked = hands.hands(at: predictTo)
            hands.hertz = settings.handHzLive
        }
        // The finger laser: while a finger aims, the pointer's ray goes to the fingertip instead of
        // straight ahead, and everything that hovers or selects follows it.
        fingerNow = false
        fingerDotAt = nil
        let fingerPressableBefore = fingerPressableNow
        let fingerPageBefore = fingerPageNow
        let fingerToolbarBefore = fingerToolbarNow
        fingerPressableNow = false
        fingerPageNow = false
        fingerToolbarNow = false
        do {
            let ridingEarly = (games?.current as? GridRide)?.riding ?? false
            let free = !(lock?.locked ?? false) && !ridingEarly && !(browser?.isImmersive ?? false) && !(media?.isProjected ?? false)
                && grab.phase == .idle && pageTouch == nil && fakeHand == nil && !(handRing?.isShown ?? false)
            fingerPointer.update(hands: tracked, time: t2, allowed: free)
            if let ray = fingerPointer.ray(head: headInWorld.columns.3.xyz) {
                let up = headInWorld.columns.1.xyz
                let right = simd_normalize(simd_cross(ray.direction, up))
                let trueUp = simd_cross(right, ray.direction)
                pointerHead.columns.0 = SIMD4(right, 0)
                pointerHead.columns.1 = SIMD4(trueUp, 0)
                pointerHead.columns.2 = SIMD4(-ray.direction, 0)
                pointerOrigin = ray.origin
                pointerDirection = ray.direction
                fingerNow = true
            }
        }
        // The lock: while locked only the keypad draws and takes the gaze.
        var lockedNow = false
        if let lock, lock.locked {
            lockedNow = true
            if lock.panel.pane.centre == .zero || simd_distance(lock.panel.pane.centre, headInWorld.columns.3.xyz) > 3 {
                lock.panel.pane.place(ahead: headInWorld, distance: 1.0)
            }
            let origin = pointerOrigin
            let forward = pointerDirection
            let hit = lock.panel.pane.hit(origin: origin, direction: forward)
            _ = lock.panel.hover(hit?.uv)
            lock.render()
        }
        if let fake = fakeHand {
            // A flat hand 0.4 m ahead and a little right and down, punched forward when asked.
            let forward = -headInWorld.columns.2.xyz
            let right = headInWorld.columns.0.xyz
            let punch: Float = t2 < fake.punchUntil ? Float((fake.punchUntil - t2) / 0.2) * 0.4 : 0
            let origin = headInWorld.columns.3.xyz + forward * (0.4 + punch) + right * 0.15 - SIMD3(0, 0.12, 0)
            var joints = [SIMD3<Float>](repeating: origin, count: HandGeometry.jointCount)
            for (i, j) in joints.enumerated() { _ = j; joints[i] = origin + right * Float(i % 5) * 0.015 + forward * Float(i / 5) * 0.02 }
            let tips = fake.pinched ? origin + forward * 0.08 : origin + forward * 0.09
            joints[HandGeometry.thumbTip] = tips - right * (fake.pinched ? 0.005 : 0.05)
            joints[HandGeometry.indexTip] = tips + right * 0.005
            tracked.append(TrackedHandState(joints: joints, pinched: fake.pinched, pinchPoint: tips, handedness: 1, confidence: 1, distance: 0.4))
        }
        // Selects this frame: a pinch beginning, a screen tap, or a double tap on the viewer.
        // A select is one more hand pinching than last frame. It was a hand of each side
        // starting to pinch, and the tracker's left/right guess flipping mid-pinch made one pinch
        // two selects: play then pause at once (phone round 10, log "Pinch left ... Release right").
        let pinchedHands = tracked.filter(\.pinched).count
        var select = pinchedHands > pinchedHandsWas
        // The finger laser opens what its dot rests on for half a second.
        fingerDwellProgress = 0
        // The bottom bar's buttons wait longer: a stray rest on "Hands" once switched the outline off.
        let fingerNeeded = fingerPressableBefore ? (fingerToolbarBefore ? 1.0 : 0.5) : 0.75
        if fingerNow, fingerPressableBefore || fingerPageBefore {
            let at = pointerDirection
            // A hand close to the head swings the ray more for the same shake of the finger (1 cm at
            // 20 cm is 3 degrees), so the rest that opens something allows more movement there.
            let tipDistance = max(simd_distance(fingerPointer.tip, headInWorld.columns.3.xyz), 0.1)
            let tolerance = 0.04 * min(max(0.45 / tipDistance, 1), 2.5)
            if let anchor = fingerDwellAnchor, simd_distance(anchor, at) < (fingerDwellFired ? 2 * tolerance : tolerance) {
                if !fingerDwellFired {
                    fingerDwellProgress = Float(min(1, (t2 - fingerDwellStart) / fingerNeeded))
                    if t2 - fingerDwellStart >= fingerNeeded {
                        fingerDwellFired = true
                        fingerDwellProgress = 0
                        select = true
                        log("[Finger] Dwell: opened what the dot rests on (\(fingerPressableBefore ? "button" : "page"))")
                    }
                }
            } else {
                fingerDwellAnchor = at
                fingerDwellStart = t2
                fingerDwellFired = false
            }
        } else {
            fingerDwellAnchor = nil
            fingerDwellFired = false
        }
        pinchedHandsWas = pinchedHands
        // A controller: A selects, B closes a menu or app, the left stick scrolls or looks, the
        // right stick looks in desk mode.
        let pad = controllers.take()
        // A controller's or the watch's select isn't a pinch: a page holding the hands still gets it.
        var plainSelect = false
        if pad.select { select = true; plainSelect = true }
        if pad.menu { toolbar?.press("more") }
        if pad.back { if toolbar?.menuOpen == true { toolbar?.press("closemenu") } else { closeApp() } }
        if source.predictedCameraTransform(at: predictTo) == nil, simd_length(pad.rightStick) > 0.1 {
            deskLook(yawDelta: -pad.rightStick.x * frameDt * 2, pitchDelta: pad.rightStick.y * frameDt * 2)
        }
        if let browser, !browser.isImmersive, abs(pad.stick.y) > 0.15 {
            browser.scroll(dy: -pad.stick.y * 900 * frameDt)
        }
        let tap = tapRequests.value
        if tap != 0 {
            tapRequests.value = 0
            // Kind 1 is the first tap of a pair (the target is sampled now), kind 2 the second: a
            // double tap, which ends a WebXR session or the coaster and otherwise selects. The
            // exits sat under kind 1 by mistake, so a single tap ended things and a double never
            // reached them (owner, 2026-11-07). Kind 3 is the watch's Select: a select and never an
            // exit, or pressing it in a WebXR session or on the coaster would end them.
            if tap == 3 {
                select = true
                plainSelect = true
                watchSelectsSeen += 1
                if watchSelectsSeen <= 3 { log("[Watch] Select reached the frame") }
            }
            else if tap == 2, browser?.isImmersive == true { browser?.endSession(); log("[WebXR] Session ended by the viewer's double tap") }
            else if tap == 2, games?.current is GridRide { games?.press("stop"); log("[Games] Coaster stopped by the viewer's double tap") }
            else if tap == 1 {
                doubleTapPending = true
                doubleTapTarget = browser?.window.gaze(from: pointerHead)?.uv
            } else {
                select = true
            }
        }
        if lockedNow, let lock {
            if select, lock.panel.pane.hit(origin: pointerOrigin, direction: pointerDirection) != nil, let id = lock.panel.hovered {
                lock.press(id)
            }
            select = false
        }
        if let at = recentreAfterSwitch, t2 >= at {
            recentreAfterSwitch = nil
            windows?.rearrange(head: headInWorld)
            browser?.recentreSession()
            placeDock(headInWorld)
            if let games, games.current?.summary != nil { games.placeSummary(head: headInWorld) }
        }
        // The windows: title bars, drags, sizes; the app panes follow their windows.
        var pinchHeld = tracked.contains { $0.pinched }
        if fakeHand?.pinched == true { pinchHeld = true }
        let ridingNow = (games?.current as? GridRide)?.riding ?? false
        handRing?.update(hands: tracked, head: pointerOrigin, time: t2,
                         allowed: settings.handRing && !lockedNow && !ridingNow && !(browser?.isImmersive ?? false)
                            && !(media?.isProjected ?? false) && grab.phase == .idle && pageTouch == nil && fakeHand == nil)
        if let windows, !lockedNow, !ridingNow, !(browser?.isImmersive ?? false) {
            resizeWithHands(windows: windows, tracked: tracked, origin: pointerOrigin, direction: pointerDirection, select: &select, pinchHeld: pinchHeld)
            moveWithHands(windows: windows, tracked: tracked, origin: pointerOrigin, direction: pointerDirection, time: t2, select: &select)
            addCornerHandles(windows: windows, origin: pointerOrigin, direction: pointerDirection)
        } else if grab.phase != .idle {
            grab.reset()
            windows?.windows.forEach { $0.grabbed = false }
        }
        if let windows, !lockedNow, !ridingNow {
            let result = windows.frame(head: pointerHead, select: select, pinchHeld: pinchHeld, time: t2)
            if result.consumed { select = false }
            for w in windows.visible {
                switch w.kind {
                case .browser:
                    if let browser { browser.window = w.pane; browser.setTextScale(settings.textScaleLive) }
                    // The bar sits above the chrome, whose height follows the window's width.
                    if let chrome { w.barGap = chrome.panel.pane.heightMeters + 0.03 }
                case .media, .files:
                    if let media {
                        media.grid.pane.centre = w.pane.centre; media.grid.pane.right = w.pane.right; media.grid.pane.up = w.pane.up; media.grid.pane.widthMeters = w.pane.widthMeters
                        media.window = w.pane
                        media.shape = w.shape
                        media.onShape = { [weak w] choice in w?.setShape(choice) }
                        // A flat picture can be taller than its window's pane: the bar rises above
                        // it and the controls hang below it, so it never covers them.
                        var shownHeight = w.pane.heightMeters
                        if media.screen == .viewing, !media.isProjected { shownHeight = max(shownHeight, media.flatSize().height) }
                        w.barGap = max(0.015, (shownHeight - w.pane.heightMeters) / 2 + 0.015)
                        media.controls.pane.right = w.pane.right; media.controls.pane.up = w.pane.up
                        media.controls.pane.centre = w.pane.centre - w.pane.up * (shownHeight / 2 + 0.1)
                        media.controls.pane.widthMeters = w.pane.widthMeters
                    }
                case .games:
                    if let games { games.panel.pane.centre = w.pane.centre; games.panel.pane.right = w.pane.right; games.panel.pane.up = w.pane.up; games.panel.pane.widthMeters = w.pane.widthMeters }
                case .gameControls:
                    if let games { games.controlsPanel.pane = w.pane }
                case .places:
                    if let places { places.panel.pane.centre = w.pane.centre; places.panel.pane.right = w.pane.right; places.panel.pane.up = w.pane.up; places.panel.pane.widthMeters = w.pane.widthMeters }
                case .settings:
                    if let settingsWindow { settingsWindow.panel.pane = w.pane }
                case .music:
                    if let music { music.panel.pane = w.pane }
                case .home:
                    if let home { home.panel.pane = w.pane }
                case .web2, .web3:
                    break
                }
                // A media viewer with its controls hidden hides its bar too.
                let barHidden = (w.kind == .media || w.kind == .files) && (media?.controlsHidden ?? false) && media?.screen == .viewing
                if !barHidden, let t = w.titleBar.texture { toolbarQuads.append((t, 8 + windows.visible.firstIndex { $0 === w }!)) }
            }
            // The home menu, the settings and music windows: panels with buttons.
            let origin = pointerOrigin
            let forward = pointerDirection
            if windows.window(.home)?.minimized == false, let home {
                home.layout(open: windows.windows.map(\.kind))
                let hit = home.panel.pane.hit(origin: origin, direction: forward)
                _ = home.panel.hover(hit?.uv)
                if select, hit != nil, let id = home.panel.hovered { if home.press(id) { windows.close(.home) }; select = false }
                home.render()
                if let t = home.panel.texture { toolbarQuads.append((t, 20)) }
            }
            if windows.window(.settings)?.minimized == false, let settingsWindow {
                let hit = settingsWindow.panel.pane.hit(origin: origin, direction: forward)
                _ = settingsWindow.panel.hover(hit?.uv)
                if select, hit != nil, let id = settingsWindow.panel.hovered { settingsWindow.press(id); select = false }
                settingsWindow.layout()
                settingsWindow.render()
                if let t = settingsWindow.panel.texture { toolbarQuads.append((t, 21)) }
            }
            if windows.window(.music)?.minimized == false, let music {
                let hit = music.panel.pane.hit(origin: origin, direction: forward)
                _ = music.panel.hover(hit?.uv)
                if select, hit != nil, let id = music.panel.hovered { music.press(id); select = false }
                music.render()
                if let t = music.panel.texture { toolbarQuads.append((t, 22)) }
            }
            // A prompt for a generated place: the keyboard types it, Go sends it.
            if promptingForPlace, let keyboard, let places {
                keyboard.panel.pane.widthMeters = places.panel.pane.widthMeters
                keyboard.panel.pane.right = places.panel.pane.right
                let hung = places.panel.pane.hanging(height: keyboard.panel.pane.heightMeters)
                keyboard.panel.pane.up = hung.up
                keyboard.panel.pane.centre = hung.centre
                let hit = keyboard.panel.pane.hit(origin: origin, direction: forward)
                _ = keyboard.panel.hover(hit?.uv)
                if select, hit != nil, let id = keyboard.panel.hovered {
                    switch keyboard.press(id) {
                    case .text(let t): placeEdit.insert(t)
                    case .key("Enter"): promptingForPlace = false; places.generate(prompt: placePrompt)
                    case .key(let k): placeEdit.key(k)
                    case .mic: onDictate?()
                    default: break
                    }
                    select = false
                }
                keyboard.setField(before: placeEdit.before, after: placeEdit.after)
                keyboard.render()
                if let t = keyboard.panel.texture { toolbarQuads.append((t, 2)) }
            }
        }
        // The grab demo's cubes are a launch option (`demo 1`), not part of the interface.
        if settings.demo && browser == nil && games == nil && !lockedNow {
            grabDemo.update(hands: tracked, time: predictTo)
            grabDemo.draw(into: &overlay)
        }
        if let games, !lockedNow {
            let origin = pointerOrigin
            let forward = pointerDirection
            let hit = windows?.window(.games)?.minimized == false ? games.panel.pane.hit(origin: origin, direction: forward) : nil
            _ = games.panel.hover(hit?.uv)
            var gameSelect = select
            if select, hit != nil, let id = games.panel.hovered {
                games.press(id)
                select = false
                gameSelect = false
            }
            // A game's start minimizes the launcher and opens the game's own controls; its stop
            // brings the launcher back (owner, 2026-11-07: the game, not the menu, until they exit).
            if games.currentID != lastGameID {
                lastGameID = games.currentID
                summaryShown = false
                if games.current != nil {
                    // Hands and a body in the room need the head's position: 6DoF while a game runs
                    // (the coaster is the one that does without).
                    if !(games.current is GridRide), settings.degreesOfFreedom == 3 { dofBeforeGame = 3; settings.degreesOfFreedom = 6; log("[Games] 6DoF for the game") }
                    windows?.minimize(.games)
                    if games.hasControls {
                        let existed = windows?.window(.gameControls) != nil
                        let w = windows?.open(.gameControls, head: headInWorld, aspect: 1600.0 / 300.0, width: 1.4)
                        if !existed { w?.pane.centre.y -= 0.35 }
                    }
                } else {
                    windows?.close(.gameControls)
                    windows?.open(.games, head: headInWorld, aspect: 1600.0 / 760.0)
                    if let before = dofBeforeGame { settings.degreesOfFreedom = before; dofBeforeGame = nil }
                }
            }
            if windows?.window(.gameControls)?.minimized == false, !ridingNow {
                let hit = games.controlsPanel.pane.hit(origin: origin, direction: forward)
                _ = games.controlsPanel.hover(hit?.uv)
                if select, hit != nil, let id = games.controlsPanel.hovered { games.press(id); select = false; gameSelect = false }
                games.renderControls()
                if let t = games.controlsPanel.texture { toolbarQuads.append((t, 26)) }
            }
            // A finished game's summary: its numbers, Play again and Exit, ahead of the player.
            var summaryHit = false
            if games.current?.summary != nil {
                if !summaryShown { games.placeSummary(head: headInWorld); summaryShown = true }
                let hit = games.summaryPanel.pane.hit(origin: origin, direction: forward)
                summaryHit = hit != nil
                _ = games.summaryPanel.hover(hit?.uv)
                if select, hit != nil, let id = games.summaryPanel.hovered, id == "again" || id == "exit" {
                    games.press(id); select = false; gameSelect = false
                    log("[Games] Summary: \(id == "again" ? "play again" : "exit")")
                }
                games.renderSummary()
                if games.current?.summary != nil, let t = games.summaryPanel.texture { toolbarQuads.append((t, 27)) }
            } else {
                summaryShown = false
            }
            // Whether the pointer is on the interface: a pinch there is for a button, not the game.
            let onWindow = windows?.visible.contains { w in
                (!w.barHidden && w.titleBar.pane.hit(origin: origin, direction: forward) != nil) || w.pane.hit(origin: origin, direction: forward) != nil
            } ?? false
            let onDock = (toolbar?.dockShown ?? false) && (toolbar?.panel.pane.hit(origin: origin, direction: forward) != nil || toolbar?.tray.pane.hit(origin: origin, direction: forward) != nil)
            let room = (source as? ARController)?.room
            var context = GameContext(head: headInWorld, hands: tracked, floorHeight: room?.floorHeight ?? floorHeight,
                                      surfaces: room?.all ?? [], time: t2, dt: frameDt, select: gameSelect, meshes: games.meshes)
            context.pointerOnInterface = onWindow || onDock || summaryHit
            context.stick = pad.stick
            scene3D.clear()
            scene3D.floorHeight = context.floorHeight
            games.frame(context, overlay: &overlay, scene: &scene3D)
            rideTransform = (games.current as? GridRide)?.riderTransform ?? matrix_identity_float4x4
            games.render()
            if windows?.window(.games)?.minimized == false, let t = games.panel.texture { toolbarQuads.append((t, 6)) }
            if let hit {
                let at = games.panel.pane.centre + games.panel.pane.right * ((hit.uv.x - 0.5) * games.panel.pane.widthMeters) + games.panel.pane.up * ((0.5 - hit.uv.y) * games.panel.pane.heightMeters)
                addReticle(at - forward * 0.01, hot: true, eye: origin)
            }
        }
        // Everything before this point can hide behind the room; the hands and reticles cannot.
        overlayUnoccludedStart = overlay.vertices.count
        if settings.showHandsLive {
            let eyeMid = headInWorld.columns.3.xyz
            for hand in tracked { overlay.addHand(hand, eye: eyeMid) }
        }
        var quads: [(MTLBuffer?, MTLTexture, SIMD4<Float>, Int)] = []
        // The dock: hidden while the keyboard hangs where it would be.
        // The dock and its Apps button at the feet: neither during a WebXR session or 360 playback.
        if let toolbar, !(browser?.isImmersive ?? false), !lockedNow, !(browser?.keyboardShown ?? false), !(media?.isProjected ?? false) {
            let origin = pointerOrigin
            let forward = pointerDirection
            toolbar.tick(time: t2)
            toolbar.minimized = windows?.minimized.map(\.kind) ?? []
            toolbar.musicPlaying = (music?.hasQueue ?? false) ? music?.isPlaying : nil
            toolbar.riding = ridingNow
            if ridingNow { toolbar.hideDock() }
            let rideUp: SIMD3<Float>? = ridingNow ? (rideTransform * SIMD4<Float>(0, 1, 0, 0)).xyz : nil
            if !ridingNow, let statusChip, settings.statusChip {
                statusChip.place(head: headInWorld)
                toolbar.placeBeside(chip: statusChip.panel.pane)
            } else {
                toolbar.placeFeet(head: headInWorld, floor: (source as? ARController)?.room.floorHeight ?? floorHeight, rideUp: rideUp)
            }
            var hit: (ScenePanel, SIMD2<Float>)?
            if toolbar.dockShown, let h = toolbar.panel.pane.hit(origin: origin, direction: forward) { hit = (toolbar.panel, h.uv) }
            else if toolbar.trayShown, let h = toolbar.tray.pane.hit(origin: origin, direction: forward) { hit = (toolbar.tray, h.uv) }
            else if !toolbar.dockShown, let h = toolbar.menu.pane.hit(origin: origin, direction: forward) { hit = (toolbar.menu, h.uv) }
            // The Apps button beside the chip is magnetic: a gaze within 9° of it is on it, so it
            // need not be hunted for (phone round 12).
            else if !toolbar.dockShown, toolbar.besideChip, Self.aimed(at: toolbar.menu.pane.centre, from: origin, along: forward, within: 9) { hit = (toolbar.menu, SIMD2(0.5, 0.5)) }
            _ = toolbar.panel.hover(hit?.0 === toolbar.panel ? hit?.1 : nil)
            _ = toolbar.tray.hover(hit?.0 === toolbar.tray ? hit?.1 : nil)
            _ = toolbar.menu.hover(hit?.0 === toolbar.menu ? hit?.1 : nil)
            if select, let (panel, _) = hit, let id = panel.hovered {
                if id == "feet" {
                    if ridingNow { games?.press("stop"); log("[Games] Coaster stopped from the button at the feet") }
                    else {
                        // The dock opens where the head looks now (it stayed where it was first hung,
                        // which after a turn or a 3DoF switch was off to the side).
                        placeDock(headInWorld)
                        toolbar.showDock(time: t2)
                    }
                } else { toolbar.press(id); toolbar.showDock(time: t2) }
                select = false
            }
            toolbar.render()
            if toolbar.dockShown, let t = toolbar.panel.texture { toolbarQuads.append((t, 3)) }
            if toolbar.trayShown, let t = toolbar.tray.texture { toolbarQuads.append((t, 28)) }
            if !toolbar.dockShown, let t = toolbar.menu.texture { toolbarQuads.append((t, 4)) }
            if let (panel, uv) = hit, browser == nil || panel === toolbar.menu {
                // The reticle on the dock when nothing else draws one.
                let at = panel.pane.centre + panel.pane.right * ((uv.x - 0.5) * panel.pane.widthMeters) + panel.pane.up * ((0.5 - uv.y) * panel.pane.heightMeters)
                addReticle(at - forward * 0.01, hot: true, eye: origin)
            }
        }
        // Raya: quiet while locked; her status line under the view.
        if let raya {
            raya.setSuspended("lock", lockedNow)
            raya.tick(time: t2)
            if raya.statusVisible(time: t2), !(browser?.isImmersive ?? false) {
                raya.placeStatus(head: headInWorld)
                raya.renderStatus()
                if let t = raya.panel.texture { toolbarQuads.append((t, 29)) }
            }
        }
        if let handRing, handRing.isShown {
            handRing.render()
            if let t = handRing.panel.texture { toolbarQuads.append((t, 33)) }
            handRing.drawRay(into: &overlay, eye: pointerOrigin)
        }
        if let statusChip, settings.statusChip, !lockedNow, !(browser?.isImmersive ?? false), !(media?.isProjected ?? false) {
            statusChip.place(head: headInWorld)
            statusChip.render()
            if let t = statusChip.panel.texture { toolbarQuads.append((t, 30)) }
        }
        // Places: the panel, and the scan it asks for.
        if let places, windows?.window(.places)?.minimized == false, !lockedNow {
            let origin = pointerOrigin
            let forward = pointerDirection
            let hit = places.panel.pane.hit(origin: origin, direction: forward)
            _ = places.panel.hover(hit?.uv)
            if select, hit != nil, let id = places.panel.hovered {
                if places.press(id) { settings.surfaces.toggle() }
                select = false
            }
            places.render()
            if let t = places.panel.texture { toolbarQuads.append((t, 25)) }
            if let hit {
                let at = places.panel.pane.centre + places.panel.pane.right * ((hit.uv.x - 0.5) * places.panel.pane.widthMeters) + places.panel.pane.up * ((0.5 - hit.uv.y) * places.panel.pane.heightMeters)
                addReticle(at - forward * 0.01, hot: true, eye: origin)
            }
        }
        if let ar = source as? ARController { ar.setScanning(settings.surfaces) }
        let room = (source as? ARController)?.room
        surfacesAppear += (settings.surfaces ? 1 : -1) * frameDt / 0.6
        surfacesAppear = min(max(surfacesAppear, 0), 1)
        var surfaceBuffer: MTLBuffer?
        var surfaceVertexCount = 0
        if surfacesAppear > 0.01, let room {
            var vertices: [SurfaceVertex] = []
            for surface in room.all {
                for i in surface.indices where Int(i) < surface.vertices.count { vertices.append(surface.vertices[Int(i)]) }
            }
            if !vertices.isEmpty {
                let bytes = vertices.count * MemoryLayout<SurfaceVertex>.stride
                while surfaceBuffers.count < 3 { surfaceBuffers.append(device.makeBuffer(length: 1 << 20, options: .storageModeShared)!) }
                surfaceBufferIndex = (surfaceBufferIndex + 1) % surfaceBuffers.count
                let buffer = surfaceBuffers[surfaceBufferIndex]
                if bytes <= buffer.length {
                    vertices.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }
                    surfaceBuffer = buffer
                    surfaceVertexCount = vertices.count
                }
            }
        }
        var mediaTextures: (picture: MTLTexture?, eyes: MTLTexture?) = (nil, nil)
        var mediaUniforms = MediaUniforms()
        if let media, windows?.visible.contains(where: { $0.kind == .media || $0.kind == .files }) == false { media.pausePlayback() }
        if let media, windows?.visible.contains(where: { $0.kind == .media || $0.kind == .files }) == true, !lockedNow {
            let origin = pointerOrigin
            let forward = pointerDirection
            let panel = media.screen == .viewing ? media.controls : media.grid
            var hit = media.controlsHidden && media.screen == .viewing ? nil : panel.pane.hit(origin: origin, direction: forward)
            _ = panel.hover(hit?.uv)
            media.gaze(uv: hit?.uv, pinchHeld: pinchHeld, time: t2)
            if media.scrub(uv: hit?.uv, pinchHeld: pinchHeld, select: select) { select = false }
            if media.controlsHidden, media.screen == .viewing, select { media.showControls(); select = false }
            windows?.window(.media)?.barHidden = media.controlsHidden && media.screen == .viewing
            windows?.window(.files)?.barHidden = media.controlsHidden && media.screen == .viewing
            // The keyboard under the Files grid types the search.
            let filesKeys = media.isFiles && media.screen == .items
            if filesKeys, let keyboard {
                keyboard.panel.pane.right = media.grid.pane.right
                keyboard.panel.pane.widthMeters = media.grid.pane.widthMeters
                let hung = media.grid.pane.hanging(height: keyboard.panel.pane.heightMeters)
                keyboard.panel.pane.up = hung.up
                keyboard.panel.pane.centre = hung.centre
                let keyHit = keyboard.panel.pane.hit(origin: origin, direction: forward)
                _ = keyboard.panel.hover(keyHit?.uv)
                if select, keyHit != nil, let id = keyboard.panel.hovered {
                    switch keyboard.press(id) {
                    case .text(let t): media.type(t)
                    case .key(let k): media.key(k)
                    case .mic: onDictate?()
                    case .none: break
                    }
                    select = false
                }
                keyboard.setField(before: media.queryEdit.before, after: media.queryEdit.after)
                keyboard.render()
                if let t = keyboard.panel.texture { toolbarQuads.append((t, 2)) }
                if hit == nil, let keyHit { hit = keyHit; _ = keyHit }
            }
            if select, hit != nil, let id = panel.hovered {
                media.press(id)
                select = false
            }
            media.render()
            mediaTextures = media.frame(hostTime: t2)
            mediaUniforms = media.uniforms()
            if media.screen == .viewing {
                if !media.controlsHidden, let t = media.controls.texture { toolbarQuads.append((t, 5)) }
            } else if let t = media.grid.texture {
                toolbarQuads.append((t, 24))
            }
            if let hit {
                let at = panel.pane.centre + panel.pane.right * ((hit.uv.x - 0.5) * panel.pane.widthMeters) + panel.pane.up * ((0.5 - hit.uv.y) * panel.pane.heightMeters)
                addReticle(at - forward * 0.01, hot: true, eye: origin)
            }
        }
        // The page windows (tabs moved out beside the browser): their pictures, the gaze on them,
        // and a pinch on them, which taps, scrolls or holds as on the browser's own page.
        if let browser, let windows, !lockedNow, !browser.isImmersive {
            let origin = pointerOrigin
            let forward = pointerDirection
            // The browser's own bar and keyboard, and its page when nearer, come first.
            let onBrowserPanels = chrome?.panel.pane.hit(origin: origin, direction: forward) != nil
                || ((browser.keyboardShown || browser.fieldFocused) && keyboard?.panel.pane.hit(origin: origin, direction: forward) != nil)
            let mainHit = windows.window(.browser)?.minimized == false ? browser.window.hit(origin: origin, direction: forward) : nil
            var nearest: (kind: WindowKind, uv: SIMD2<Float>, point: SIMD3<Float>, up: SIMD3<Float>)?
            for (slot, kind) in WindowKind.pageWindows.enumerated() {
                guard let w = windows.window(kind), !w.minimized, let tab = browser.tab(in: kind) else { continue }
                if let texture = tab.texture { quads.append((nil, texture, SIMD4(1, 1, 1, 1), 31 + slot)) }
                let site = WebBridge.shorten(tab.url?.absoluteString ?? "")
                w.customTitle = site.isEmpty ? nil : String(site.prefix(28))
                guard !onBrowserPanels, let hit = w.pane.hit(origin: origin, direction: forward) else { continue }
                let distance = simd_distance(origin, hit.point)
                if let mainHit, simd_distance(origin, mainHit.point) < distance { continue }
                if let n = nearest, simd_distance(origin, n.point) < distance { continue }
                nearest = (kind, hit.uv, hit.point, w.pane.up)
            }
            for kind in WindowKind.pageWindows { browser.hover(kind, uv: nearest?.kind == kind ? nearest?.uv : nil, time: t2) }
            browser.lookedAt = nearest?.kind
            if let nearest {
                if select, !plainSelect, let hand = tracked.first(where: \.pinched) {
                    pageTouch = PageTouch(start: hand.pinchPoint, uv: nearest.uv, seen: t2, target: nearest.kind, up: nearest.up)
                    select = false
                } else if select {
                    browser.click(at: nearest.uv, in: nearest.kind)
                    select = false
                }
                if fingerNow { fingerPageNow = true }
                addReticle(nearest.point - forward * 0.01, hot: true, eye: origin)
            }
        }
        if let browser, let chrome, let keyboard, windows?.window(.browser)?.minimized == false, !lockedNow {
            // The gaze on the panels, before the page: a panel under the gaze takes the select.
            let origin = pointerOrigin
            let forward = pointerDirection
            let eyeMid = origin
            var panelHit: (ScenePanel, SIMD2<Float>)?
            let showKeyboard = browser.keyboardShown || browser.fieldFocused || !browser.typed.isEmpty
            for panel in [chrome.panel] + (showKeyboard ? [keyboard.panel] : []) {
                if let hit = panel.pane.hit(origin: origin, direction: forward) { panelHit = (panel, hit.uv); break }
            }
            _ = chrome.panel.hover(panelHit?.0 === chrome.panel ? panelHit?.1 : nil)
            _ = keyboard.panel.hover(panelHit?.0 === keyboard.panel ? panelHit?.1 : nil)
            var pageSelect = select && !browser.isImmersive
            if select, !browser.isImmersive, let (panel, _) = panelHit, let id = panel.hovered {
                pageSelect = false
                pressPanel(panel, id: id)
            }
            if doubleTapPending && select { doubleTapPending = false }
            // A pinch on the page waits: a tap if it ends where it began, a scroll if the hand
            // moves up or down first, a move of the window if it is held still (phone round 12).
            var pageTap = pageSelect
            if pageSelect, !plainSelect, let hand = tracked.first(where: \.pinched), let start = browser.window.gaze(from: pointerHead) {
                pageTouch = PageTouch(start: hand.pinchPoint, uv: start.uv, seen: t2, target: .browser, up: browser.window.up)
                pageTap = false
            }
            let gaze = browser.frame(head: pointerHead, hands: tracked, select: pageTap || (select && browser.isImmersive), plainSelect: plainSelect, time: predictTo,
                                     deltaTime: frameDt,
                                     eyeAboveFloor: (source as? ARController)?.room.floorHeight.map { pointerHead.columns.3.y - $0 },
                                     room: (source as? ARController)?.room)
            if !browser.isImmersive {
                chrome.update(browser: browser, shape: windows?.window(.browser)?.shape ?? ScreenShape())
                chrome.render(typing: !browser.typed.isEmpty)
                keyboard.setField(before: browser.keyboardField.before, after: browser.keyboardField.after)
                keyboard.render()
                layoutPanels()
                if let texture = browser.current?.texture { quads.append((nil, texture, SIMD4(1, 1, 1, 1), 0)) }
                if let texture = chrome.panel.texture { quads.append((nil, texture, SIMD4(1, 1, 1, 1), 1)) }
                if showKeyboard, let texture = keyboard.panel.texture { quads.append((nil, texture, SIMD4(1, 1, 1, 1), 2)) }
                // The reticle: a small ring where the gaze lands, on the page or a panel, else ahead.
                let reticleAt: SIMD3<Float>
                if let (panel, uv) = panelHit {
                    reticleAt = panel.pane.centre + panel.pane.right * ((uv.x - 0.5) * panel.pane.widthMeters) + panel.pane.up * ((0.5 - uv.y) * panel.pane.heightMeters)
                } else if let gaze {
                    reticleAt = gaze.point
                } else {
                    reticleAt = origin + forward * 1.3
                }
                let hot = panelHit != nil || gaze != nil
                if hot || !reticleThisFrame { addReticle(reticleAt - forward * 0.01, hot: hot, eye: eyeMid) }
            }
        }
        if let browser { followPageTouch(browser: browser, tracked: tracked, time: t2) }
        var quadBuffer: MTLBuffer?
        var curvedSlots: [Int: (start: Int, count: Int)] = [:]
        // The rounded corners of the page and picture slots: width, height, radius in metres.
        var roundedSlots: [Int: SIMD4<Float>] = [:]
        if lockedNow, let t = lock?.panel.texture { toolbarQuads.append((t, 23)) }
        for (texture, slot) in toolbarQuads { quads.append((nil, texture, SIMD4(1, 1, 1, 1), slot)) }
        if !quads.isEmpty {
            // Five quads' vertices in one buffer: the window, the chrome, the keyboard, the toolbar, the menu.
            var vertices: [QuadVertex] = []
            vertices += browser?.window.quad ?? BrowserWindow().quad
            vertices += chrome?.panel.pane.quad ?? BrowserWindow().quad
            vertices += keyboard?.panel.pane.quad ?? BrowserWindow().quad
            vertices += toolbar?.panel.pane.quad ?? BrowserWindow().quad
            vertices += toolbar?.menu.pane.quad ?? BrowserWindow().quad
            vertices += media?.controls.pane.quad ?? BrowserWindow().quad   // 5
            vertices += games?.panel.pane.quad ?? BrowserWindow().quad   // 6
            vertices += media?.flatQuad() ?? BrowserWindow().quad   // 7... no: 7+ are title bars
            // Title bars 8..19, then home 20, settings 21, music 22, lock 23.
            while vertices.count < 8 * 6 { vertices += BrowserWindow().quad }
            for i in 0..<12 {
                if let w = windows?.visible.dropFirst(i).first { vertices += w.titleBar.pane.quad } else { vertices += BrowserWindow().quad }
            }
            vertices += home?.panel.pane.quad ?? BrowserWindow().quad
            vertices += settingsWindow?.panel.pane.quad ?? BrowserWindow().quad
            vertices += music?.panel.pane.quad ?? BrowserWindow().quad
            vertices += lock?.panel.pane.quad ?? BrowserWindow().quad   // 23
            vertices += media?.grid.pane.quad ?? BrowserWindow().quad    // 24
            vertices += places?.panel.pane.quad ?? BrowserWindow().quad  // 25
            vertices += games?.controlsPanel.pane.quad ?? BrowserWindow().quad  // 26
            vertices += games?.summaryPanel.pane.quad ?? BrowserWindow().quad   // 27
            vertices += toolbar?.tray.pane.quad ?? BrowserWindow().quad         // 28
            vertices += raya?.panel.pane.quad ?? BrowserWindow().quad           // 29
            vertices += statusChip?.panel.pane.quad ?? BrowserWindow().quad     // 30
            for kind in WindowKind.pageWindows {                                 // 31, 32: page windows
                if let w = windows?.window(kind), !w.minimized { vertices += w.pane.quad } else { vertices += BrowserWindow().quad }
            }
            vertices += handRing?.panel.pane.quad ?? BrowserWindow().quad       // 33: the hand's ring
            // Bent screens (this fork): their strips after the fixed slots, drawn in place of the slot.
            func addCurved(_ slot: Int, _ pane: BrowserWindow?) {
                guard let pane else { return }
                roundedSlots[slot] = SIMD4(pane.widthMeters, pane.heightMeters, pane.cornerRadius, 0)
                guard pane.usedBend > 0 else { return }
                let strips = pane.surface
                curvedSlots[slot] = (vertices.count, strips.count)
                vertices += strips
            }
            addCurved(0, browser?.window)
            if let media, media.screen == .viewing, !media.isProjected { addCurved(7, media.flatPane()) }
            for (i, kind) in WindowKind.pageWindows.enumerated() {
                if let w = windows?.window(kind), !w.minimized { addCurved(31 + i, w.pane) }
            }
            while quadBuffers.count < 3 { quadBuffers.append(device.makeBuffer(length: 262144, options: .storageModeShared)!) }
            quadBufferIndex = (quadBufferIndex + 1) % quadBuffers.count
            let buffer = quadBuffers[quadBufferIndex]
            vertices.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            quadBuffer = buffer
        }
        var glowBuffer: MTLBuffer?
        if (games?.current) == nil { scene3D.clear() }
        if !scene3D.glows.isEmpty {
            let bytes = scene3D.glows.count * MemoryLayout<OverlayVertex>.stride
            while glowBuffers.count < 3 { glowBuffers.append(device.makeBuffer(length: 1 << 20, options: .storageModeShared)!) }
            glowBufferIndex = (glowBufferIndex + 1) % glowBuffers.count
            let buffer = glowBuffers[glowBufferIndex]
            if bytes <= buffer.length {
                scene3D.glows.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }
                glowBuffer = buffer
            }
        }
        // Nothing under the gaze drew a pointer: one straight ahead, so the wearer always sees
        // where they are looking (there was none in empty space, phone round 12).
        if !reticleThisFrame, !lockedNow, !ridingNow, !(browser?.isImmersive ?? false), !(media?.isProjected ?? false) {
            addReticle(pointerOrigin + pointerDirection * 1.3, hot: false, eye: pointerOrigin)
        }
        // Whether the finger's dot rests on a button or an icon of some panel or title bar.
        if fingerNow {
            let panels: [ScenePanel?] = [home?.panel, settingsWindow?.panel, music?.panel, toolbar?.panel, toolbar?.tray, toolbar?.menu,
                                         places?.panel, media?.grid, media?.controls, games?.panel, games?.controlsPanel, games?.summaryPanel,
                                         chrome?.panel, keyboard?.panel]
                + (windows?.visible.map { Optional($0.titleBar) } ?? [])
            if let toolbar {
                fingerToolbarNow = [toolbar.panel, toolbar.tray, toolbar.menu].contains { $0.hovered != nil && $0.pane.hit(origin: pointerOrigin, direction: pointerDirection) != nil }
            }
            fingerPressableNow = panels.contains { panel in
                guard let panel, panel.hovered != nil else { return false }
                return panel.pane.hit(origin: pointerOrigin, direction: pointerDirection) != nil
            }
        }
        // The finger laser's extras: the dotted line from the fingertip to its dot, and the head's own
        // dot (pink as before) wherever the head is looking.
        if fingerNow {
            let eyeMid = headInWorld.columns.3.xyz
            let headForward = -headInWorld.columns.2.xyz
            if t2 - fingerLoggedAt > 1 {
                fingerLoggedAt = t2
                let toTip = fingerPointer.tip - eyeMid
                let off = acos(max(-1, min(1, simd_dot(simd_normalize(toTip), headForward)))) * 180 / .pi
                log("[Finger] Aim: tip \(String(format: "%.2f", simd_length(toTip))) m from the head, \(String(format: "%.0f", off)) degrees off the view's middle, dot \(fingerDotAt == nil ? "on nothing" : "drawn")")
            }
            if let target = fingerDotAt {
                let reach = simd_distance(fingerPointer.tip, target)
                if reach > 0.1 {
                    let step: Float = 0.04
                    var d = step * 1.5
                    while d < reach - step {
                        overlay.addDot(fingerPointer.tip + (target - fingerPointer.tip) / reach * d, size: 0.004, eye: eyeMid, color: SIMD4(1, 1, 1, 0.38))
                        d += step
                    }
                }
            }
            var headAt = eyeMid + headForward * 1.3
            var headHot = false
            if let windows {
                for w in windows.visible {
                    if let h = w.pane.hit(origin: eyeMid, direction: headForward) { headAt = h.point - headForward * 0.01; headHot = true; break }
                }
            }
            let size: Float = headHot ? 0.022 : 0.018
            overlay.addDot(headAt, size: size, eye: eyeMid, color: headHot ? SIMD4(1.0, 0.25, 0.85, 0.7) : SIMD4(1, 1, 1, 0.55))
        }
        var overlayBuffer: MTLBuffer?
        if !overlay.vertices.isEmpty {
            let bytes = overlay.vertices.count * MemoryLayout<OverlayVertex>.stride
            if overlayBuffers.count < 3 {
                while overlayBuffers.count < 3 {
                    overlayBuffers.append(device.makeBuffer(length: 1 << 20, options: .storageModeShared)!)
                }
            }
            overlayBufferIndex = (overlayBufferIndex + 1) % overlayBuffers.count
            let buffer = overlayBuffers[overlayBufferIndex]
            if bytes <= buffer.length {
                overlay.vertices.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }
                overlayBuffer = buffer
            }
        }

        // Pass 1: the scene, both eyes at once (or one pass per eye without amplification). In an
        // immersive session the page has the screen, so the scene is skipped; in AR the page draws
        // over the passthrough, so only that is drawn, under its see-through view.
        let passes: [Int?] = (browser?.isImmersive ?? false) && !arNow ? [] : (phone ? [0] : (amplifies ? [nil] : [0, 1]))
        for slice in passes {
            let scenePass = MTLRenderPassDescriptor()
            scenePass.colorAttachments[0].texture = eyeTexture
            scenePass.colorAttachments[0].loadAction = .clear
            scenePass.colorAttachments[0].storeAction = .store
            scenePass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            scenePass.depthAttachment.texture = depthTexture
            scenePass.depthAttachment.loadAction = .clear
            scenePass.depthAttachment.storeAction = .dontCare
            scenePass.depthAttachment.clearDepth = 1
            var passUniforms = uniforms
            if let slice {
                scenePass.colorAttachments[0].slice = slice
                scenePass.depthAttachment.slice = slice
                // The shaders index the eyes by the amplification id, which is 0 here.
                if slice == 1 { passUniforms.eyes.0 = uniforms.eyes.1 }
            } else {
                scenePass.renderTargetArrayLength = 2
            }
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: scenePass) else { continue }
            encoder.label = "scene"
            if slice == nil {
                var mappings = [MTLVertexAmplificationViewMapping(viewportArrayIndexOffset: 0, renderTargetArrayIndexOffset: 0),
                                MTLVertexAmplificationViewMapping(viewportArrayIndexOffset: 0, renderTargetArrayIndexOffset: 1)]
                encoder.setVertexAmplificationCount(2, viewMappings: &mappings)
            }
            encoder.setVertexBytes(&passUniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&passUniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
            encoder.setDepthStencilState(depthNoneState)
            // A 360, 180 or panorama picture is the surroundings while it plays, passthrough or not
            // (the owner chose 360 and saw the room instead, 2026-11-07).
            if let media, media.isProjected, mediaTextures.picture != nil || mediaTextures.eyes != nil {
                encoder.setRenderPipelineState(mediaPipeline)
                encoder.setFragmentBytes(&mediaUniforms, length: MemoryLayout<MediaUniforms>.stride, index: 1)
                encoder.setFragmentTexture(mediaTextures.picture ?? mediaTextures.eyes, index: 0)
                encoder.setFragmentTexture(mediaTextures.eyes ?? eyeTexture, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            } else if passthroughNow, let frame {
                encoder.setRenderPipelineState(passthroughPipeline)
                encoder.setFragmentTexture(frame.luma, index: 0)
                encoder.setFragmentTexture(frame.chroma, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                // Over it, the same image laid on the LiDAR depth, so the room has stereo depth.
                if settings.depthPassthrough, let depth = frame.depth {
                    encoder.setRenderPipelineState(depthPassthroughPipeline)
                    encoder.setVertexTexture(depth, index: 0)
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 127 * 95 * 6)
                }
            } else if case .panorama = environment, let texture = places?.panoramaTexture ?? panoramaKeep {
                var u = MediaUniforms()
                let kind = places?.panoramaItem?.kind ?? .photo360
                u.projection = Int32(kind == .panorama ? MediaProjectionCylinder.rawValue : MediaProjectionEquirect360.rawValue)
                u.layout = Int32(MediaLayoutMono.rawValue)
                u.span = kind == .panorama ? min(2 * .pi, max(.pi / 3, Float(texture.width) / Float(max(texture.height, 1)) * .pi / 3)) : 2 * .pi
                u.height = tan(Float.pi / 6)
                u.brightness = 1
                encoder.setRenderPipelineState(mediaPipeline)
                encoder.setFragmentBytes(&u, length: MemoryLayout<MediaUniforms>.stride, index: 1)
                encoder.setFragmentTexture(texture, index: 0)
                encoder.setFragmentTexture(eyeTexture, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                panoramaKeep = texture
            } else if let media, media.isProjected, mediaTextures.picture != nil || mediaTextures.eyes != nil {
                encoder.setRenderPipelineState(mediaPipeline)
                encoder.setFragmentBytes(&mediaUniforms, length: MemoryLayout<MediaUniforms>.stride, index: 1)
                encoder.setFragmentTexture(mediaTextures.picture ?? mediaTextures.eyes, index: 0)
                encoder.setFragmentTexture(mediaTextures.eyes ?? eyeTexture, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            } else {
                encoder.setRenderPipelineState(skyPipeline)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                encoder.setRenderPipelineState(floorPipeline)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            }
            if arNow { encoder.endEncoding(); continue }
            // The real room's depth, so what follows can hide behind it; then its surfaces.
            if settings.occlusion, passthroughNow, let frame, let depth = frame.depth, let confidence = frame.depthConfidence {
                encoder.setRenderPipelineState(occlusionPipeline)
                encoder.setDepthStencilState(depthWriteState)
                encoder.setFragmentTexture(depth, index: 0)
                encoder.setFragmentTexture(confidence, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            if let surfaceBuffer, surfaceVertexCount > 0 {
                if !surfaceDrawLogged { surfaceDrawLogged = true; log("[Room] Drawing \(surfaceVertexCount / 3) surface triangles") }
                var su = SurfaceUniforms()
                su.color = SIMD4(0.55, 0.85, 1, 1)
                su.highlightColor = SIMD4(1, 0.8, 0.3, 1)
                su.gazePoint = SIMD4(0, 0, 0, 0)
                su.appear = surfacesAppear
                su.spacing = 0.2
                su.time = Float(t2 - launchTime)
                encoder.setRenderPipelineState(surfacePipeline)
                encoder.setDepthStencilState(depthNoneState)
                encoder.setVertexBuffer(surfaceBuffer, offset: 0, index: 1)
                encoder.setFragmentBytes(&su, length: MemoryLayout<SurfaceUniforms>.stride, index: 2)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: surfaceVertexCount)
            }
            // The games' lit meshes, their shadows and their glows.
            if !scene3D.draws.isEmpty || glowBuffer != nil {
                var light = LightUniforms()
                let dusk = 1 - nightAmount
                light.lightDirection = SIMD4(simd_normalize(SIMD3<Float>(0.35, 0.8, 0.45)), 0)
                light.lightColor = SIMD4(1.0 * dusk + 0.35 * nightAmount, 0.92 * dusk + 0.4 * nightAmount, 0.85 * dusk + 0.6 * nightAmount, 1)
                light.skyColor = SIMD4(0.45 * dusk + 0.12 * nightAmount, 0.5 * dusk + 0.15 * nightAmount, 0.75 * dusk + 0.3 * nightAmount, 1)
                light.groundColor = SIMD4(0.3 * dusk + 0.08 * nightAmount, 0.15 * dusk + 0.06 * nightAmount, 0.35 * dusk + 0.12 * nightAmount, 1)
                light.time = Float(t2 - launchTime)
                encoder.setFragmentBytes(&light, length: MemoryLayout<LightUniforms>.stride, index: 2)
                encoder.setRenderPipelineState(meshPipeline)
                encoder.setDepthStencilState(depthTestState)
                for draw in scene3D.draws {
                    var instance = draw.instance
                    encoder.setVertexBuffer(draw.mesh.vertices, offset: 0, index: 1)
                    encoder.setVertexBytes(&instance, length: MemoryLayout<MeshInstance>.stride, index: 3)
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: draw.mesh.indexCount, indexType: .uint32, indexBuffer: draw.mesh.indices, indexBufferOffset: 0)
                }
                if !scene3D.shadows.isEmpty, let games {
                    encoder.setRenderPipelineState(meshBlendPipeline)
                    encoder.setDepthStencilState(depthTestNoWriteState)
                    let disc = games.meshes.disc
                    encoder.setVertexBuffer(disc.vertices, offset: 0, index: 1)
                    for (p, radius, strength) in scene3D.shadows {
                        var instance = MeshInstance(model: Scene3D.transform(position: p, scale: SIMD3(radius, 1, radius)), color: SIMD4(0, 0, 0, strength), roughness: 1, metallic: 0, emissive: 0, pattern: 9)
                        encoder.setVertexBytes(&instance, length: MemoryLayout<MeshInstance>.stride, index: 3)
                        encoder.drawIndexedPrimitives(type: .triangle, indexCount: disc.indexCount, indexType: .uint32, indexBuffer: disc.indices, indexBufferOffset: 0)
                    }
                }
                if let glowBuffer {
                    encoder.setRenderPipelineState(glowPipeline)
                    encoder.setDepthStencilState(depthTestNoWriteState)
                    encoder.setVertexBuffer(glowBuffer, offset: 0, index: 1)
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: scene3D.glows.count)
                }
            }
            encoder.setDepthStencilState(depthNoneState)
            if let quadBuffer {
                encoder.setRenderPipelineState(quadPipeline)
                encoder.setVertexBuffer(quadBuffer, offset: 0, index: 1)
                // Raya's line and the status chip (slots 29 and 30) are drawn after the picture, so a
                // photo never covers them (the owner's screenshot, 2026-11-30).
                let topSlots: Set<Int> = [29, 30, 33]
                for (_, texture, tint, slot) in quads where !topSlots.contains(slot) {
                    var tint = tint
                    encoder.setFragmentTexture(texture, index: 0)
                    encoder.setFragmentBytes(&tint, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
                    var rounded = roundedSlots[slot] ?? SIMD4<Float>(0, 0, 0, 0)
                    encoder.setFragmentBytes(&rounded, length: MemoryLayout<SIMD4<Float>>.stride, index: 3)
                    let range = curvedSlots[slot] ?? (slot * 6, 6)
                    encoder.drawPrimitives(type: .triangle, vertexStart: range.start, vertexCount: range.count)
                }
                if let media, media.screen == .viewing, !media.isProjected, mediaTextures.picture != nil || mediaTextures.eyes != nil {
                    encoder.setRenderPipelineState(mediaQuadPipeline)
                    encoder.setFragmentBytes(&mediaUniforms, length: MemoryLayout<MediaUniforms>.stride, index: 1)
                    encoder.setFragmentTexture(mediaTextures.picture ?? mediaTextures.eyes, index: 0)
                    encoder.setFragmentTexture(mediaTextures.eyes ?? eyeTexture, index: 1)
                    var rounded = roundedSlots[7] ?? SIMD4<Float>(0, 0, 0, 0)
                    encoder.setFragmentBytes(&rounded, length: MemoryLayout<SIMD4<Float>>.stride, index: 3)
                    let range = curvedSlots[7] ?? (7 * 6, 6)
                    encoder.drawPrimitives(type: .triangle, vertexStart: range.start, vertexCount: range.count)
                    encoder.setRenderPipelineState(quadPipeline)
                }
                var square = SIMD4<Float>(0, 0, 0, 0)
                encoder.setFragmentBytes(&square, length: MemoryLayout<SIMD4<Float>>.stride, index: 3)
                for (_, texture, tint, slot) in quads where topSlots.contains(slot) {
                    var tint = tint
                    encoder.setFragmentTexture(texture, index: 0)
                    encoder.setFragmentBytes(&tint, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
                    encoder.drawPrimitives(type: .triangle, vertexStart: slot * 6, vertexCount: 6)
                }
            }
            if let overlayBuffer {
                encoder.setRenderPipelineState(overlayPipeline)
                // Placed things hide behind the real room; the hands and the reticle do not (the
                // LiDAR sees the hand itself, which would hide its own skeleton).
                encoder.setDepthStencilState(settings.occlusion && passthroughNow ? depthTestState : depthNoneState)
                encoder.setVertexBuffer(overlayBuffer, offset: 0, index: 1)
                if overlayUnoccludedStart > 0 {
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: overlayUnoccludedStart)
                }
                encoder.setDepthStencilState(depthNoneState)
                // The rest, with each hand's glass and outline drawn through the mask.
                var at = overlayUnoccludedStart
                for range in overlay.maskRanges where range.lowerBound >= at {
                    if range.lowerBound > at { encoder.drawPrimitives(type: .triangle, vertexStart: at, vertexCount: range.lowerBound - at) }
                    encoder.setRenderPipelineState(handMaskPipeline)
                    encoder.setDepthStencilState(handMaskState)
                    encoder.drawPrimitives(type: .triangle, vertexStart: range.lowerBound, vertexCount: range.count)
                    encoder.setRenderPipelineState(overlayPipeline)
                    encoder.setDepthStencilState(depthNoneState)
                    at = range.upperBound
                }
                if overlay.vertices.count > at {
                    encoder.drawPrimitives(type: .triangle, vertexStart: at, vertexCount: overlay.vertices.count - at)
                }
            }
            encoder.endEncoding()
        }

        // Pass 2: the lens warp onto the screen.
        let screenPass = MTLRenderPassDescriptor()
        screenPass.colorAttachments[0].texture = drawable.texture
        screenPass.colorAttachments[0].loadAction = .clear
        screenPass.colorAttachments[0].storeAction = .store
        screenPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: screenPass) {
            if phone {
                encoder.label = "phone view"
                encoder.setRenderPipelineState(blitPipeline)
                var slice: UInt32 = 0
                encoder.setFragmentBytes(&slice, length: MemoryLayout<UInt32>.stride, index: 0)
                encoder.setFragmentTexture(eyeTexture, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            } else {
                encoder.label = "distortion"
                encoder.setRenderPipelineState(distortionPipeline)
                encoder.setVertexBuffer(meshBuffer, offset: 0, index: 0)
                encoder.setFragmentTexture(eyeTexture, index: 0)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint32,
                                              indexBuffer: indexBuffer, indexBufferOffset: 0)
            }
            encoder.endEncoding()
        }

        // A recording of one eye, and the flat copy for a mirrored screen.
        if let recorder, recorder.isRecording {
            recorder.capture(eyeTexture: eyeTexture, commandBuffer: commandBuffer, time: t2)
        }
        if ExternalDisplay.shared.isConnected {
            ExternalDisplay.shared.present(eyeTexture: eyeTexture, eye: castEye, commandBuffer: commandBuffer, device: device, pipeline: blitPipeline)
        }

        let lastGpuMs = self.lastGpuMs
        let inflight = self.inflight
        commandBuffer.addCompletedHandler { buffer in
            lastGpuMs.value = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
            inflight.signal()
        }
        if settings.ultraTestSeconds > 0 && ultraProbe == nil && t2 - launchTime >= Double(settings.ultraTestSeconds) {
            ultraProbe = UltraWideProbe()
            ultraProbe?.start()
        }
        runActions(now: t2)
        if dumpNext && !dumped {
            dumpNext = false
            dumped = true
            dumpEye(0, from: eyeTexture, in: commandBuffer)
            dumpEye(1, from: eyeTexture, in: commandBuffer)
        }
        if let name = shotName {
            shotName = nil
            dumpEye(0, from: eyeTexture, in: commandBuffer, named: name)
        }
        if settings.dumpAfterSeconds > 0 && !dumped && t2 - launchTime >= Double(settings.dumpAfterSeconds) {
            dumped = true
            dumpEye(0, from: eyeTexture, in: commandBuffer)
            dumpEye(1, from: eyeTexture, in: commandBuffer)
        }
        #if !targetEnvironment(simulator)
        // The simulator's drawables report no presented time.
        let presentLagMs = self.presentLagMs
        drawable.addPresentedHandler { presented in
            // presentedTime is 0 when the drawable was dropped unshown.
            if presented.presentedTime > 0 {
                let lag = (presented.presentedTime - targetTimestamp) * 1000
                presentLagMs.value = presentLagMs.value * 0.9 + lag * 0.1
            }
        }
        #endif
        commandBuffer.present(drawable)
        commandBuffer.commit()
        let t3 = CACurrentMediaTime()
        let gpuMs = lastGpuMs.value
        frames.record(timestamp: timestamp,
                      sample: FrameTimingLog.Sample(mainMs: (t3 - t2) * 1000, presentWaitMs: (t2 - t0) * 1000, gpuMs: gpuMs),
                      thermalState: thermal.currentState)

        if let frame, frame.pose.timestamp != lastDrawnFrameTime { lastDrawnFrameTime = frame.pose.timestamp; drawnFrames += 1 }
        if t2 - lastPoseLog >= 5 {
            if settings.passthrough { log(String(format: "[Passthrough] %.1f distinct camera images drawn a second", Double(drawnFrames) / 5)) }
            drawnFrames = 0
            lastPoseLog = t2
            let p = headInWorld.columns.3
            log(String(format: "[Pose] %dDoF: head (%.2f, %.2f, %.2f), predicted %.0f ms ahead of the camera image (display %.0f ms + presented %.1f ms after target + %d ms), camera frame age %.0f ms",
                       source.degreesOfFreedom, p.x, p.y, p.z, horizonMs, (targetTimestamp - timestamp) * 1000, measuredLag, settings.extraPredictionMs,
                       frame.map { (t2 - $0.pose.timestamp) * 1000 } ?? 0))
        }
    }
}

extension Renderer {
    /// A press on a panel's button.
    fileprivate func pressPanel(_ panel: ScenePanel, id: String) {
        guard let browser else { return }
        if let keyboard, panel === keyboard.panel {
            switch keyboard.press(id) {
            case .text(let t): browser.type(t)
            case .key(let k): browser.key(k)
            case .mic: onDictate?()
            case .none: break
            }
            return
        }
        switch id {
        case "new": browser.newTab(private: false, url: nil)
        case "newwindow":
            // The current tab into a window of its own, hung beside the others.
            if let kind = browser.detachCurrent() { launch(kind) }
        case "private": browser.newTab(private: true, url: nil)
        case "back": browser.back()
        case "forward": browser.forward()
        case "reload": browser.reload()
        case "text:-": settings.textScaleLive = max(100, settings.textScaleLive - 20)
        case "text:+": settings.textScaleLive = min(300, settings.textScaleLive + 20)
        case "home": browser.home()
        case "star": browser.toggleBookmark()
        case "size": browser.cycleSize(); layoutPanels()
        case "place": browser.togglePlacing()
        case "keys", "address": browser.toggleKeyboard()
        case "mic": onDictate?()
        case "close": browser.closeTab()
        case "yes": browser.answerPrompt(yes: true)
        case "handsAlways": browser.allowHandsAlways()
        case "handsite": browser.cycleHandAccess()
        case "no": browser.answerPrompt(yes: false)
        case "fullscreen": browser.setFullscreen(nil)
        case "shape": chrome?.shapeMenu = true
        case "shapeback": chrome?.shapeMenu = false
        default:
            if let choice = ScreenShape.choice(id: id) {
                windows?.window(.browser)?.setShape(choice)
                return
            }
            if id.hasPrefix("tab:"), let i = Int(id.dropFirst(4)) { browser.switchTab(i) }
        }
    }

    /// Copies an eye's slice into a readable texture and writes it as a PNG once the GPU is done,
    /// for checking the picture from the Mac (`--ei dump 3`): eye-left.png and eye-right.png.
    fileprivate func dumpEye(_ slice: Int, from eyeTexture: MTLTexture, in commandBuffer: MTLCommandBuffer, named name: String? = nil) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: eyeTexture.width,
                                                         height: eyeTexture.height, mipmapped: false)
        d.storageMode = .shared
        d.usage = .shaderRead
        guard let copy = device.makeTexture(descriptor: d), let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.copy(from: eyeTexture, sourceSlice: slice, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: eyeTexture.width, height: eyeTexture.height, depth: 1),
                  to: copy, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        let copied = copy
        commandBuffer.addCompletedHandler { _ in
            let width = copied.width, height = copied.height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            copied.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            var url = documents.appendingPathComponent(slice == 0 ? "eye-left.png" : "eye-right.png")
            if let name {
                let gallery = documents.appendingPathComponent("gallery", isDirectory: true)
                try? FileManager.default.createDirectory(at: gallery, withIntermediateDirectories: true)
                url = gallery.appendingPathComponent(name + ".png")
            }
            guard let provider = CGDataProvider(data: Data(bytes) as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                log("[Stereo] Eye dump failed")
                return
            }
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
            log("[Stereo] Eye texture written to \(url.lastPathComponent) (\(width)x\(height))")
        }
    }
}

/// A value shared between the frame loop and the GPU's completion handlers.
final class LockedValue<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
