import Foundation
import simd

/// Moving a window by holding a one-hand pinch still on it: after `holdSeconds` the window is
/// grabbed (the UI shows a blue glow) and follows the hand, amplified by `gain`, turning round
/// the user at the distance it was grabbed, until the pinch is released. A pure state machine,
/// updated once per frame.
struct GrabGesture: Sendable {
    enum Phase: Equatable, Sendable { case idle, holding, grabbed }

    /// What one frame of the gesture says.
    struct Result: Equatable, Sendable {
        var phase: Phase
        /// The window held or grabbed, nil when idle.
        var kind: WindowKind?
        /// New centre for the grabbed window this frame; nil = leave it where it is.
        var centre: SIMD3<Float>?
        /// True while grabbed: the pinch is not a click.
        var swallowSelect: Bool
        /// 0...1 while holding (for a glow that fills), 1 when grabbed, 0 idle.
        var holdProgress: Float
        /// The distance from the head the window is held at (this fork: the hand pushes and pulls it).
        var distance: Float = 0
    }

    static let holdSeconds: Double = 0.7
    /// Metres the pinch may drift while "holding" still.
    static let holdRadius: Float = 0.03
    /// Seconds a vanished pinch is forgiven while grabbed (the camera loses hands for a moment).
    static let releaseGrace: Double = 0.4
    /// The window moves this many times the hand's movement.
    static let gain: Float = 4.2
    static let minDistance: Float = 0.5
    /// Far enough for a window opened at 3 m to be pushed back (this fork, owner 2026-12-15:
    /// it was 3 m, so a grabbed window could never stay further than that).
    static let maxDistance: Float = 8.0
    /// Pushing the hand away from the head, or pulling it in, while grabbed moves the window
    /// further or nearer: its distance times e^(k x metres past the dead zone), so 10 cm of hand
    /// is about a third more distance, and the same hand movement moves a far window further.
    static let depthPerMetre: Float = 3.0
    static let depthDeadZone: Float = 0.03

    private(set) var phase: Phase = .idle
    private(set) var kind: WindowKind? = nil

    /// Where the pinch started holding.
    private var anchor: SIMD3<Float> = SIMD3<Float>(0, 0, 0)
    private var startTime: Double = 0
    /// A pinch that drifted while holding: it must not become a grab until the hand releases.
    private var blocked: Bool = false
    /// Hand and window positions when the grab began.
    private var startHand: SIMD3<Float> = SIMD3<Float>(0, 0, 0)
    private var startCentre: SIMD3<Float> = SIMD3<Float>(0, 0, 0)
    /// Distance from the head the window is kept at while grabbed, before any push or pull.
    private var distance0: Float = 1
    /// The way from the head to the hand when the grab began: the hand's push and pull is along it.
    private var reach: SIMD3<Float> = SIMD3<Float>(0, 0, -1)
    /// The last direction from the head to the window, kept when the wanted point is on the head.
    private var direction: SIMD3<Float> = SIMD3<Float>(0, 0, -1)
    /// The last time a pinch was seen while grabbed.
    private var lastSeen: Double = 0

    init() {}

    /// Back to idle, forgetting everything (including a block).
    mutating func reset() {
        phase = .idle
        kind = nil
        anchor = SIMD3<Float>(0, 0, 0)
        startTime = 0
        blocked = false
        startHand = SIMD3<Float>(0, 0, 0)
        startCentre = SIMD3<Float>(0, 0, 0)
        distance0 = 1
        reach = SIMD3<Float>(0, 0, -1)
        direction = SIMD3<Float>(0, 0, -1)
        lastSeen = 0
    }

