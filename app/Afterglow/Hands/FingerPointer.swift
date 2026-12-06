import Foundation
import simd

/// The finger laser (the owner's idea, phone round 14): the index finger out and the other three
/// folded aims a pointer, like a laser pointer on a slide. The pointer's ray starts at the head and
/// goes to the fingertip, tilted a little along the finger's own direction, so the dot lands where
/// the fingertip is seen and moves ahead of it as the finger tips. What it opens is decided by the
/// renderer: the dot held half a second on something opens it. Logs [Finger].
@MainActor
final class FingerPointer {
    /// True while a finger is aiming.
    private(set) var active = false
    private(set) var tip = SIMD3<Float>.zero

    private var fingerDirection = SIMD3<Float>(0, 0, -1)
    private var hasPose = false
    private var lastPointing: Double = -10
    private var lastTime: Double = 0

    private static func reach(_ j: [SIMD3<Float>], tip: Int, knuckle: Int) -> Float {
        let base = simd_distance(j[knuckle], j[0])
        guard base > 1e-4 else { return 0 }
        return simd_distance(j[tip], j[0]) / base
    }

    /// The index finger out, the other three folded.
    private static func isPointing(_ j: [SIMD3<Float>]) -> Bool {
        let others = max(reach(j, tip: 12, knuckle: 9), reach(j, tip: 16, knuckle: 13), reach(j, tip: 20, knuckle: 17))
        return others < 1.4 && reach(j, tip: 8, knuckle: 5) > 1.45
    }

    func update(hands: [TrackedHandState], time: Double, allowed: Bool) {
        let dt = Float(min(max(time - lastTime, 0), 0.1))
        lastTime = time
        guard allowed else { reset(); return }
        let hand = hands.filter { !$0.pinched && $0.joints.count == HandGeometry.jointCount && Self.isPointing($0.joints) }
            .max { $0.confidence < $1.confidence }
        guard let hand else {
            if time - lastPointing > 0.5 { reset() }
            return
        }
        let j = hand.joints
        // The thumb coming to the index (a pinch click on what the dot rests on): the fingertip
        // moves as the finger curls, and the dot slid off its target in that moment, so the pose
        // stays where it was as the tips close in.
        if hasPose, simd_distance(j[4], j[8]) < 0.05, time - lastPointing < 0.5 {
            lastPointing = time
            return
        }
        if time - lastPointing > 0.5 { hasPose = false }
        lastPointing = time
        // The direction of the whole finger and hand (wrist to tip) steadies the short knuckle-to-tip
        // vector, which jitters.
        let short = j[8] - j[5], long = j[8] - j[0]
        let shortLength = simd_length(short), longLength = simd_length(long)
        guard shortLength > 1e-4, longLength > 1e-4 else { return }
        let direction = short / shortLength + long / longLength
        let length = simd_length(direction)
        guard length > 1e-4 else { return }
        let k = hasPose ? 1 - exp(-dt * 18) : 1
        tip += (j[8] - tip) * k
        fingerDirection += (direction / length - fingerDirection) * k
        if !hasPose { tip = j[8] }
        hasPose = true
        active = true
    }

    /// The pointer's ray: from the head, towards the fingertip and a little along the finger.
    func ray(head: SIMD3<Float>) -> (origin: SIMD3<Float>, direction: SIMD3<Float>)? {
        guard active, hasPose else { return nil }
        let toTip = tip - head
        let l = simd_length(toTip)
        let d = simd_length(fingerDirection)
        guard l > 0.05, d > 1e-4 else { return nil }
        // Tilting along the finger pulls the dot towards the middle of the view, which a hand held
        // close to the head (a large angle off the middle) can't afford, and its depth is the least
        // certain part of the pose. So the tilt fades out as the fingertip comes close to the head.
        let weight = Float(min(max((l - 0.25) * 0.6, 0), 0.3))
        let blended = toTip / l + fingerDirection / d * weight
        let bl = simd_length(blended)
        guard bl > 1e-4 else { return nil }
        return (head, blended / bl)
    }

    private func reset() {
        active = false
        hasPose = false
    }
}
