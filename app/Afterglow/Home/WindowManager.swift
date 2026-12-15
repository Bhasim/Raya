import Metal
import simd
import SwiftUI

/// The kinds of window the app opens; each app is one, and several can be open at once.
enum WindowKind: String, CaseIterable, Sendable {
    case home, browser, media, files, games, places, settings, music, gameControls
    /// Browser pages moved out into windows of their own, to sit beside the browser (phone round 12).
    case web2, web3
    /// The windows a browser tab can be moved out into.
    static let pageWindows: [WindowKind] = [.web2, .web3]
    var title: String {
        switch self {
        case .home: return "Raya"
        case .browser: return String(localized: "Browser")
        case .media: return String(localized: "Media")
        case .files: return String(localized: "Files")
        case .games: return String(localized: "Games")
        case .places: return String(localized: "Places")
        case .settings: return String(localized: "Settings")
        case .music: return String(localized: "Music")
        case .gameControls: return String(localized: "Controls")
        case .web2, .web3: return String(localized: "Browser")
        }
    }
    var icon: String {
        switch self {
        case .home: return "✦"
        case .browser: return "🌐"
        case .media: return "🖼"
        case .files: return "📁"
        case .games: return "🎮"
        case .places: return "🌄"
        case .settings: return "⚙"
        case .music: return "🎵"
        case .gameControls: return "🎛"
        case .web2, .web3: return "🌐"
        }
    }
}

/// A window in the scene: a pane for its content, a title bar above with minimize, size and
/// close, and a state. Moved by holding a pinch on its title bar (the window follows the gaze at
/// the distance it was grabbed) or by the bar's move mode, resized with the bar's size buttons.
@MainActor
final class AppWindow {
    let kind: WindowKind
    var pane = BrowserWindow()
    let titleBar: ScenePanel
    var minimized = false
    var moving = false
    /// Held by the hand (a pinch kept still on it): the title bar and a frame glow blue.
    var grabbed = false {
        didSet { if grabbed != oldValue { layoutBar() } }
    }
    /// What the bar says instead of the app's name (a page window shows its site).
    var customTitle: String? {
        didSet { if customTitle != oldValue { layoutBar() } }
    }
    /// While the hand pushes or pulls the window: its distance, shown on the bar instead of the name.
    var depthNote: String? {
        didSet { if depthNote != oldValue { layoutBar() } }
    }
    /// The bar hidden with the app's own controls (the media viewer's hide), out of the gaze too.
    var barHidden = false
    var grabDistance: Float = 1.3
    var sizeIndex = 1
    /// Extra room above the pane for the app's own bar (the browser's tabs and address).
    var barGap: Float = 0.015
    /// The screen's shape (this fork): flat unless the wearer chooses a curve or the cinema.
    private(set) var shape = ScreenShape()
    /// The width the window had before the cinema widened it, given back when it ends.
    private var widthBeforeCinema: Float?

    /// The cinema's span round the head in radians: from its degrees, then from any resize by
    /// hand, so it keeps its look when pushed further or pulled nearer (owner, 2026-12-15).
    private var cinemaAngle: Float = 0
    /// The width the shape last set, to tell a resize by hand from its own.
    private var shapedWidth: Float?

    func setShape(_ choice: ScreenShapeChoice) {
        let wasCinema = shape.cinema > 0
        let degreesBefore = shape.cinema
        shape.apply(choice)
        if !wasCinema && shape.cinema > 0 { widthBeforeCinema = pane.widthMeters }
        if shape.cinema > 0 && shape.cinema != degreesBefore {
            cinemaAngle = Float(shape.cinema) * .pi / 180
            shapedWidth = nil
        }
        if wasCinema && shape.cinema == 0 {
            pane.widthMeters = widthBeforeCinema ?? Self.widths[sizeIndex]
            widthBeforeCinema = nil
        }
        applyShape()
        log("[Windows] \(kind.rawValue) screen: curve \(shape.curve), cinema \(shape.cinema)")
    }

