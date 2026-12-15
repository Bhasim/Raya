import CoreGraphics

/// How a window's screen is shaped (this fork, owner, 2026-12-07): flat as before (the default),
/// bent a little or a lot round the viewer like a curved monitor, or a cinema: a large curved
/// screen wrapped 100 to 140 degrees round the head. The browser's bar and the media viewer's
/// format menu offer the choices, and Raya sets them by voice.
struct ScreenShape: Equatable, Sendable {
    /// 0 flat, 1 light, 2 strong, 3 soft (the gentle curve of a headset's own windows, owner 2026-12-15).
    var curve = 0
    /// 0 off, else the degrees the cinema spans (100 to 140).
    var cinema = 0

    static let cinemaDegrees = [100, 110, 120, 130, 140]
    static let defaultCinema = 120

    /// The cinema's span for any number said: to the nearest ten, from 100 to 140.
    static func clampDegrees(_ degrees: Int) -> Int {
        let rounded = Int((Double(degrees) / 10).rounded()) * 10
        return min(max(rounded, cinemaDegrees.first!), cinemaDegrees.last!)
    }

    mutating func apply(_ choice: ScreenShapeChoice) {
        switch choice {
        case .flat: curve = 0; cinema = 0
        case .light: curve = 1; cinema = 0
        case .strong: curve = 2; cinema = 0
        case .soft: curve = 3; cinema = 0
        case .cinema(let degrees): cinema = Self.clampDegrees(degrees)
        case .cinemaOff: cinema = 0
        }
    }

    /// The bend (one over the radius) for a window at `distance` from the head: a strong curve
    /// and the cinema are round the head itself, a light one round a point twice as far.
    func bend(distance: Float) -> Float {
        let r = max(distance, 0.8)
        if cinema > 0 || curve == 2 { return 1 / r }
        switch curve {
        case 1: return 0.5 / r
        case 3: return 0.25 / r
        default: return 0
        }
    }

    /// The cinema's width at `distance`: its degrees as an arc there.
    func cinemaWidth(distance: Float) -> Float {
        Float(cinema) * .pi / 180 * max(distance, 0.8)
    }

    /// The row of choices as panel buttons, from `x0` to `x1` across at `y`, `h` tall, plus a back
    /// button at the end. Their ids are "shape:flat", "shape:light", "shape:strong",
    /// "cinema:0" and "cinema:<degrees>", and "shapeback".
    @MainActor func buttons(x0: CGFloat = 0.01, x1: CGFloat = 0.99, y: CGFloat, h: CGFloat) -> [ScenePanel.Button] {
        var items: [(String, String, Bool)] = [
            ("shape:flat", "مسطّح", curve == 0 && cinema == 0),
            ("shape:soft", "ناعم", curve == 3 && cinema == 0),
            ("shape:light", "خفيف", curve == 1 && cinema == 0),
            ("shape:strong", "قوي", curve == 2 && cinema == 0),
            ("cinema:0", "بلا سينما", false),
        ]
        for d in Self.cinemaDegrees { items.append(("cinema:\(d)", "\(d)°", cinema == d)) }
        let gap: CGFloat = 0.006
        let back: CGFloat = 0.075
        let width = (x1 - x0 - back - gap * CGFloat(items.count)) / CGFloat(items.count)
        var x = x0
        var b: [ScenePanel.Button] = []
        for (id, label, on) in items {
            b.append(.init(id: id, rect: CGRect(x: x, y: y, width: width, height: h), label: label, wide: true, style: .pill, accent: on))
            x += width + gap
        }
        b.append(.init(id: "shapeback", rect: CGRect(x: x, y: y, width: back, height: h), label: "رجوع", icon: "arrow.uturn.backward", style: .round))
        return b
    }

    /// A choice from a button id, or nil.
    static func choice(id: String) -> ScreenShapeChoice? {
        switch id {
        case "shape:flat": return .flat
        case "shape:light": return .light
        case "shape:strong": return .strong
        case "shape:soft": return .soft
        case "cinema:0": return .cinemaOff
        default:
            if id.hasPrefix("cinema:"), let d = Int(id.dropFirst(7)) { return .cinema(d) }
            return nil
        }
    }

    /// The windows whose screen can be shaped: the browser's, its page windows and the media viewer.
    static func shapeable(_ kind: WindowKind) -> Bool {
        [.browser, .web2, .web3, .media, .files].contains(kind)
    }
}

/// One choice of screen shape, from a button or from Raya.
enum ScreenShapeChoice: Equatable, Sendable {
    case flat, light, strong, soft
    case cinema(Int)
    case cinemaOff
}
