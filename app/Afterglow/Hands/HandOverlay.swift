import simd

/// Builds the triangles that draw the tracked hands (bones as thin ribbons facing the eyes, joints
/// as small squares) and the grab demo's cubes, in world space with a colour each, for the
/// overlay pipeline. Rebuilt every frame on the CPU: a few hundred vertices.
extension OverlayVertex {
    init(position: SIMD3<Float>, color: SIMD4<Float>) { self.init(position: position, color: color, uv: .zero) }
}

struct HandOverlay {
    private(set) var vertices: [OverlayVertex] = []

    static let handColor = SIMD4<Float>(0.2, 0.9, 1.0, 1)        // cyan
    static let pinchColor = SIMD4<Float>(1.0, 0.25, 0.85, 1)     // magenta
    static let rightTint = SIMD4<Float>(0.9, 1.0, 0.6, 1)

    mutating func clear() { vertices.removeAll(keepingCapacity: true) }

    /// A ribbon from a to b, `width` metres across, facing `eye`.
    mutating func addBone(_ a: SIMD3<Float>, _ b: SIMD3<Float>, width: Float, eye: SIMD3<Float>, color: SIMD4<Float>) {
        let along = b - a
        let toEye = eye - (a + b) / 2
        var side = simd_cross(along, toEye)
        let length = simd_length(side)
        if length < 1e-6 { return }
        side = side / length * (width / 2)
        let p0 = a - side, p1 = a + side, p2 = b + side, p3 = b - side
        vertices += [OverlayVertex(position: p0, color: color), OverlayVertex(position: p1, color: color), OverlayVertex(position: p2, color: color),
                     OverlayVertex(position: p0, color: color), OverlayVertex(position: p2, color: color), OverlayVertex(position: p3, color: color)]
    }

    /// A ribbon like addBone whose edges fade out (the overlay shader's soft mode, uv.y 2).
    mutating func addSoftBone(_ a: SIMD3<Float>, _ b: SIMD3<Float>, width: Float, eye: SIMD3<Float>, color: SIMD4<Float>) {
        let along = b - a
        let toEye = eye - (a + b) / 2
        var side = simd_cross(along, toEye)
        let length = simd_length(side)
        if length < 1e-6 { return }
        side = side / length * (width / 2)
        let p0 = a - side, p1 = a + side, p2 = b + side, p3 = b - side
        let u0 = SIMD2<Float>(0, 2), u1 = SIMD2<Float>(1, 2)
        vertices += [OverlayVertex(position: p0, color: color, uv: u0), OverlayVertex(position: p1, color: color, uv: u1), OverlayVertex(position: p2, color: color, uv: u1),
                     OverlayVertex(position: p0, color: color, uv: u0), OverlayVertex(position: p2, color: color, uv: u1), OverlayVertex(position: p3, color: color, uv: u0)]
    }

    /// A soft round dot `size` metres across at p, facing `eye` (the shader's dot mode, uv.y 4..5).
    mutating func addDot(_ p: SIMD3<Float>, size: Float, eye: SIMD3<Float>, color: SIMD4<Float>) {
        let n = simd_normalize(eye - p)
        var up = SIMD3<Float>(0, 1, 0)
        if abs(simd_dot(n, up)) > 0.99 { up = SIMD3(1, 0, 0) }
        let right = simd_normalize(simd_cross(up, n)) * (size / 2)
        let upv = simd_normalize(simd_cross(n, right)) * (size / 2)
        let p0 = p - right - upv, p1 = p + right - upv, p2 = p + right + upv, p3 = p - right + upv
        let u0 = SIMD2<Float>(0, 4), u1 = SIMD2<Float>(1, 4), u2 = SIMD2<Float>(1, 5), u3 = SIMD2<Float>(0, 5)
        vertices += [OverlayVertex(position: p0, color: color, uv: u0), OverlayVertex(position: p1, color: color, uv: u1), OverlayVertex(position: p2, color: color, uv: u2),
                     OverlayVertex(position: p0, color: color, uv: u0), OverlayVertex(position: p2, color: color, uv: u2), OverlayVertex(position: p3, color: color, uv: u3)]
    }

    /// A square of `size` metres at p, facing `eye`.
    mutating func addSquare(_ p: SIMD3<Float>, size: Float, eye: SIMD3<Float>, color: SIMD4<Float>) {
        let n = simd_normalize(eye - p)
        var up = SIMD3<Float>(0, 1, 0)
        if abs(simd_dot(n, up)) > 0.99 { up = SIMD3(1, 0, 0) }
        let right = simd_normalize(simd_cross(up, n)) * (size / 2)
        let upv = simd_normalize(simd_cross(n, right)) * (size / 2)
        let p0 = p - right - upv, p1 = p + right - upv, p2 = p + right + upv, p3 = p - right + upv
        vertices += [OverlayVertex(position: p0, color: color), OverlayVertex(position: p1, color: color), OverlayVertex(position: p2, color: color),
                     OverlayVertex(position: p0, color: color), OverlayVertex(position: p2, color: color), OverlayVertex(position: p3, color: color)]
    }

