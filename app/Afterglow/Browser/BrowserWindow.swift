import simd

/// Where the page hangs in the world: a flat pane of `widthMeters` across at `distance` ahead of
/// where the head was when it was placed (or recentred), facing the head. The gaze ray from the
/// head's midpoint along its forward hits the pane at a page point; that is the cursor.
struct BrowserWindow {
    var centre = SIMD3<Float>(0, 0, -1.3)
    var right = SIMD3<Float>(1, 0, 0)
    var up = SIMD3<Float>(0, 1, 0)
    var widthMeters: Float = 1.25
    var aspect: Float = 1280.0 / 800.0
    var heightMeters: Float { widthMeters / aspect }
    var normal: SIMD3<Float> { simd_cross(right, up) }

    /// Where a panel of this height hangs under this pane, tilted like a desk (its top edge away
    /// from the viewer): its top edge just under this pane's bottom edge and a little nearer, so
    /// the two never overlap from where the viewer stands (owner, 2026-11-08: the keyboard rode
    /// up over the window it types into).
    func hanging(height: Float, gap: Float = 0.025, tilt: Float = 0.35) -> (centre: SIMD3<Float>, up: SIMD3<Float>) {
        let tilted = simd_quatf(angle: -tilt, axis: right).act(up)
        let edge = centre - up * (heightMeters / 2 + gap) + normal * 0.02
        return (edge - tilted * (height / 2), tilted)
    }

    /// Places the pane `distance` ahead of a head transform, level, facing it.
    mutating func place(ahead head: simd_float4x4, distance: Float = 1.3) {
        let position = head.columns.3.xyz
        var forward = -head.columns.2.xyz
        forward.y = 0
        if simd_length(forward) < 1e-3 { forward = SIMD3(0, 0, -1) }
        forward = simd_normalize(forward)
        centre = position + forward * distance
        right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
        up = SIMD3(0, 1, 0)
        log(String(format: "[WebXR] Window placed at (%.2f, %.2f, %.2f), %.2f x %.2f m", centre.x, centre.y, centre.z, widthMeters, heightMeters))
    }

    /// How much the pane bends round a vertical line towards the viewer: one over that radius
    /// (this fork, the curved screens). 0 is flat, as every pane was.
    var bend: Float = 0

    /// The bend used: none below a sliver, and never so much that the pane closes on itself.
    var usedBend: Float {
        guard bend > 1e-4, widthMeters > 0 else { return 0 }
        return min(bend, 1.8 * .pi / widthMeters)
    }

    /// A point of the pane from texture coordinates (0-1, origin top left), on the curve if bent.
    func point(u: Float, v: Float) -> SIMD3<Float> {
        let y = (0.5 - v) * heightMeters
        let b = usedBend
        if b == 0 { return centre + right * ((u - 0.5) * widthMeters) + up * y }
        let r = 1 / b
        let theta = (u - 0.5) * widthMeters * b
        let axis = centre + normal * r
        return axis + right * (r * sin(theta)) - normal * (r * cos(theta)) + up * y
    }

    /// The pane to draw: the flat quad, or strips along the curve when it bends.
    var surface: [QuadVertex] {
        guard usedBend > 0 else { return quad }
        let columns = 32
        var v: [QuadVertex] = []
        v.reserveCapacity(columns * 6)
        for i in 0..<columns {
            let u0 = Float(i) / Float(columns), u1 = Float(i + 1) / Float(columns)
            let tl = point(u: u0, v: 0), tr = point(u: u1, v: 0), bl = point(u: u0, v: 1), br = point(u: u1, v: 1)
            v += [QuadVertex(position: tl, uv: SIMD2(u0, 0)), QuadVertex(position: tr, uv: SIMD2(u1, 0)), QuadVertex(position: br, uv: SIMD2(u1, 1)),
                  QuadVertex(position: tl, uv: SIMD2(u0, 0)), QuadVertex(position: br, uv: SIMD2(u1, 1)), QuadVertex(position: bl, uv: SIMD2(u0, 1))]
        }
        return v
    }

    /// The pane's corners as two triangles with texture coordinates (origin top left).
    var quad: [QuadVertex] {
        let hw = right * (widthMeters / 2), hh = up * (heightMeters / 2)
        let tl = centre - hw + hh, tr = centre + hw + hh, bl = centre - hw - hh, br = centre + hw - hh
        return [QuadVertex(position: tl, uv: SIMD2(0, 0)), QuadVertex(position: tr, uv: SIMD2(1, 0)), QuadVertex(position: br, uv: SIMD2(1, 1)),
                QuadVertex(position: tl, uv: SIMD2(0, 0)), QuadVertex(position: br, uv: SIMD2(1, 1)), QuadVertex(position: bl, uv: SIMD2(0, 1))]
    }

