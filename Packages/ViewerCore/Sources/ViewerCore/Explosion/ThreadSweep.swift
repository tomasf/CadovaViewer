import Foundation
import simd

/// Split at the thread crest. This keeps intended contact with the mating
/// thread out of the score while still checking the shoulder and head.
struct ThreadSweep {
    let turn: ExplosionTurn
    let frame: ExplosionFrame
    private struct Band {
        var indices = [UInt32]()
        var low = Float.infinity
        var high = -Float.infinity
        var radius: Float = 0
        var tree: ExplosionTree?
    }
    private var bands = [Band(), Band()]

    init(_ mesh: PartSolid, turn: ExplosionTurn) throws {
        self.turn = turn
        let frame = ExplosionFrame(turn.axis, turn.center)
        self.frame = frame
        let points = mesh.vertices.map(frame.project)
        let radii = points.map { hypot($0.x, $0.y) }
        for k in stride(from: 0, to: mesh.indices.count, by: 3) {
            if k % 3072 == 0 { try Task.checkCancellation() }
            let face = mesh.indices[k...k + 2]
            let r = face.reduce(Float.zero) { max($0, radii[Int($1)]) }
            let i = r <= turn.radius * ExplosionTolerances.crestRadiusRatio ? 0 : 1
            bands[i].radius = max(bands[i].radius, r)
            bands[i].indices.append(contentsOf: face)
            for id in face {
                bands[i].low = min(bands[i].low, points[Int(id)].z)
                bands[i].high = max(bands[i].high, points[Int(id)].z + turn.axialTravel)
            }
        }
        for i in bands.indices where !bands[i].indices.isEmpty {
            let subset = PartSolid(vertices: mesh.vertices, indices: bands[i].indices)
            bands[i].tree = try ExplosionTree(subset)
        }
    }

    // Closest point of a projected face to the rotation axis.
    private func radialDistance(_ triangle: ExplosionTriangle) -> Float {
        func xy(_ p: ExplosionPoint) -> SIMD2<Float> {
            let v = frame.project(p)
            return [v.x, v.y]
        }
        let a = xy(triangle.a)
        let b = xy(triangle.b)
        let c = xy(triangle.c)
        func det(_ p: SIMD2<Float>, _ q: SIMD2<Float>) -> Float { p.x * q.y - p.y * q.x }
        let x = det(a, b)
        let y = det(b, c)
        let z = det(c, a)
        if min(x, y, z) > 0 || max(x, y, z) < 0 { return 0 }
        func edge(_ p: SIMD2<Float>, _ q: SIMD2<Float>) -> Float {
            let d = q - p
            let t = length_squared(d) > 0 ? min(1, max(0, -dot(p, d) / length_squared(d))) : 0
            return length(p + d * t)
        }
        return min(edge(a, b), edge(b, c), edge(c, a))
    }

    func intersects(_ obstacle: ExplosionTree, mate: Bool) throws -> Bool {
        for (i, band) in bands.enumerated() {
            guard let tree = band.tree, !mate || i != 0 else { continue }
            let a = turn.center + turn.axis * band.low
            let b = turn.center + turn.axis * band.high
            let pad = ExplosionPoint(repeating: band.radius)
            var last: Float = 0
            obstacle.query(low: simd_min(a, b) - pad, high: simd_max(a, b) + pad) { tri in
                if last >= 1 { return }
                let x = frame.project(tri.a).z
                let y = frame.project(tri.b).z
                let z = frame.project(tri.c).z
                if min(x, y, z) < band.high && max(x, y, z) > band.low
                    && radialDistance(tri) <= band.radius
                {
                    last = max(last, min(1, (max(x, y, z) - band.low) / turn.axialTravel))
                }
            }
            // A flush seat is contact at the start, not a collision later.
            guard last * turn.axialTravel > ExplosionTolerances.minimumSweepTravelMM else { continue }
            // The half-interval chord and axial travel bound motion from
            // the midpoint. Prune clear intervals and bisect the rest up to
            // a bounded number of samples. Score only confirmed intersections.
            let minimum = last / ExplosionTolerances.sweepDivisions
            func visit(_ mid: Float, _ half: Float) throws -> Bool {
                try Task.checkCancellation()
                let rotation = simd_quatf(angle: turn.angle * mid, axis: turn.axis)
                let shift = turn.center + turn.axis * (turn.axialTravel * mid)
                let moved = try ExplosionTree(refitting: tree) { shift + rotation.act($0 - turn.center) }
                if mid * turn.axialTravel > ExplosionTolerances.seatClearanceMM,
                    try moved.isWithinDistance(obstacle, tolerance: 0)
                {
                    return true
                }
                let arc = min(Float.pi, abs(turn.angle) * half)
                let bound = hypot(2 * band.radius * sin(arc / 2), half * turn.axialTravel)
                guard try moved.isWithinDistance(obstacle, tolerance: bound) else { return false }
                if half <= minimum || bound < ExplosionTolerances.sweepResolutionMM { return false }
                let h = half / 2
                return try visit(mid - h, h) || visit(mid + h, h)
            }
            if last == 1, try visit(1, 0) { return true }
            if try visit(last / 2, last / 2) { return true }
        }
        return false
    }
}