    /// A cube of `size` metres centred at c, each face shaded by its normal.
    mutating func addCube(_ c: SIMD3<Float>, size: Float, color: SIMD4<Float>) {
        let h = size / 2
        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, Float)] = [
            (SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0), 1.0),
            (SIMD3(0, 0, -1), SIMD3(-1, 0, 0), SIMD3(0, 1, 0), 0.7),
            (SIMD3(1, 0, 0), SIMD3(0, 0, -1), SIMD3(0, 1, 0), 0.85),
            (SIMD3(-1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 1, 0), 0.85),
            (SIMD3(0, 1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, -1), 1.0),
            (SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1), 0.5),
        ]
        for (n, r, u, shade) in faces {
            let centre = c + n * h
            let col = SIMD4(color.x * shade, color.y * shade, color.z * shade, color.w)
            let p0 = centre - r * h - u * h, p1 = centre + r * h - u * h, p2 = centre + r * h + u * h, p3 = centre - r * h + u * h
            vertices += [OverlayVertex(position: p0, color: col), OverlayVertex(position: p1, color: col), OverlayVertex(position: p2, color: col),
                         OverlayVertex(position: p0, color: col), OverlayVertex(position: p2, color: col), OverlayVertex(position: p3, color: col)]
        }
    }

    /// Draws a hand: bones, joints, and the pinch point when pinching.
    mutating func addHand(_ hand: TrackedHandState, eye: SIMD3<Float>) {
        addGlove(hand, eye: eye)
    }

    // The hand hologram (the owner's pictures, 2026-12-04): a see-through cyan glass shaped like the
    // hand, a bright thin outline round the hand and each finger (no inner arteries), and the
    // fine skeleton with glowing dots inside, in the Iron-Man-scan colours.
    static let fillColor = SIMD4<Float>(0.35, 0.88, 0.95, 0.13)
    static let edgeColor = SIMD4<Float>(0.55, 0.97, 1.0, 0.8)
    static let creaseColor = SIMD4<Float>(0.6, 0.97, 1.0, 0.28)
    static let skeletonColor = SIMD4<Float>(0.82, 0.99, 1.0, 0.55)
    static let dotColor = SIMD4<Float>(0.92, 1.0, 1.0, 0.95)
    /// Each finger's joints from the knuckle out, and its width at each joint in metres.
    private static let fingers: [(joints: [Int], widths: [Float])] = [
        ([1, 2, 3, 4], [0.030, 0.026, 0.022, 0.018]),
        ([5, 6, 7, 8], [0.022, 0.020, 0.018, 0.015]),
        ([9, 10, 11, 12], [0.023, 0.021, 0.019, 0.016]),
        ([13, 14, 15, 16], [0.021, 0.019, 0.017, 0.014]),
        ([17, 18, 19, 20], [0.019, 0.017, 0.015, 0.012]),
    ]
    /// The palm's outline, wrist first, with the thumb's base in it (the web of the hand).
    private static let palmOutline = [0, 1, 2, 5, 9, 13, 17]

    mutating func addGlove(_ hand: TrackedHandState, eye: SIMD3<Float>) {
        let j = hand.joints
        guard j.count == HandGeometry.jointCount else { return }
        let fill = Self.fillColor
        // The palm: a fan from its middle, at full glass strength (the soft mode's centre).
        let middle = Self.palmOutline.reduce(SIMD3<Float>.zero) { $0 + j[$1] } / Float(Self.palmOutline.count)
        let centre = SIMD2<Float>(0.5, 2)
        for k in 0..<Self.palmOutline.count {
            let a = j[Self.palmOutline[k]], b = j[Self.palmOutline[(k + 1) % Self.palmOutline.count]]
            vertices += [OverlayVertex(position: middle, color: fill, uv: centre), OverlayVertex(position: a, color: fill, uv: centre),
                         OverlayVertex(position: b, color: fill, uv: centre)]
        }
        for finger in Self.fingers {
            // The glass of the finger and a round dot at each knuckle so the bends are smooth.
            for s in 0..<3 {
                addSoftBone(j[finger.joints[s]], j[finger.joints[s + 1]], width: finger.widths[s] * 1.2, eye: eye, color: fill)
            }
            for s in 1..<4 {
                addDot(j[finger.joints[s]], size: finger.widths[s] * 1.15, eye: eye, color: fill * SIMD4(1, 1, 1, 0.7))
            }
            // The outline: a thin bright line down each side, joined round the tip.
            var left: [SIMD3<Float>] = [], right: [SIMD3<Float>] = []
            for s in 0..<4 {
                let p = j[finger.joints[s]]
                let from = j[finger.joints[max(s - 1, 0)]], to = j[finger.joints[min(s + 1, 3)]]
                var side = simd_cross(to - from, eye - p)
                let length = simd_length(side)
                side = length > 1e-6 ? side / length * (finger.widths[s] * 0.5) : .zero
                left.append(p - side)
                right.append(p + side)
            }
            for s in 0..<3 {
                addSoftBone(left[s], left[s + 1], width: 0.0032, eye: eye, color: Self.edgeColor)
                addSoftBone(right[s], right[s + 1], width: 0.0032, eye: eye, color: Self.edgeColor)
            }
            let tip = j[finger.joints[3]], before = j[finger.joints[2]]
            let ahead = simd_normalize(tip - before) * (finger.widths[3] * 0.55)
            addSoftBone(left[3], tip + ahead, width: 0.0032, eye: eye, color: Self.edgeColor)
            addSoftBone(tip + ahead, right[3], width: 0.0032, eye: eye, color: Self.edgeColor)
            // The creases across the finger at its two inner joints.
            for s in 1...2 {
                addSoftBone(left[s] * 0.7 + right[s] * 0.3, left[s] * 0.3 + right[s] * 0.7, width: 0.003, eye: eye, color: Self.creaseColor)
            }
        }
        // The hand's own outline round the palm.
        for k in 0..<Self.palmOutline.count {
            let a = j[Self.palmOutline[k]], b = j[Self.palmOutline[(k + 1) % Self.palmOutline.count]]
            addSoftBone(a, b, width: 0.003, eye: eye, color: SIMD4(0.55, 0.97, 1.0, 0.45))
        }
        // The skeleton: thin lines and glowing dots.
        for (a, b) in HandGeometry.bones {
            addSoftBone(j[a], j[b], width: 0.0028, eye: eye, color: Self.skeletonColor)
        }
        for (i, joint) in j.enumerated() {
            let tip = i == 4 || i == 8 || i == 12 || i == 16 || i == 20
            var size: Float = tip ? 0.011 : 0.008
            var color = Self.dotColor
            if hand.pinched, i == HandGeometry.thumbTip || i == HandGeometry.indexTip {
                size = 0.016
                color = SIMD4(1, 1, 1, 1)
            }
            addDot(joint, size: size * 2.2, eye: eye, color: SIMD4(0.5, 0.95, 1.0, 0.35))
            addDot(joint, size: size, eye: eye, color: color)
        }
        if hand.pinched {
            addDot(hand.pinchPoint, size: 0.03, eye: eye, color: SIMD4(0.7, 1.0, 1.0, 0.6))
        }
    }
}

