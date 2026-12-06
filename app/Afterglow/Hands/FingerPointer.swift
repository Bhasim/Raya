import Foundation
import simd

/// The finger laser (the owner's idea, phone round 14): the index finger out and the other three
/// folded aims a pointer, like a laser pointer on a slide. The pointer's ray starts at the head and
/// goes to the fingertip, tilted a little along the finger's own direction, so the dot lands where
/// the fingertip is seen and moves ahead of it as the finger tips. Bending the index finger's end
/// joints a little and straightening it again, twice in a second, is a click: the finger alone
/// moves, never the hand, and the pointer is held where it was while the finger bends. The renderer
/// also opens what the dot rests on for a while (0.5 s on a button, 0.75 s on a page). Logs [Finger].
@MainActor
final class FingerPointer {
    /// True while a finger is aiming (and for a moment after, so the pointer holds through a click).
    private(set) var active = false
    private(set) var tip = SIMD3<Float>.zero

    private var fingerDirection = SIMD3<Float>(0, 0, -1)
    private var hasPose = false
    private var lastPointing: Double = -10
    private var lastTime: Double = 0
    private var straight: Float = 1
    private var dipping = false
    private var dipStart: Double = 0
    private var frozenUntil: Double = 0
    private var taps: [Double] = []
    private var cooldownUntil: Double = 0

    /// How far the finger's last two joints are bent: the base-to-tip distance over the length of
    /// the three bones. About 1 straight, 0.8 slightly bent, 0.4 curled.
    private static func straightness(_ j: [SIMD3<Float>]) -> Float {
        let bones = simd_distance(j[5], j[6]) + simd_distance(j[6], j[7]) + simd_distance(j[7], j[8])
        guard bones > 1e-4 else { return 1 }
        return simd_distance(j[5], j[8]) / bones
    }

    private static func reach(_ j: [SIMD3<Float>], tip: Int, knuckle: Int) -> Float {
        let base = simd_distance(j[knuckle], j[0])
        guard base > 1e-4 else { return 0 }
        return simd_distance(j[tip], j[0]) / base
    }

    /// Whether the other three fingers are folded, and the index not curled into a fist.
    private static func isPointing(_ j: [SIMD3<Float>]) -> Bool {
        let others = max(reach(j, tip: 12, knuckle: 9), reach(j, tip: 16, knuckle: 13), reach(j, tip: 20, knuckle: 17))
        return others < 1.4 && straightness(j) > 0.5
    }

    /// One frame. Returns true when a click was made this frame.
    func update(hands: [TrackedHandState], head: SIMD3<Float>, time: Double, allowed: Bool) -> Bool {
        let dt = Float(min(max(time - lastTime, 0), 0.1))
        lastTime = time
        guard allowed else { reset(); return false }
        let hand = hands.filter { !$0.pinched && $0.joints.count == HandGeometry.jointCount && Self.isPointing($0.joints) }
            .max { $0.confidence < $1.confidence }
        guard let hand else {
            if time - lastPointing > 0.35 { reset() }
            return false
        }
        let j = hand.joints
        if time - lastPointing > 0.5 {
            straight = Self.straightness(j)
            dipping = false
            taps = []
            hasPose = false
        }
        lastPointing = time
        let s = Self.straightness(j)
        if s > straight { straight = s } else { straight -= 0.03 * dt }

        var click = false
        if !dipping, s < straight - 0.12 {
            dipping = true
            dipStart = time
        } else if dipping {
            if s > straight - 0.06 {
                dipping = false
                frozenUntil = time + 0.15
                if time - dipStart <= 0.5 {
                    taps.append(time)
                    taps.removeAll { time - $0 > 1.0 }
                    if taps.count >= 2, time >= cooldownUntil {
                        taps = []
                        cooldownUntil = time + 0.6
                        click = true
                        log("[Finger] Click")
                    }
                }
            } else if time - dipStart > 0.8 {
                dipping = false
                straight = s
                taps = []
            }
        }
        // The pointer follows the finger only while it is straight: held while it bends.
        if !dipping, s > straight - 0.06, time >= frozenUntil || !hasPose {
            let k = hasPose ? 1 - exp(-dt * 18) : 1
            let direction = j[8] - j[5]
            let length = simd_length(direction)
            if length > 1e-4 {
                tip += (j[8] - tip) * k
                fingerDirection += (direction / length - fingerDirection) * k
                if !hasPose { tip = j[8] }
                hasPose = true
            }
        }
        active = hasPose
        return click
    }

    /// The pointer's ray: from the head, towards the fingertip and a little along the finger.
    func ray(head: SIMD3<Float>) -> (origin: SIMD3<Float>, direction: SIMD3<Float>)? {
        guard active, hasPose else { return nil }
        let toTip = tip - head
        let l = simd_length(toTip)
        let d = simd_length(fingerDirection)
        guard l > 0.05, d > 1e-4 else { return nil }
        let blended = toTip / l + fingerDirection / d * 0.35
        let bl = simd_length(blended)
        guard bl > 1e-4 else { return nil }
        return (head, blended / bl)
    }

    private func reset() {
        active = false
        hasPose = false
        dipping = false
        taps = []
    }
}