    /// The pane bent for its shape at the distance it hangs, and widened for the cinema.
    func applyShape() {
        if shape.cinema > 0 {
            let r = max(grabDistance, 0.8)
            // A resize by hand, the size button or Raya since the last frame: the new span is kept.
            if let shaped = shapedWidth, abs(pane.widthMeters - shaped) > 1e-4 {
                cinemaAngle = min(max(pane.widthMeters / r, Self.cinemaAngles.lowerBound), Self.cinemaAngles.upperBound)
            }
            if cinemaAngle <= 0 { cinemaAngle = Float(shape.cinema) * .pi / 180 }
            pane.widthMeters = cinemaAngle * r
            shapedWidth = pane.widthMeters
        } else {
            shapedWidth = nil
        }
        pane.bend = shape.bend(distance: grabDistance)
    }

    /// How far a cinema may be resized by hand: 40 to 200 degrees round the head.
    static let cinemaAngles: ClosedRange<Float> = (40 * .pi / 180)...(200 * .pi / 180)

    /// The size button or Raya in the cinema: 20 degrees more or less, within its range.
    func stepCinema(larger: Bool) {
        let step: Float = 20 * .pi / 180
        var angle = cinemaAngle + (larger ? step : -step)
        if angle > Self.cinemaAngles.upperBound + 1e-3 { angle = Float(ScreenShape.cinemaDegrees.first!) * .pi / 180 }
        angle = min(max(angle, Self.cinemaAngles.lowerBound), Self.cinemaAngles.upperBound)
        pane.widthMeters = angle * max(grabDistance, 0.8)
        log("[Windows] \(kind.rawValue) cinema \(Int((angle * 180 / .pi).rounded())) degrees")
    }
    static let widths: [Float] = [1.3, 1.8, 2.4, 3.2]
    /// A window opens this far from the head, at its usual size, so it looks small (owner,
    /// 2026-12-06: enlarged it filled the view). A window moved nearer by hand keeps that place.
    static let openDistance: Float = 3.0
    static let openScale: Float = 1.0

    init(kind: WindowKind, device: MTLDevice, aspect: Float) {
        self.kind = kind
        titleBar = ScenePanel(device: device, pixelWidth: 1600, pixelHeight: 150)
        pane.aspect = aspect
        pane.widthMeters = Self.widths[sizeIndex]
        layoutBar()
    }

    func layoutBar() {
        var b: [ScenePanel.Button] = []
        // Traffic lights at the top left (close, minimize, size), the name as a grab handle, move.
        b.append(.init(id: "close", rect: CGRect(x: 0.02, y: 0.03, width: 0.08, height: 0.70), label: String(localized: "Close"), icon: "xmark", style: .round, light: 1))
        b.append(.init(id: "minimize", rect: CGRect(x: 0.105, y: 0.03, width: 0.08, height: 0.70), label: String(localized: "Minimize"), icon: "minus", style: .round, light: 2))
        b.append(.init(id: "larger", rect: CGRect(x: 0.19, y: 0.03, width: 0.08, height: 0.70), label: String(localized: "Size"), icon: "arrow.up.left.and.arrow.down.right", style: .round, light: 3))
        b.append(.init(id: "title", rect: CGRect(x: 0.29, y: 0.03, width: 0.58, height: 0.72), label: depthNote ?? customTitle ?? kind.title, wide: true, icon: depthNote == nil ? "line.3.horizontal" : "arrow.up.and.down", style: .pill, accent: moving || depthNote != nil))
        b.append(.init(id: "move", rect: CGRect(x: 0.89, y: 0.03, width: 0.095, height: 0.72), label: String(localized: "Move"), icon: moving ? "mappin.and.ellipse" : "arrow.up.and.down.and.arrow.left.and.right", style: .round, accent: moving))
        titleBar.set(buttons: b, version: "bar|\(kind.rawValue)|\(moving)|\(grabbed)|\(sizeIndex)|\(customTitle ?? "")|\(depthNote ?? "")")
    }

    /// The bar sits above the pane, the same width.
    func placeBar() {
        titleBar.pane.widthMeters = pane.widthMeters
        titleBar.pane.right = pane.right
        titleBar.pane.up = pane.up
        titleBar.pane.centre = pane.centre + pane.up * (pane.heightMeters / 2 + titleBar.pane.heightMeters / 2 + barGap)
    }

    /// The owner's mark on every window's bar (this fork), small, inside the title's pill.
    static let registeredTo = "Registered to Baha Alden"