/// The grab demo: a pinch picks up a glowing cube (or makes one where nothing is within reach) and
/// carries it; the release leaves it there. A hand that leaves the camera's view keeps its cube
/// where it was until it is seen again open (or for ten seconds), as the Unity app does. Enough to
/// feel the hands before the games arrive.
struct GrabDemo {
    struct Cube {
        var position: SIMD3<Float>
        var color: SIMD4<Float>
    }
    private(set) var cubes: [Cube] = []
    private var held: [Int: Int] = [:]      // hand side (0 left, 1 right) -> cube index
    private var wasPinched = [false, false]
    private var lastSeen = [0.0, 0.0]
    private static let keepSeconds = 10.0
    private static let size: Float = 0.06
    private static let grabRange: Float = 0.08
    private static let colors: [SIMD4<Float>] = [SIMD4(1.0, 0.3, 0.8, 1), SIMD4(0.3, 0.9, 1.0, 1), SIMD4(1.0, 0.8, 0.3, 1), SIMD4(0.6, 0.4, 1.0, 1)]

    mutating func update(hands: [TrackedHandState], time: Double) {
        var pinchedNow = [false, false]
        var present = [false, false]
        for hand in hands {
            let side = hand.isRight ? 1 : 0
            pinchedNow[side] = pinchedNow[side] || hand.pinched
            present[side] = true
            lastSeen[side] = time
            if hand.pinched {
                if let index = held[side] {
                    cubes[index].position = hand.pinchPoint
                } else if !wasPinched[side] {
                    // A new pinch: take the nearest cube within reach, else make one.
                    if let nearest = cubes.indices.min(by: { simd_distance(cubes[$0].position, hand.pinchPoint) < simd_distance(cubes[$1].position, hand.pinchPoint) }),
                       simd_distance(cubes[nearest].position, hand.pinchPoint) < Self.grabRange, !held.values.contains(nearest) {
                        held[side] = nearest
                        log("[Hands] Grabbed cube \(nearest)")
                    } else {
                        cubes.append(Cube(position: hand.pinchPoint, color: Self.colors[cubes.count % Self.colors.count]))
                        held[side] = cubes.count - 1
                        log(String(format: "[Hands] Placed cube %d at (%.2f, %.2f, %.2f)", cubes.count - 1, hand.pinchPoint.x, hand.pinchPoint.y, hand.pinchPoint.z))
                    }
                }
            }
        }
        for side in 0..<2 where held[side] != nil {
            // Released when the hand is seen open, or has been gone too long; out of view it holds.
            let gone = !present[side] && time - lastSeen[side] > Self.keepSeconds
            if (present[side] && !pinchedNow[side]) || gone {
                log("[Hands] Released cube \(held[side]!)\(gone ? " (hand gone)" : "")")
                held[side] = nil
            }
        }
        for side in 0..<2 where present[side] { wasPinched[side] = pinchedNow[side] }
    }

    func draw(into overlay: inout HandOverlay) {
        for cube in cubes { overlay.addCube(cube.position, size: Self.size, color: cube.color) }
    }
}