    /// Where a ray from `origin` along `direction` hits the pane, as texture coordinates (0-1,
    /// origin top left) and the hit point, or nil when it misses or looks away.
    func hit(origin: SIMD3<Float>, direction: SIMD3<Float>) -> (uv: SIMD2<Float>, point: SIMD3<Float>)? {
        let b = usedBend
        if b > 0 { return curvedHit(origin: origin, direction: direction, bend: b) }
        let n = normal
        let denominator = simd_dot(direction, n)
        if abs(denominator) < 1e-5 { return nil }
        let t = simd_dot(centre - origin, n) / denominator
        if t <= 0 { return nil }
        let point = origin + direction * t
        let local = point - centre
        let x = simd_dot(local, right) / widthMeters + 0.5
        let y = 0.5 - simd_dot(local, up) / heightMeters
        guard x >= 0, x <= 1, y >= 0, y <= 1 else { return nil }
        return (SIMD2(x, y), point)
    }

    /// A ray on the bent pane: where it meets the upright cylinder the pane lies on, the nearer
    /// meeting that falls inside the pane.
    private func curvedHit(origin: SIMD3<Float>, direction: SIMD3<Float>, bend b: Float) -> (uv: SIMD2<Float>, point: SIMD3<Float>)? {
        let r = 1 / b
        let n = normal
        let axis = centre + n * r
        let o = origin - axis
        let ox = simd_dot(o, right), oz = simd_dot(o, n)
        let dx = simd_dot(direction, right), dz = simd_dot(direction, n)
        let a = dx * dx + dz * dz
        if a < 1e-8 { return nil }
        let half = ox * dx + oz * dz
        let c = ox * ox + oz * oz - r * r
        let disc = half * half - a * c
        if disc < 0 { return nil }
        let root = disc.squareRoot()
        for t in [(-half - root) / a, (-half + root) / a] where t > 0 {
            let p = origin + direction * t
            let local = p - axis
            let theta = atan2(simd_dot(local, right), -simd_dot(local, n))
            let x = theta / (widthMeters * b) + 0.5
            let y = 0.5 - simd_dot(p - centre, up) / heightMeters
            if x >= 0, x <= 1, y >= 0, y <= 1 { return (SIMD2(x, y), p) }
        }
        return nil
    }

    /// The corners' rounding in metres (this fork, owner 2026-12-15): about a thirtieth of the
    /// width, within limits, as the windows of a headset's own system have.
    var cornerRadius: Float {
        min(min(max(widthMeters * 0.035, 0.03), 0.12), min(widthMeters, heightMeters) * 0.25)
    }

    /// The width a pane keeping its centre would need for its right edge to be where the ray
    /// points: on its plane, or on its curve when bent. nil when the ray never gets there.
    func widthReaching(origin: SIMD3<Float>, direction: SIMD3<Float>) -> Float? {
        let b = usedBend
        let n = normal
        if b == 0 {
            let denom = simd_dot(direction, n)
            guard abs(denom) > 1e-4 else { return nil }
            let t = simd_dot(centre - origin, n) / denom
            guard t > 0 else { return nil }
            return 2 * abs(simd_dot(origin + direction * t - centre, right))
        }
        let r = 1 / b
        let axis = centre + n * r
        let o = origin - axis
        let ox = simd_dot(o, right), oz = simd_dot(o, n)
        let dx = simd_dot(direction, right), dz = simd_dot(direction, n)
        let a = dx * dx + dz * dz
        guard a > 1e-8 else { return nil }
        let half = ox * dx + oz * dz
        let disc = half * half - a * (ox * ox + oz * oz - r * r)
        guard disc >= 0 else { return nil }
        let root = disc.squareRoot()
        for t in [(-half - root) / a, (-half + root) / a] where t > 0 {
            let local = origin + direction * t - axis
            let back = -simd_dot(local, n)
            guard back > 0 else { continue }   // the half of the circle the pane lies on
            return 2 * abs(atan2(simd_dot(local, right), back)) * r
        }
        return nil
    }

    /// Points of an arc just outside the lower right corner: the handle that resizes the pane.
    func cornerHandle(gap: Float = 0.02, steps: Int = 10) -> [SIMD3<Float>] {
        let w = widthMeters, h = heightMeters, r = cornerRadius
        let cx = w / 2 - r, cy = -h / 2 + r
        return (0...steps).map { i in
            let phi = -Float.pi / 2 + Float(i) / Float(steps) * Float.pi / 2
            let x = cx + (r + gap) * cos(phi), y = cy + (r + gap) * sin(phi)
            return point(u: x / max(w, 1e-4) + 0.5, v: 0.5 - y / max(h, 1e-4))
        }
    }

    /// The gaze: the head's midpoint along its forward.
    func gaze(from head: simd_float4x4) -> (uv: SIMD2<Float>, point: SIMD3<Float>)? {
        hit(origin: head.columns.3.xyz, direction: -head.columns.2.xyz)
    }
}