    func render() {
        // The mark sits in the middle of the bar's bottom edge, under the buttons.
        titleBar.render(ZStack(alignment: .bottom) {
            ButtonsView(size: CGSize(width: 1600, height: 150), buttons: titleBar.buttons, hovered: titleBar.hovered, title: nil, titleHighlight: false)
            Text(verbatim: Self.registeredTo)
                .font(.system(size: 27, weight: .medium, design: PanelStyle.font))
                .foregroundStyle(PanelStyle.dim).legible()
                .lineLimit(1)
                .padding(.bottom, 7)
        })
    }
}

/// The windows and the dock: which are open, where they hang, which has the gaze, the moves
/// and resizes, and the minimized ones as chips on the dock. New windows open to the right of
/// the last, in an arc round the user.
@MainActor
final class WindowManager {
    private(set) var windows: [AppWindow] = []
    private let device: MTLDevice
    private var dragging: AppWindow?
    private var dragStart: Double = 0
    /// When a pinch was last seen during a drag: the camera loses a pinching hand for a moment
    /// now and then, which dropped the window mid-move (second phone round, 2026-11-30).
    private var lastHeld: Double = 0
    var onClose: ((WindowKind) -> Void)?
    var onFocus: ((WindowKind) -> Void)?

    init(device: MTLDevice) { self.device = device }

    static let lift: Float = 0.04
    func window(_ kind: WindowKind) -> AppWindow? { windows.first { $0.kind == kind } }

    /// Opens a window (or brings it back from the dock), hung ahead of the head or beside the
    /// last window.
    @discardableResult
    func open(_ kind: WindowKind, head: simd_float4x4, aspect: Float, width: Float? = nil, headroom: Float = 0) -> AppWindow {
        if let existing = window(kind) {
            existing.minimized = false
            return existing
        }
        let w = AppWindow(kind: kind, device: device, aspect: aspect)
        w.pane.widthMeters = (width ?? w.pane.widthMeters) * AppWindow.openScale
        let open = windows.filter { !$0.minimized }
        w.pane.place(ahead: head, distance: AppWindow.openDistance)
        w.grabDistance = AppWindow.openDistance
        // A little above the eyes, with the bar over it and what hangs under it both in view: the
        // lenses show about 58 degrees up and down, and 12 cm cut the bar off (owner, 2026-11-08).
        let lift = Self.lift - headroom / 2
        w.pane.centre.y += lift
        if !open.isEmpty {
            // Round the user: the nearest free arc, ahead first, then alternately right and left,
            // where "free" means no open window's arc (its width at its distance, plus a gap)
            // overlaps the new one's. Windows never open through one another.
            let position = head.columns.3.xyz
            let f = -head.columns.2.xyz
            let aheadYaw = atan2(f.x, -f.z)
            let distance = AppWindow.openDistance
            let halfArc = { (width: Float, d: Float) -> Float in atan(width / 2 / max(d, 0.3)) }
            let mine = halfArc(w.pane.widthMeters, distance) + 0.06
            func free(_ yaw: Float) -> Bool {
                for o in open {
                    let to = o.pane.centre - position
                    let oYaw = atan2(to.x, -to.z)
                    let oArc = halfArc(o.pane.widthMeters, simd_length(SIMD3(to.x, 0, to.z)))
                    var d = yaw - oYaw
                    d = atan2(sin(d), cos(d))
                    if abs(d) < mine + oArc { return false }
                }
                return true
            }
            var yaw = aheadYaw
            var found = free(yaw)
            var stepIndex = 1
            while !found && stepIndex < 24 {
                let offset = Float((stepIndex + 1) / 2) * 0.35 * (stepIndex % 2 == 1 ? 1 : -1)
                yaw = aheadYaw + offset
                found = free(yaw)
                stepIndex += 1
            }
            let forward = SIMD3(sin(yaw), 0, -cos(yaw))
            w.pane.centre = position + forward * distance + SIMD3(0, lift, 0)
            w.pane.right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
            w.pane.up = SIMD3(0, 1, 0)
        }
        w.placeBar()
        windows.append(w)
        log("[Windows] Opened \(kind.rawValue) (\(windows.count) windows)")
        return w
    }