    /// Once per frame.
    /// pinch: the world position of the pinch point of the ONE pinching hand, nil when no hand pinches or two do.
    /// under: the window kind the pointer is on and its centre, nil when none.
    /// head: the head position in world space.
    /// centreOf: the grabbed window's current centre (nil if the window is gone: then the gesture resets).
    mutating func update(time: Double, pinch: SIMD3<Float>?, under: (kind: WindowKind, centre: SIMD3<Float>)?, head: SIMD3<Float>, centreOf: (WindowKind) -> SIMD3<Float>?) -> Result {
        // A frame with a broken clock changes nothing.
        guard time.isFinite else { return result(centre: nil, progress: currentProgress(time: startTime)) }

        // Non-finite input counts as absent.
        var hand: SIMD3<Float>? = nil
        if let p = pinch, GrabGesture.isFinite(p) { hand = p }
        var target: (kind: WindowKind, centre: SIMD3<Float>)? = nil
        if let u = under, GrabGesture.isFinite(u.centre) { target = u }
        let headOK: Bool = GrabGesture.isFinite(head)

        // Releasing the hand clears a block.
        if hand == nil { blocked = false }

        switch phase {
        case .idle:
            if let h = hand, let t = target, !blocked {
                phase = .holding
                kind = t.kind
                anchor = h
                startTime = time
                return result(centre: nil, progress: 0)
            }
            return result(centre: nil, progress: 0)

        case .holding:
            guard let h = hand else {
                reset()
                return result(centre: nil, progress: 0)
            }
            if simd_distance(h, anchor) > GrabGesture.holdRadius {
                reset()
                blocked = true
                return result(centre: nil, progress: 0)
            }
            let elapsed: Double = time - startTime
            if elapsed >= GrabGesture.holdSeconds {
                guard let k = kind, let c = centreOf(k), GrabGesture.isFinite(c), headOK else {
                    reset()
                    return result(centre: nil, progress: 0)
                }
                phase = .grabbed
                startHand = h
                startCentre = c
                let toHand = h - head
                reach = simd_length(toHand) > 1e-4 ? simd_normalize(toHand) : SIMD3<Float>(0, 0, -1)
                let d: Float = simd_distance(c, head)
                distance0 = min(max(d, GrabGesture.minDistance), GrabGesture.maxDistance)
                let toWindow: SIMD3<Float> = c - head
                if simd_length(toWindow) > 1e-5 {
                    direction = simd_normalize(toWindow)
                }
                lastSeen = time
                return follow(hand: h, head: head)
            }
            return result(centre: nil, progress: currentProgress(time: time))

        case .grabbed:
            guard let k = kind, let c = centreOf(k), GrabGesture.isFinite(c) else {
                reset()
                return result(centre: nil, progress: 0)
            }
            if let h = hand {
                lastSeen = time
                guard headOK else { return result(centre: nil, progress: 1) }
                return follow(hand: h, head: head)
            }
            if time - lastSeen > GrabGesture.releaseGrace {
                reset()
                return result(centre: nil, progress: 0)
            }
            return result(centre: nil, progress: 1)
        }
    }

    /// right and up vectors for a window at `centre` facing a user at `head` (up is world up; falls back to (1,0,0) right if the window is straight above/below).
    static func facing(centre: SIMD3<Float>, head: SIMD3<Float>) -> (right: SIMD3<Float>, up: SIMD3<Float>) {
        let up: SIMD3<Float> = SIMD3<Float>(0, 1, 0)
        let fallback: SIMD3<Float> = SIMD3<Float>(1, 0, 0)
        let toUser: SIMD3<Float> = head - centre
        guard isFinite(toUser) else { return (right: fallback, up: up) }
        // Only the horizontal part matters for a window that stays upright.
        let flat: SIMD3<Float> = SIMD3<Float>(toUser.x, 0, toUser.z)
        let flatLength: Float = simd_length(flat)
        guard flatLength > 1e-5 else { return (right: fallback, up: up) }
        let forward: SIMD3<Float> = flat / flatLength
        let rightRaw: SIMD3<Float> = simd_cross(up, forward)
        let rightLength: Float = simd_length(rightRaw)
        guard rightLength > 1e-5 else { return (right: fallback, up: up) }
        return (right: rightRaw / rightLength, up: up)
    }

    // MARK: - Private

    /// The grabbed window's centre for a hand at `hand`: the hand's movement since the grab,
    /// times `gain`, gives a wanted point; the window goes in its direction at `distance0`.
    private mutating func follow(hand: SIMD3<Float>, head: SIMD3<Float>) -> Result {
        let wanted: SIMD3<Float> = startCentre + (hand - startHand) * GrabGesture.gain
        let offset: SIMD3<Float> = wanted - head
        let length: Float = simd_length(offset)
        if length.isFinite && length > 1e-5 {
            direction = offset / length
        }
        // Push and pull: the hand's move along its own reach, past a small dead zone.
        let along = simd_dot(hand - startHand, reach)
        let past = along > 0 ? max(along - GrabGesture.depthDeadZone, 0) : min(along + GrabGesture.depthDeadZone, 0)
        let wantedDistance = distance0 * exp(past * GrabGesture.depthPerMetre)
        let distance = min(max(wantedDistance.isFinite ? wantedDistance : distance0, GrabGesture.minDistance), GrabGesture.maxDistance)
        let centre: SIMD3<Float> = head + direction * distance
        guard GrabGesture.isFinite(centre) else { return result(centre: nil, progress: 1) }
        var r = result(centre: centre, progress: 1)
        r.distance = distance
        return r
    }

    private func currentProgress(time: Double) -> Float {
        switch phase {
        case .idle: return 0
        case .grabbed: return 1
        case .holding:
            let raw: Double = (time - startTime) / GrabGesture.holdSeconds
            guard raw.isFinite else { return 0 }
            return Float(min(max(raw, 0), 1))
        }
    }

    private func result(centre: SIMD3<Float>?, progress: Float) -> Result {
        Result(phase: phase, kind: phase == .idle ? nil : kind, centre: centre,
               swallowSelect: phase == .grabbed, holdProgress: progress)
    }

    private static func isFinite(_ v: SIMD3<Float>) -> Bool {
        v.x.isFinite && v.y.isFinite && v.z.isFinite
    }
}
