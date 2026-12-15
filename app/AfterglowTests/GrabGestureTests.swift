import XCTest
import simd
@testable import Afterglow

/// The hold-to-grab gesture: hold, drift, release grace, following, distance clamping,
/// bad input and the facing vectors.
final class GrabGestureTests: XCTestCase {
    private let head: SIMD3<Float> = SIMD3<Float>(0, 0, 0)
    private let windowCentre: SIMD3<Float> = SIMD3<Float>(0, 0, -2)
    private let hand: SIMD3<Float> = SIMD3<Float>(0.2, -0.1, -0.4)

    /// One frame with the pointer on a browser window at `centre`.
    private func step(_ g: inout GrabGesture, _ time: Double, _ pinch: SIMD3<Float>?,
                      centre: SIMD3<Float>? = nil, over: Bool = true) -> GrabGesture.Result {
        let c: SIMD3<Float> = centre ?? windowCentre
        var under: (kind: WindowKind, centre: SIMD3<Float>)? = nil
        if over { under = (kind: WindowKind.browser, centre: c) }
        return g.update(time: time, pinch: pinch, under: under, head: head, centreOf: { (_: WindowKind) -> SIMD3<Float>? in c })
    }

    /// Holds the pinch still until grabbed, returning the grab frame's result.
    private func grab(_ g: inout GrabGesture, centre: SIMD3<Float>? = nil) -> GrabGesture.Result {
        _ = step(&g, 0, hand, centre: centre)
        return step(&g, 0.75, hand, centre: centre)
    }

    func testHoldThenGrab() {
        var g = GrabGesture()
        let first = step(&g, 0, hand)
        XCTAssertEqual(first.phase, .holding)
        XCTAssertEqual(first.kind, .browser)
        XCTAssertFalse(first.swallowSelect)
        XCTAssertEqual(first.holdProgress, 0, accuracy: 1e-5)

        let half = step(&g, 0.35, hand + SIMD3<Float>(0.01, 0, 0))
        XCTAssertEqual(half.phase, .holding)
        XCTAssertEqual(half.holdProgress, 0.5, accuracy: 1e-3)
        XCTAssertNil(half.centre)

        let grabbed = step(&g, 0.75, hand)
        XCTAssertEqual(grabbed.phase, .grabbed)
        XCTAssertEqual(grabbed.kind, .browser)
        XCTAssertTrue(grabbed.swallowSelect)
        XCTAssertEqual(grabbed.holdProgress, 1, accuracy: 1e-5)
        // Not moved yet: the window stays where it is.
        let c: SIMD3<Float> = grabbed.centre ?? SIMD3<Float>(9, 9, 9)
        XCTAssertEqual(simd_distance(c, windowCentre), 0, accuracy: 1e-4)
        XCTAssertEqual(g.phase, .grabbed)
        XCTAssertEqual(g.kind, .browser)
    }

    func testNothingUnderPointerNeverStarts() {
        var g = GrabGesture()
        XCTAssertEqual(step(&g, 0, hand, over: false).phase, .idle)
        XCTAssertEqual(step(&g, 1, hand, over: false).phase, .idle)
    }

    func testDriftCancelsAndStaysBlockedUntilRelease() {
        var g = GrabGesture()
        XCTAssertEqual(step(&g, 0, hand).phase, .holding)
        let moved: SIMD3<Float> = hand + SIMD3<Float>(0.05, 0, 0)
        let drift = step(&g, 0.1, moved)
        XCTAssertEqual(drift.phase, .idle)
        XCTAssertNil(drift.kind)
        // Same pinch held still afterwards: still no grab.
        XCTAssertEqual(step(&g, 0.2, moved).phase, .idle)
        XCTAssertEqual(step(&g, 1.5, moved).phase, .idle)
        // Release, then a new pinch can hold again.
        XCTAssertEqual(step(&g, 1.6, nil).phase, .idle)
        XCTAssertEqual(step(&g, 1.7, moved).phase, .holding)
        XCTAssertEqual(step(&g, 2.5, moved).phase, .grabbed)
    }