    /// Hangs every open window again in an arc round where the head looks now, in the order they
    /// were in, left to right. A switch between 6DoF and 3DoF (or a fresh world-tracking start)
    /// changes the tracker's frame, which left windows sideways or behind (owner, 2026-11-08).
    func rearrange(head: simd_float4x4) {
        let open = visible
        guard !open.isEmpty else { return }
        // Their order: by the way each faces, round the circular mean.
        let yaws = open.map { w -> Float in let d = -w.pane.normal; return atan2(d.x, -d.z) }
        let meanX = yaws.reduce(0) { $0 + sin($1) }, meanZ = yaws.reduce(0) { $0 + cos($1) }
        let mean = atan2(meanX, meanZ)
        let order = open.indices.sorted { a, b in
            atan2(sin(yaws[a] - mean), cos(yaws[a] - mean)) < atan2(sin(yaws[b] - mean), cos(yaws[b] - mean))
        }
        let position = head.columns.3.xyz
        let f = -head.columns.2.xyz
        let aheadYaw = atan2(f.x, -f.z)
        // Each window keeps the distance it was opened or grabbed at (not measured from where it is
        // now: a changed tracker frame is why this runs), so a window the wearer brought close
        // stays close and the others stay far.
        let distances = open.map { min(max($0.grabDistance, GrabGesture.minDistance), GrabGesture.maxDistance) }
        let gap: Float = 0.06
        let arcs = order.map { atan(open[$0].pane.widthMeters / 2 / distances[$0]) }
        let total = arcs.reduce(0) { $0 + 2 * $1 } + gap * Float(max(order.count - 1, 0))
        var yaw = aheadYaw - total / 2
        for (k, i) in order.enumerated() {
            let w = open[i]
            yaw += arcs[k]
            let forward = SIMD3(sin(yaw), 0, -cos(yaw))
            let lift: Float = w.kind == .gameControls ? -0.3 : Self.lift - w.barGap / 2
            w.pane.centre = position + forward * distances[i] + SIMD3(0, lift, 0)
            w.pane.right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
            w.pane.up = SIMD3(0, 1, 0)
            w.moving = false
            w.placeBar()
            yaw += arcs[k] + gap
        }
        dragging = nil
        log("[Windows] Rearranged \(open.count) windows round the view")
    }

    func close(_ kind: WindowKind) {
        windows.removeAll { $0.kind == kind }
        onClose?(kind)
        log("[Windows] Closed \(kind.rawValue)")
    }

    /// A title-bar drag is in progress.
    var isDragging: Bool { dragging != nil }

    /// Ends a title-bar drag: a two-hand zoom or a corner resize takes the window instead.
    func cancelDrag() { dragging = nil }

    func minimize(_ kind: WindowKind) {
        window(kind)?.minimized = true
    }

    var visible: [AppWindow] { windows.filter { !$0.minimized } }
    var minimized: [AppWindow] { windows.filter { $0.minimized } }

    /// A press on a title bar's button.
    func press(_ w: AppWindow, id: String) {
        switch id {
        case "close": close(w.kind)
        case "minimize": w.minimized = true
        case "larger" where w.shape.cinema > 0: w.stepCinema(larger: true)
        case "larger": w.sizeIndex = (w.sizeIndex + 1) % AppWindow.widths.count; w.pane.widthMeters = AppWindow.widths[w.sizeIndex]
        case "move": w.moving.toggle()
        default: break
        }
        w.layoutBar()
        w.placeBar()
    }

