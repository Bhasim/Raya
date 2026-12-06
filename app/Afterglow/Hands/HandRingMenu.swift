import SwiftUI
import Metal
import simd

/// The hand's ring menu (the owner's idea, phone round 13): an open palm held up for half a second
/// opens a ring of the apps, sites and assistants round the hand; pointing at one icon with the
/// index finger alone (the other fingers folded) and holding it for a second opens it. A fist held
/// for half a second, or the hand gone for a second and a half, closes the ring. The ring hangs at
/// the knuckles, facing the head, and follows the hand smoothly. Logs [HandMenu].
@MainActor
final class HandRingMenu {
    enum Choice: Equatable {
        case app(WindowKind), site(RayaSite), assistant(RayaAssistant), lock
    }

    struct Item {
        let choice: Choice
        let name: String
        let symbol: String
        /// 0 apps, 1 system, 2 sites, 3 assistants: the icon's colour.
        let group: Int
    }

    static let items: [Item] = [
        Item(choice: .app(.browser), name: WindowKind.browser.title, symbol: "safari.fill", group: 0),
        Item(choice: .app(.media), name: WindowKind.media.title, symbol: "photo.on.rectangle.angled", group: 0),
        Item(choice: .app(.files), name: WindowKind.files.title, symbol: "folder.fill", group: 0),
        Item(choice: .app(.games), name: WindowKind.games.title, symbol: "gamecontroller.fill", group: 0),
        Item(choice: .app(.places), name: WindowKind.places.title, symbol: "mountain.2.fill", group: 0),
        Item(choice: .app(.music), name: WindowKind.music.title, symbol: "music.note", group: 0),
        Item(choice: .app(.settings), name: WindowKind.settings.title, symbol: "gearshape.fill", group: 1),
        Item(choice: .lock, name: String(localized: "Lock"), symbol: "lock.fill", group: 1),
        Item(choice: .site(.youtube), name: RayaSite.youtube.name, symbol: RayaSite.youtube.symbol, group: 2),
        Item(choice: .site(.instagram), name: RayaSite.instagram.name, symbol: RayaSite.instagram.symbol, group: 2),
        Item(choice: .site(.whatsapp), name: RayaSite.whatsapp.name, symbol: RayaSite.whatsapp.symbol, group: 2),
        Item(choice: .site(.tiktok), name: RayaSite.tiktok.name, symbol: RayaSite.tiktok.symbol, group: 2),
        Item(choice: .assistant(.chatgpt), name: RayaAssistant.chatgpt.name, symbol: RayaAssistant.chatgpt.symbol, group: 3),
        Item(choice: .assistant(.gemini), name: RayaAssistant.gemini.name, symbol: RayaAssistant.gemini.symbol, group: 3),
    ]

    /// How long an open palm is held before the ring opens, and a finger on an icon before it opens.
    static let openHold: Double = 0.3
    static let dwellSeconds: Double = 1.2
    /// The ring's radius and an icon's size, as shares of the panel's width.
    static let ringShare: Float = 0.34
    static let iconShare: Float = 0.12
    /// The panel's width in metres at 35 cm from the head (it grows and shrinks with the distance).
    static let baseWidth: Float = 0.40

    let panel: ScenePanel
    private(set) var isOpen = false
    /// What the owner's finger is on, and how far through the second.
    private(set) var selected: Int?
    private(set) var progress: Double = 0
    /// How far open the ring is, 0...1: it blooms open over 0.45 s and folds shut over 0.25 s.
    private(set) var bloom: Double = 0
    var isShown: Bool { bloom > 0.001 }
    /// The icon just chosen, kept large with a ripple while the ring folds shut.
    private var flash: Int?
    private var flashAt: Double = 0
    var onChoose: ((Choice) -> Void)?

    private var anchor = SIMD3<Float>.zero
    private var knuckles = SIMD3<Float>.zero
    private var lastTime: Double = 0
    private var openSince: Double?
    private var lostSince: Double?
    private var fistSince: Double?
    private var poseLostAt: Double?
    private var dwellStart: Double = 0
    private var cooldownUntil: Double = 0