    func testReleaseWhileHoldingCancels() {
        var g = GrabGesture()
        _ = step(&g, 0, hand)
        XCTAssertEqual(step(&g, 0.3, nil).phase, .idle)
        XCTAssertEqual(step(&g, 0.8, hand).phase, .holding)
    }

    func testReleaseInsideGraceKeepsGrabbedOutsideEndsIt() {
        var g = GrabGesture()
        XCTAssertEqual(grab(&g).phase, .grabbed)
        let lost = step(&g, 0.9, nil)
        XCTAssertEqual(lost.phase, .grabbed)
        XCTAssertNil(lost.centre)
        XCTAssertTrue(lost.swallowSelect)
        // Back inside the grace: still grabbed and following.
        let back = step(&g, 1.1, hand)
        XCTAssertEqual(back.phase, .grabbed)
        XCTAssertNotNil(back.centre)
        // Gone for longer than the grace: released.
        XCTAssertEqual(step(&g, 1.3, nil).phase, .grabbed)
        let ended = step(&g, 1.6, nil)
        XCTAssertEqual(ended.phase, .idle)
        XCTAssertNil(ended.kind)
        XCTAssertFalse(ended.swallowSelect)
        XCTAssertEqual(ended.holdProgress, 0, accuracy: 1e-5)
    }

    func testFollowingMovesWithHandAndKeepsDistance() {
        var g = GrabGesture()
        _ = grab(&g)
        let r = step(&g, 0.8, hand + SIMD3<Float>(0.1, 0, 0))
        XCTAssertEqual(r.phase, .grabbed)
        guard let c = r.centre else { return XCTFail("no centre while following") }
        // The window sits at the distance the gesture reports (a sideways move pushes a little,
        // along the hand's reach), in the direction of the wanted point.
        XCTAssertEqual(simd_length(c - head), r.distance, accuracy: 1e-4)
        XCTAssertEqual(r.distance, 2, accuracy: 0.2)
        XCTAssertGreaterThan(c.x, 0)
        // Wanted point (0.1 x gain 4.2 = 0.42, 0, -2), on the sphere of that distance.
        let expected: SIMD3<Float> = simd_normalize(SIMD3<Float>(0.42, 0, -2)) * r.distance
        XCTAssertEqual(simd_distance(c, expected), 0, accuracy: 1e-4)

        // Moving the hand up raises the window.
        let up = step(&g, 0.85, hand + SIMD3<Float>(0, 0.1, 0))
        XCTAssertGreaterThan(up.centre?.y ?? -1, 0)
    }

    func testPushingAndPullingTheHandMovesTheWindowAwayAndNear() {
        var g = GrabGesture()
        _ = grab(&g)
        let reach = simd_normalize(hand - head)
        let still = step(&g, 0.8, hand + reach * 0.02)
        XCTAssertEqual(still.distance, 2, accuracy: 1e-4)   // inside the dead zone
        let pushed = step(&g, 0.85, hand + reach * 0.13)
        XCTAssertEqual(pushed.distance, 2 * exp(0.1 * GrabGesture.depthPerMetre), accuracy: 1e-3)
        XCTAssertEqual(simd_length((pushed.centre ?? head) - head), pushed.distance, accuracy: 1e-4)
        let pulled = step(&g, 0.9, hand - reach * 0.13)
        XCTAssertEqual(pulled.distance, 2 * exp(-0.1 * GrabGesture.depthPerMetre), accuracy: 1e-3)
    }

    func testDistanceIsClamped() {
        var far = GrabGesture()
        let farResult = grab(&far, centre: SIMD3<Float>(0, 0, -12))
        XCTAssertEqual(simd_length(farResult.centre ?? SIMD3<Float>(0, 0, 0)), GrabGesture.maxDistance, accuracy: 1e-4)

        var near = GrabGesture()
        let nearResult = grab(&near, centre: SIMD3<Float>(0, 0, -0.3))
        XCTAssertEqual(simd_length(nearResult.centre ?? SIMD3<Float>(0, 0, 0)), GrabGesture.minDistance, accuracy: 1e-4)
    }