    /// Per frame: the gaze over the title bars, holds that drag a window, move mode. Returns the
    /// window whose bar the gaze is on, and whether the select was consumed.
    func frame(head: simd_float4x4, select: Bool, pinchHeld: Bool, time: Double) -> (hovered: AppWindow?, consumed: Bool) {
        let origin = head.columns.3.xyz
        let forward = -head.columns.2.xyz
        var consumed = false
        var hovered: AppWindow?
        for w in visible {
            w.applyShape()
            w.placeBar()
            if !w.barHidden, let hit = w.titleBar.pane.hit(origin: origin, direction: forward) {
                _ = w.titleBar.hover(hit.uv)
                hovered = w
                onFocus?(w.kind)
                if select, let id = w.titleBar.hovered {
                    if id == "title" {
                        // A select on the title starts a drag that lasts while the pinch is held.
                        dragging = w
                        dragStart = time
                        lastHeld = time
                        w.grabDistance = simd_length(w.pane.centre - origin)
                    } else {
                        press(w, id: id)
                    }
                    consumed = true
                }
            } else {
                _ = w.titleBar.hover(nil)
            }
            if w.moving {
                w.pane.place(ahead: head, distance: w.grabDistance)
                w.placeBar()
                if select && hovered !== w { w.moving = false; w.layoutBar(); consumed = true }
            }
            w.render()
        }
        if let d = dragging {
            if pinchHeld { lastHeld = time }
            if time - lastHeld < 0.5 || time - dragStart < 0.25 {
                d.pane.place(ahead: head, distance: d.grabDistance)
                d.placeBar()
            } else {
                dragging = nil
            }
        }
        return (hovered, consumed)
    }
}

/// The Home menu: the apps as tiles, the open windows, a lock button, and (this fork) a row of
/// websites that open as browser tabs.
@MainActor
final class HomeMenu {
    let panel: ScenePanel
    var onLaunch: ((WindowKind) -> Void)?
    var onLock: (() -> Void)?
    var onSite: ((RayaSite) -> Void)?
    var onAssistant: ((RayaAssistant) -> Void)?
    private var openKinds: [WindowKind] = []

    init(device: MTLDevice) {
        panel = ScenePanel(device: device, pixelWidth: 1600, pixelHeight: 900)
        layout(open: [])
    }

    func layout(open: [WindowKind]) {
        openKinds = open
        var b: [ScenePanel.Button] = []
        let apps: [(WindowKind, String)] = [(.browser, "safari.fill"), (.media, "photo.on.rectangle.angled"), (.files, "folder.fill"), (.games, "gamecontroller.fill"),
                                            (.places, "mountain.2.fill"), (.music, "music.note"), (.settings, "gearshape.fill")]
        // Five across, three rows: the apps, then Lock, then the sites.
        let width: CGFloat = 0.188, step: CGFloat = 0.1925, x0: CGFloat = 0.02
        let height: CGFloat = 0.30, rowStep: CGFloat = 0.32, y0: CGFloat = 0.035
        func rect(_ i: Int) -> CGRect {
            CGRect(x: x0 + CGFloat(i % 5) * step, y: y0 + CGFloat(i / 5) * rowStep, width: width, height: height)
        }
        for (i, (app, icon)) in apps.enumerated() {
            b.append(.init(id: "app:\(app.rawValue)", rect: rect(i), label: app.title, wide: true, icon: icon, style: .tile, accent: open.contains(app)))
        }
        b.append(.init(id: "lock", rect: rect(apps.count), label: String(localized: "Lock"), wide: true, icon: "lock.fill", style: .tile))
        // The phone's voice assistants, after Lock: their own voice conversation, through a Shortcut.
        for (j, assistant) in RayaAssistant.allCases.enumerated() {
            b.append(.init(id: "assistant:\(assistant.rawValue)", rect: rect(apps.count + 1 + j), label: assistant.name, wide: true, icon: assistant.symbol, style: .tile))
        }
        for (j, site) in RayaSite.allCases.enumerated() {
            b.append(.init(id: "site:\(site.rawValue)", rect: rect(10 + j), label: site.name, wide: true, icon: site.symbol, style: .tile))
        }
        panel.set(buttons: b, version: "home|\(open.map(\.rawValue).joined())")
    }

    func press(_ id: String) -> Bool {
        if id.hasPrefix("app:"), let kind = WindowKind(rawValue: String(id.dropFirst(4))) { onLaunch?(kind); return true }
        if id.hasPrefix("site:"), let site = RayaSite(rawValue: String(id.dropFirst(5))) { onSite?(site); return true }
        if id.hasPrefix("assistant:"), let assistant = RayaAssistant(rawValue: String(id.dropFirst(10))) { onAssistant?(assistant); return true }
        if id == "lock" { onLock?(); return true }
        return id == "close"
    }

    func render() {
        panel.render(ButtonsView(size: CGSize(width: 1600, height: 900), buttons: panel.buttons, hovered: panel.hovered, title: nil, titleHighlight: true))
    }
}