    init(device: MTLDevice) {
        panel = ScenePanel(device: device, pixelWidth: 1024, pixelHeight: 1024)
        panel.pane.widthMeters = Self.baseWidth
    }

    // MARK: Poses

    /// How far a finger is out: its tip's distance from the wrist over its knuckle's. About 1.7-2.0
    /// straight, 1.0-1.2 folded.
    private static func reach(_ j: [SIMD3<Float>], tip: Int, knuckle: Int) -> Float {
        let base = simd_distance(j[knuckle], j[0])
        guard base > 1e-4 else { return 0 }
        return simd_distance(j[tip], j[0]) / base
    }

    private static func reaches(_ hand: TrackedHandState) -> (index: Float, middle: Float, ring: Float, little: Float)? {
        let j = hand.joints
        guard j.count == HandGeometry.jointCount else { return nil }
        return (reach(j, tip: 8, knuckle: 5), reach(j, tip: 12, knuckle: 9), reach(j, tip: 16, knuckle: 13), reach(j, tip: 20, knuckle: 17))
    }

    /// A real open palm facing the camera: all four fingers and the thumb out, the palm seen
    /// face-on (its width a good share of its length, its plane turned to the head), the fingers of
    /// a believable length. Three or four fingers, a hand edge-on or a hand pointing do not count.
    private static func isOpenPalm(_ hand: TrackedHandState, head: SIMD3<Float>) -> Bool {
        guard let r = reaches(hand) else { return false }
        let fingers = [r.index, r.middle, r.ring, r.little]
        guard fingers.min()! > 1.65, fingers.max()! < 2.8 else { return false }
        let j = hand.joints
        let length = simd_distance(j[9], j[0])
        guard length > 1e-4 else { return false }
        // The thumb stretched away from the palm.
        guard simd_distance(j[4], j[5]) > length * 0.55 else { return false }
        // The palm face-on: its width across the knuckles against its length.
        let width = simd_distance(j[5], j[17])
        guard width > length * 0.5, width < length * 1.2 else { return false }
        // The palm's plane turned to the head.
        let n = simd_cross(j[5] - j[0], j[17] - j[0])
        let nl = simd_length(n)
        let toHead = head - (j[0] + j[5] + j[17]) / 3
        let tl = simd_length(toHead)
        guard nl > 1e-6, tl > 1e-3 else { return false }
        return abs(simd_dot(n / nl, toHead / tl)) > 0.7
    }

    private static func isFist(_ hand: TrackedHandState) -> Bool {
        guard let r = reaches(hand) else { return false }
        return max(r.index, r.middle, r.ring, r.little) < 1.3
    }

    /// The index finger out, the other three folded.
    private static func isPointing(_ hand: TrackedHandState) -> Bool {
        guard let r = reaches(hand) else { return false }
        return r.index > 1.6 && max(r.middle, r.ring, r.little) < 1.4
    }

    private static func knuckleCentre(_ hand: TrackedHandState) -> SIMD3<Float> {
        let j = hand.joints
        return (j[5] + j[9] + j[13] + j[17]) / 4
    }

    // MARK: Per frame

