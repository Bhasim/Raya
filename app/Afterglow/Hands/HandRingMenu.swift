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
    static let openHold: Double = 0.5
    static let dwellSeconds: Double = 1.0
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

    private static func isOpenPalm(_ hand: TrackedHandState) -> Bool {
        guard let r = reaches(hand) else { return false }
        return min(r.index, r.middle, r.ring, r.little) > 1.55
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
        guard allowed else { if isOpen { close(why: "something else has the hands", time: time) }; openSince = nil; return }
        if !isOpen {
            guard time >= cooldownUntil else { openSince = nil; return }
            if let hand = hands.first(where: { Self.isOpenPalm($0) && !$0.pinched }) {
                if openSince == nil { openSince = time }
                if let since = openSince, time - since >= Self.openHold {
                    isOpen = true
                    openSince = nil
                    lostSince = nil
                    fistSince = nil
                    selected = nil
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
            if let since = fistSince, time - since > 0.5 { close(why: "a fist", time: time); return }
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
        cooldownUntil = time + 1.5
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

    /// The ring's picture, redrawn when the choice or the second's step changes.
    func render() {
        guard isOpen else { return }
        let step = Int(progress * 12)
        panel.set(buttons: [], version: "ring|\(selected ?? -1)|\(step)")
        panel.render(HandRingView(selected: selected, progress: Double(step) / 12))
    }

    /// The line from the knuckles to the icon the finger is on.
    func drawRay(into overlay: inout HandOverlay, eye: SIMD3<Float>) {
        guard isOpen, let selected else { return }
        overlay.addSoftBone(knuckles, iconPosition(selected), width: 0.003, eye: eye, color: SIMD4(0.6, 0.97, 1.0, 0.7))
    }
}

/// The ring: the icons evenly round a circle, coloured by group, the one under the finger larger
/// with its name inside the ring and an arc filling round it over the second.
struct HandRingView: View {
    let selected: Int?
    let progress: Double

    private static let palette: [(fill: Color, border: Color, icon: Color)] = [
        (Color(red: 0.03, green: 0.31, blue: 0.25), Color(red: 0.11, green: 0.62, blue: 0.46), Color(red: 0.62, green: 0.88, blue: 0.80)),
        (Color(red: 0.27, green: 0.27, blue: 0.25), Color(red: 0.53, green: 0.53, blue: 0.50), Color(red: 0.83, green: 0.82, blue: 0.78)),
        (Color(red: 0.44, green: 0.17, blue: 0.07), Color(red: 0.85, green: 0.35, blue: 0.19), Color(red: 0.96, green: 0.77, blue: 0.70)),
        (Color(red: 0.24, green: 0.20, blue: 0.54), Color(red: 0.50, green: 0.47, blue: 0.87), Color(red: 0.81, green: 0.80, blue: 0.96)),
    ]

    var body: some View {
        GeometryReader { geo in
            let size = geo.size.width
            let r = size * CGFloat(HandRingMenu.ringShare)
            let d = size * CGFloat(HandRingMenu.iconShare)
            let n = HandRingMenu.items.count
            ZStack {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 3).frame(width: r * 2, height: r * 2).position(x: size / 2, y: size / 2)
                ForEach(0..<n, id: \.self) { i in
                    let a = -Double.pi / 2 + Double(i) * 2 * Double.pi / Double(n)
                    let item = HandRingMenu.items[i]
                    let colours = Self.palette[item.group]
                    let on = selected == i
                    ZStack {
                        Circle().fill(colours.fill.opacity(0.92))
                        Circle().strokeBorder(on ? Color.white : colours.border, lineWidth: on ? 6 : 4)
                        Image(systemName: item.symbol)
                            .font(.system(size: d * 0.44, weight: .semibold))
                            .foregroundStyle(colours.icon)
                        if on {
                            Circle().trim(from: 0, to: progress)
                                .stroke(Color(red: 0.6, green: 0.97, blue: 1.0), style: StrokeStyle(lineWidth: 9, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .frame(width: d + 26, height: d + 26)
                        }
                    }
                    .frame(width: d, height: d)
                    .scaleEffect(on ? 1.22 : 1)
                    .position(x: size / 2 + r * CGFloat(cos(a)), y: size / 2 + r * CGFloat(sin(a)))
                }
                if let s = selected {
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