    func testTwoHandsNeverStart() {
        // Two pinching hands arrive as a nil pinch.
        var g = GrabGesture()
        for i in 0..<20 {
            let r = step(&g, Double(i) * 0.1, nil)
            XCTAssertEqual(r.phase, .idle)
            XCTAssertFalse(r.swallowSelect)
        }
    }

    func testNonFiniteInputIgnored() {
        var g = GrabGesture()
        let nanHand: SIMD3<Float> = SIMD3<Float>(Float.nan, 0, 0)
        XCTAssertEqual(step(&g, 0, nanHand).phase, .idle)
        let infHand: SIMD3<Float> = SIMD3<Float>(0, Float.infinity, 0)
        XCTAssertEqual(step(&g, 0.1, infHand).phase, .idle)
        // A non-finite window centre under the pointer is no window.
        XCTAssertEqual(step(&g, 0.2, hand, centre: SIMD3<Float>(Float.nan, 0, -2)).phase, .idle)

        // While grabbed a NaN hand counts as a vanished hand.
        var h = GrabGesture()
        _ = grab(&h)
        let r = step(&h, 0.8, nanHand)
        XCTAssertEqual(r.phase, .grabbed)
        XCTAssertNil(r.centre)
        XCTAssertEqual(step(&h, 1.5, nanHand).phase, .idle)
    }

    func testWindowGoneResets() {
        var g = GrabGesture()
        _ = grab(&g)
        let under: (kind: WindowKind, centre: SIMD3<Float>)? = nil
        let r = g.update(time: 0.8, pinch: hand, under: under, head: head, centreOf: { (_: WindowKind) -> SIMD3<Float>? in nil })
        XCTAssertEqual(r.phase, .idle)
        XCTAssertEqual(g.phase, .idle)
        XCTAssertNil(g.kind)
    }

    func testResetGoesIdle() {
        var g = GrabGesture()
        _ = grab(&g)
        g.reset()
        XCTAssertEqual(g.phase, .idle)
        XCTAssertNil(g.kind)
    }

    func testFacingReturnsUnitOrthogonalVectors() {
        let cases: [(SIMD3<Float>, SIMD3<Float>)] = [
            (SIMD3<Float>(0, 0, -2), SIMD3<Float>(0, 0, 0)),
            (SIMD3<Float>(1.5, 0.4, -1), SIMD3<Float>(0, 1.6, 0)),
            (SIMD3<Float>(-2, -1, 2), SIMD3<Float>(0.1, 0.2, 0.3)),
            (SIMD3<Float>(0, 3, 0), SIMD3<Float>(0, 0, 0)),
        ]
        for (centre, eye) in cases {
            let f = GrabGesture.facing(centre: centre, head: eye)
            XCTAssertEqual(simd_length(f.right), 1, accuracy: 1e-4)
            XCTAssertEqual(simd_length(f.up), 1, accuracy: 1e-4)
            XCTAssertEqual(simd_dot(f.right, f.up), 0, accuracy: 1e-4)
        }
        // In front of the user: right is +x, up is world up.
        let front = GrabGesture.facing(centre: SIMD3<Float>(0, 0, -2), head: SIMD3<Float>(0, 0, 0))
        XCTAssertEqual(simd_distance(front.right, SIMD3<Float>(1, 0, 0)), 0, accuracy: 1e-4)
        XCTAssertEqual(simd_distance(front.up, SIMD3<Float>(0, 1, 0)), 0, accuracy: 1e-4)
        // Straight above: falls back to +x.
        let above = GrabGesture.facing(centre: SIMD3<Float>(0, 3, 0), head: SIMD3<Float>(0, 0, 0))
        XCTAssertEqual(simd_distance(above.right, SIMD3<Float>(1, 0, 0)), 0, accuracy: 1e-4)
    }
}