    /// `allowed` is false while something else has the hands (a lock, a WebXR session, a grab).
    func update(hands: [TrackedHandState], head: SIMD3<Float>, time: Double, allowed: Bool) {
        let dt = Float(min(max(time - lastTime, 0), 0.1))
        lastTime = time
        bloom = isOpen ? min(1, bloom + Double(dt) / 0.45) : max(0, bloom - Double(dt) / 0.25)
        if !isShown { flash = nil }
        guard allowed else { if isOpen { close(why: "something else has the hands", time: time) }; openSince = nil; return }
        if !isOpen {
            guard time >= cooldownUntil else { openSince = nil; return }
            if let hand = hands.first(where: { Self.isOpenPalm($0, head: head) && !$0.pinched }) {
                if openSince == nil { openSince = time }
                if let since = openSince, time - since >= Self.openHold {
                    isOpen = true
                    openSince = nil
                    lostSince = nil
                    fistSince = nil
                    selected = nil
                    flash = nil
                    poseLostAt = nil
                    knuckles = Self.knuckleCentre(hand)
                    anchor = knuckles
                    log("[HandMenu] Opened")
                }
            } else {
                openSince = nil
            }
            return
        }
        // Open: the hand nearest the ring is its owner.
        let owner = hands.filter { simd_distance(Self.knuckleCentre($0), anchor) < 0.2 }
            .min { simd_distance(Self.knuckleCentre($0), anchor) < simd_distance(Self.knuckleCentre($1), anchor) }
        guard let hand = owner else {
            if lostSince == nil { lostSince = time }
            selected = nil
            if let lost = lostSince, time - lost > 1.5 { close(why: "the hand left", time: time) }
            return
        }
        lostSince = nil
        knuckles = Self.knuckleCentre(hand)
        anchor += (knuckles - anchor) * min(1, dt * 9)
        place(head: head)

        if Self.isFist(hand) {
            if fistSince == nil { fistSince = time }
            if let since = fistSince, time - since > 0.2 { close(why: "a fist", time: time); return }
        } else {
            fistSince = nil
        }

        // Pointing: the finger's direction across the ring picks the icon.
        var sector: Int?
        if Self.isPointing(hand) {
            let v = hand.joints[8] - knuckles
            let x = simd_dot(v, panel.pane.right), y = simd_dot(v, panel.pane.up)
            if hypot(x, y) > 0.04 {
                sector = pick(angle: atan2(y, x))
                poseLostAt = nil
            }
        }
        if sector == nil, selected != nil {
            // A frame or two of a lost pose keeps the choice, so a flicker does not restart the second.
            if poseLostAt == nil { poseLostAt = time }
            if let lost = poseLostAt, time - lost < 0.25 { sector = selected }
        }
        if sector != selected {
            selected = sector
            dwellStart = time
            if let sector { log("[HandMenu] Pointing at \(Self.items[sector].name)") }
        }
        if selected != nil {
            progress = min(1, (time - dwellStart) / Self.dwellSeconds)
            if progress >= 1, let chosen = selected {
                let item = Self.items[chosen]
                log("[HandMenu] Chose \(item.name)")
                flash = chosen
                flashAt = time
                close(why: "chosen", time: time)
                onChoose?(item.choice)
            }
        } else {
            progress = 0
        }
    }

    /// The icon a finger pointing at `angle` (0 right, counter-clockwise) is on: the nearest, held
    /// until the finger is clearly nearer another.
    private func pick(angle: Float) -> Int {
        let n = Self.items.count
        let step = 2 * Float.pi / Float(n)
        func difference(_ i: Int) -> Float {
            let d = (Float.pi / 2 - Float(i) * step) - angle
            return abs(atan2(sin(d), cos(d)))
        }
        if let current = selected, difference(current) < step * 0.62 { return current }
        let raw = Int(((Float.pi / 2 - angle) / step).rounded())
        return ((raw % n) + n) % n
    }

    private func close(why: String, time: Double) {
        guard isOpen else { return }
        isOpen = false
        selected = nil
        progress = 0
        cooldownUntil = time + 0.8
        log("[HandMenu] Closed (\(why))")
    }

    // MARK: Place and draw

    private func place(head: SIMD3<Float>) {
        let f = GrabGesture.facing(centre: anchor, head: head)
        panel.pane.centre = anchor
        panel.pane.right = f.right
        panel.pane.up = f.up
        let distance = simd_distance(anchor, head)
        panel.pane.widthMeters = Self.baseWidth * min(max(distance / 0.35, 0.7), 1.4)
    }

    /// Where an icon is in the world, for the line from the hand to it.
    private func iconPosition(_ i: Int) -> SIMD3<Float> {
        let step = 2 * Float.pi / Float(Self.items.count)
        let a = Float.pi / 2 - Float(i) * step
        let r = panel.pane.widthMeters * Self.ringShare
        return anchor + panel.pane.right * (r * cos(a)) + panel.pane.up * (r * sin(a))
    }

