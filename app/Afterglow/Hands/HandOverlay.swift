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

    /// Vertex ranges the renderer draws through the hand mask (each hand's glass and outline).
    private(set) var maskRanges: [Range<Int>] = []

    mutating func clear() {
        vertices.removeAll(keepingCapacity: true)
        maskRanges.removeAll(keepingCapacity: true)
    }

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
    /// One flat triangle with a colour per corner (premultiplied in the shader's plain mode).
    mutating func addTriangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ ca: SIMD4<Float>, _ cb: SIMD4<Float>, _ cc: SIMD4<Float>) {
        vertices += [OverlayVertex(position: a, color: ca), OverlayVertex(position: b, color: cb), OverlayVertex(position: c, color: cc)]
    }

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

    // The hand hologram (the owner's pictures and choices, 2026-12-04): a see-through cyan glass in
    // the shape of the owner's neon hand picture (HandShape, the wrist fading into the forearm), one
    // clean glowing line round the whole hand, the fine creases and the skeleton with glowing dots
    // inside. Crease widths are in the earlier drawing's units: wrist to middle knuckle is 84.
    static let fillColor = SIMD4<Float>(0.35, 0.88, 0.95, 0.2)
    static let lineColor = SIMD4<Float>(0.6, 0.97, 1.0, 0.95)
    static let glowColor = SIMD4<Float>(0.45, 0.92, 1.0, 0.14)
    static let creaseColor = SIMD4<Float>(0.6, 0.97, 1.0, 0.3)
    static let skeletonColor = SIMD4<Float>(0.82, 0.99, 1.0, 0.55)
    static let dotColor = SIMD4<Float>(0.92, 1.0, 1.0, 0.95)
    private static let fingerJoints = [[1, 2, 3, 4], [5, 6, 7, 8], [9, 10, 11, 12], [13, 14, 15, 16], [17, 18, 19, 20]]
    /// Each finger's half-width at its joints, in the drawing's units (the slender hand).
    private static let radii: [[Float]] = [[10.5, 9.8, 8.8, 7.6], [8.6, 8.1, 7.4, 6.6], [9, 8.5, 7.8, 7], [8.4, 7.9, 7.2, 6.5], [7.2, 6.8, 6.2, 5.5]]
        .map { $0.map { $0 * 0.82 } }

    /// The hand's own axes: s across the palm toward the little finger, u from the wrist to the
    /// knuckles, and the size of one drawing unit in metres.
    private struct Frame {
        var s: SIMD3<Float>, u: SIMD3<Float>, eye: SIMD3<Float>, unit: Float
        func at(_ p: SIMD3<Float>, _ dx: Float, _ dy: Float) -> SIMD3<Float> { p + s * (dx * unit) - u * (dy * unit) }
    }

    private mutating func tri(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ ca: SIMD4<Float>, _ cb: SIMD4<Float>, _ cc: SIMD4<Float>) {
        vertices += [OverlayVertex(position: a, color: ca), OverlayVertex(position: b, color: cb), OverlayVertex(position: c, color: cc)]
    }

    /// A closed outline filled as a fan from `centre`, grown outward by `grow` metres.
    private mutating func fan(_ points: [SIMD3<Float>], centre: SIMD3<Float>, grow: Float, eye: SIMD3<Float>, color: SIMD4<Float>, fade: (SIMD3<Float>) -> Float = { _ in 1 }) {
        let n = points.count
        guard n > 2 else { return }
        var grown = points
        if grow > 0 {
            for i in 0..<n {
                let p = points[i]
                let tangent = points[(i + 1) % n] - points[(i + n - 1) % n]
                var normal = simd_cross(tangent, eye - p)
                let length = simd_length(normal)
                guard length > 1e-9 else { continue }
                normal /= length
                if simd_dot(normal, p - centre) < 0 { normal = -normal }
                grown[i] = p + normal * grow
            }
        }
        let cc = color * SIMD4(1, 1, 1, fade(centre))
        for i in 0..<n {
            let a = grown[i], b = grown[(i + 1) % n]
            tri(centre, a, b, cc, color * SIMD4(1, 1, 1, fade(points[i])), color * SIMD4(1, 1, 1, fade(points[(i + 1) % n])))
        }
    }

    /// A finger's two sides at its joints (toward the little finger, toward the thumb), widened by `grow`.
    private static func sides(_ j: [SIMD3<Float>], finger f: Int, frame: Frame, grow: Float) -> (pk: [SIMD3<Float>], th: [SIMD3<Float>], dirs: [SIMD3<Float>], sideways: [SIMD3<Float>]) {
        let p = fingerJoints[f].map { j[$0] }
        var pk: [SIMD3<Float>] = [], th: [SIMD3<Float>] = [], dirs: [SIMD3<Float>] = [], sideways: [SIMD3<Float>] = []
        for i in 0..<4 {
            let d = simd_normalize(p[min(i + 1, 3)] - p[max(i - 1, 0)])
            var side = simd_cross(d, frame.eye - p[i])
            let length = simd_length(side)
            side = length > 1e-9 ? side / length : frame.s
            if simd_dot(side, frame.s) < 0 { side = -side }
            let w = radii[f][i] * frame.unit + grow
            pk.append(p[i] + side * w)
            th.append(p[i] - side * w)
            dirs.append(d)
            sideways.append(side)
        }
        return (pk, th, dirs, sideways)
    }

    /// The outline of the owner's neon hand picture (HandShape), posed on these joints: each point
    /// follows its two nearest bones; `core` is each point's place on its nearest bone, so the
    /// glass is filled as strips from the outline in to the skeleton (overlaps are harmless: the
    /// hand is drawn through a depth mask that lets each pixel through once).
    private static func posedOutline(_ j: [SIMD3<Float>], frame f: Frame, handSize: Float) -> (points: [SIMD3<Float>], core: [SIMD3<Float>], outward: [SIMD3<Float>]) {
        var jj = j
        jj.append(j[0] - f.u * (HandShape.forearm * handSize))
        var a: [SIMD3<Float>] = [], ab: [SIMD3<Float>] = [], side: [SIMD3<Float>] = []
        for (k, bone) in HandShape.bones.enumerated() {
            let p = jj[bone.0], q = jj[bone.1]
            let d = q - p
            let perp = HandShape.bonePerpendiculars[k]
            let expected = f.s * perp.x + f.u * perp.y
            var sd = simd_cross(d, f.eye - p)
            let length = simd_length(sd)
            sd = length > 1e-9 ? sd / length : expected
            if simd_dot(sd, expected) < 0 { sd = -sd }
            a.append(p); ab.append(d); side.append(sd)
        }
        var points: [SIMD3<Float>] = [], core: [SIMD3<Float>] = [], outward: [SIMD3<Float>] = []
        points.reserveCapacity(HandShape.points.count)
        for (b1, b2, n) in HandShape.points {
            var p = SIMD3<Float>.zero
            for b in [b1, b2] {
                p += (a[b.bone] + ab[b.bone] * b.along + side[b.bone] * (b.side * handSize)) * b.weight
            }
            points.append(p)
            core.append(a[b1.bone] + ab[b1.bone] * min(max(b1.along, 0), 1))
            outward.append(f.s * n.x + f.u * n.y)
        }
        // Where two bones meet at an angle their points part or cross: a few rounds of
        // smoothing along the line (shrink, then swell back) keep it one clean curve.
        let count = points.count
        for factor: Float in [0.5, -0.53, 0.5, -0.53, 0.5, -0.53] {
            let before = points
            for i in 0..<count {
                let mid = (before[(i + count - 1) % count] + before[(i + 1) % count]) * 0.5
                points[i] = before[i] + (mid - before[i]) * factor
            }
        }
        return (points, core, outward)
    }

    mutating func addGlove(_ hand: TrackedHandState, eye: SIMD3<Float>) {
        let j = hand.joints
        guard j.count == HandGeometry.jointCount else { return }
        let knuckles = (j[5] + j[9] + j[13] + j[17]) / 4
        let up = knuckles - j[0]
        let handSize = simd_length(j[9] - j[0])
        guard simd_length(up) > 1e-4, handSize > 1e-4 else { return }
        let u = simd_normalize(up)
        var across = j[17] - j[5]
        across -= u * simd_dot(across, u)
        guard simd_length(across) > 1e-5 else { return }
        let frame = Frame(s: simd_normalize(across), u: u, eye: eye, unit: handSize / 84)
        // Below the wrist the glass fades out over the forearm.
        let wrist = j[0]
        let fade: (SIMD3<Float>) -> Float = { p in
            let below = simd_dot(wrist - p, u) / frame.unit
            // A short fade: the forearm is not tracked, so a long one pointed the wrong way (phone round 9).
            return min(max(1 - (below - 2) / 20, 0), 1)
        }
        let shape = Self.posedOutline(j, frame: frame, handSize: handSize)
        let n = shape.points.count
        // The outline grown outward by `grow`, across the line of sight.
        func grown(_ grow: Float) -> [SIMD3<Float>] {
            guard grow > 0 else { return shape.points }
            return (0..<n).map { i in
                let p = shape.points[i]
                var normal = simd_cross(shape.points[(i + 1) % n] - shape.points[(i + n - 1) % n], eye - p)
                let length = simd_length(normal)
                guard length > 1e-9 else { return p }
                normal /= length
                if simd_dot(normal, shape.outward[i]) < 0 { normal = -normal }
                return p + normal * grow
            }
        }
        let palm = [j[0], j[1], j[2], j[5], j[9], j[13], j[17]]
        let palmCentre = palm.reduce(SIMD3<Float>.zero, +) / Float(palm.count)

        let start = vertices.count
        // The glass, then the outline and its glow as slightly larger copies (only their rims show).
        for (grow, color) in [(Float(0), Self.fillColor), (0.0011, Self.lineColor), (0.0026, Self.glowColor)] {
            let outline = grown(grow)
            let alpha = shape.points.map { fade($0) }
            for i in 0..<n {
                let k = (i + 1) % n
                let ci = color * SIMD4(1, 1, 1, alpha[i]), ck = color * SIMD4(1, 1, 1, alpha[k])
                tri(shape.core[i], outline[i], outline[k], ci, ci, ck)
                tri(shape.core[i], outline[k], shape.core[k], ci, ck, ck)
            }
            fan(palm, centre: palmCentre, grow: 0, eye: eye, color: color)
        }
        maskRanges.append(start..<vertices.count)

        // The creases across each finger at its two inner joints.
        for f in 0..<5 {
            let (pk, th, _, _) = Self.sides(j, finger: f, frame: frame, grow: 0)
            for i in 1...2 {
                addSoftBone(simd_mix(pk[i], th[i], SIMD3(repeating: 0.22)), simd_mix(pk[i], th[i], SIMD3(repeating: 0.78)), width: 0.0028, eye: eye, color: Self.creaseColor)
            }
        }
        // The skeleton: thin lines and glowing dots.
        for (a, b) in HandGeometry.bones {
            addSoftBone(j[a], j[b], width: 0.0026, eye: eye, color: Self.skeletonColor)
        }
        for (i, joint) in j.enumerated() {
            let tip = i == 4 || i == 8 || i == 12 || i == 16 || i == 20
            var size: Float = tip ? 0.010 : 0.0075
            var color = Self.dotColor
            if hand.pinched, i == HandGeometry.thumbTip || i == HandGeometry.indexTip {
                size = 0.015
                color = SIMD4(1, 1, 1, 1)
            }
            addDot(joint, size: size * 2.2, eye: eye, color: SIMD4(0.5, 0.95, 1.0, 0.3))
            addDot(joint, size: size, eye: eye, color: color)
        }
        if hand.pinched {
            addDot(hand.pinchPoint, size: 0.034, eye: eye, color: SIMD4(1.0, 0.25, 0.85, 0.35))
            addDot(hand.pinchPoint, size: 0.016, eye: eye, color: SIMD4(1.0, 0.25, 0.85, 0.9))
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
