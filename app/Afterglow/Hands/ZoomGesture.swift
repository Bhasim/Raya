import simd

/// Resizing with the hands (this fork), like a MacBook trackpad's pinch: both hands pinch and
/// move apart or together, and the window (or, over a browser page, the page's text) grows or
/// shrinks with the distance between them. One hand can also pinch a window's lower right
/// corner and drag it. The phone view's two-finger pinch on the screen uses the same rule.
struct ZoomGesture: Equatable, Sendable {
    var kind: WindowKind
    var startWidth: Float
    var startDistance: Float
    /// Over a browser page: the page's text scale instead of the window.
    var content: Bool
    var startText: Int

    static let minWidth: Float = 0.25
    static let maxWidth: Float = 12.0   // a cinema 8 m away (this fork)
    /// Hands closer than this when the gesture starts are one gesture, not a distance to scale.
    static let minStartDistance: Float = 0.05

    /// The window width for hands now `ratio` times as far apart as at the start.
    static func width(start: Float, ratio: Float) -> Float {
        guard ratio.isFinite, ratio > 0 else { return start }
        return min(max(start * ratio, minWidth), maxWidth)
    }

    /// The page's text scale in percent, in steps of ten so the page isn't laid out every frame.
    static func textScale(start: Int, ratio: Float) -> Int {
        guard ratio.isFinite, ratio > 0 else { return start }
        let raw = Float(start) * ratio
        let stepped = Int((raw / 10).rounded()) * 10
        return min(max(stepped, 50), 300)
    }

    /// The corner region of a pane, in its 0-1 coordinates (origin top left).
    static func isCorner(_ uv: SIMD2<Float>) -> Bool { uv.x > 0.9 && uv.y > 0.85 }

    /// Where a ray meets a plane, or nil when it runs along it or points away.
    static func planeHit(origin: SIMD3<Float>, direction: SIMD3<Float>, point: SIMD3<Float>, normal: SIMD3<Float>) -> SIMD3<Float>? {
        let denom = simd_dot(direction, normal)
        guard abs(denom) > 1e-4 else { return nil }
        let t = simd_dot(point - origin, normal) / denom
        guard t > 0 else { return nil }
        return origin + direction * t
    }

    /// The width for a corner dragged to `hit`, the window keeping its centre.
    static func cornerWidth(hit: SIMD3<Float>, centre: SIMD3<Float>, right: SIMD3<Float>) -> Float {
        min(max(2 * abs(simd_dot(hit - centre, right)), minWidth), maxWidth)
    }
}