    /// The ring's picture, redrawn when the choice, the bloom or the ripple moves a step.
    func render() {
        guard isShown else { return }
        let focus = selected ?? flash
        let grow = selected != nil ? progress : (flash != nil ? 1 : 0)
        let ripple = flash != nil ? min(1, max(0, (lastTime - flashAt) / 0.8)) : -1
        let bloomStep = Int(bloom * 20), growStep = Int(grow * 20), rippleStep = Int(ripple * 20)
        panel.set(buttons: [], version: "ring|\(focus ?? -1)|\(bloomStep)|\(growStep)|\(rippleStep)")
        panel.render(HandRingView(focus: focus, bloom: Double(bloomStep) / 20, grow: Double(growStep) / 20, ripple: ripple < 0 ? nil : Double(rippleStep) / 20))
    }

    /// The line from the knuckles to the icon the finger is on.
    func drawRay(into overlay: inout HandOverlay, eye: SIMD3<Float>) {
        guard isOpen, let selected else { return }
        overlay.addSoftBone(knuckles, iconPosition(selected), width: 0.003, eye: eye, color: SIMD4(1, 1, 1, 0.4))
    }
}

/// The ring: the icons evenly round a circle in the windows' grey glass, no band behind them. They
/// bloom open from the centre one after another, turning a little as they go; the one under the
/// finger swells and darkens like a drop of water landing on it, and a ripple spreads from it when
/// it is chosen. Its name sits inside the ring.
struct HandRingView: View {
    let focus: Int?
    let bloom: Double
    let grow: Double
    let ripple: Double?

    private static func ease(_ t: Double) -> Double { 1 - pow(1 - min(max(t, 0), 1), 3) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size.width
            let r = size * CGFloat(HandRingMenu.ringShare)
            let d = size * CGFloat(HandRingMenu.iconShare)
            let n = HandRingMenu.items.count
            ZStack {
                ForEach(0..<n, id: \.self) { i in
                    let l = min(max(bloom * 1.6 - Double(i) * 0.045, 0), 1)
                    let reach = Self.ease(l)
                    let turn = -(1 - reach) * 0.9
                    let a = -Double.pi / 2 + Double(i) * 2 * Double.pi / Double(n) + turn
                    let item = HandRingMenu.items[i]
                    let on = focus == i
                    let swell = on ? Self.ease(grow) : 0
                    let shape = 0.3 + 0.7 * reach
                    ZStack {
                        Circle().fill(LinearGradient(colors: [PanelStyle.glassTop, PanelStyle.glassBottom], startPoint: .top, endPoint: .bottom))
                        Circle().fill(Color.black.opacity(0.28 * swell))
                        Circle().strokeBorder(Color.white.opacity(0.30 + 0.5 * swell), lineWidth: 3 + 2 * swell)
                        Image(systemName: item.symbol)
                            .font(.system(size: d * 0.44, weight: .semibold))
                            .foregroundStyle(Color.white)
                        if on, let ripple, ripple > 0, ripple < 1 {
                            Circle()
                                .stroke(Color.white.opacity(0.55 * (1 - ripple)), lineWidth: 5)
                                .scaleEffect(1.4 * (1 + 0.7 * Self.ease(ripple)))
                        }
                    }
                    .frame(width: d, height: d)
                    .scaleEffect((on ? 1 + 0.4 * swell : 1) * shape)
                    .opacity(min(1, l * 3))
                    .shadow(color: .black.opacity(0.35 * swell), radius: 10 * swell, y: 4 * swell)
                    .zIndex(on ? 2 : 1)
                    .position(x: size / 2 + r * CGFloat(reach * cos(a)), y: size / 2 + r * CGFloat(reach * sin(a)))
                }
                if let s = focus, bloom >= 1 {
                    let a = -Double.pi / 2 + Double(s) * 2 * Double.pi / Double(n)
                    Text(verbatim: HandRingMenu.items[s].name)
                        .font(.system(size: size * 0.045, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22).padding(.vertical, 8)
                        .background(Capsule().fill(Color.black.opacity(0.62)))
                        .position(x: size / 2 + (r - d * 1.05) * CGFloat(cos(a)), y: size / 2 + (r - d * 1.05) * CGFloat(sin(a)))
                }
            }
        }
    }
}
