import simd

typealias ExplosionPoint = SIMD3<Float>

/// Sample both ends of each occupied ray. A part moving along the axis must
/// carry anything whose front is ahead of its trailing surface on that ray.
struct DepthMap {
    let left, bottom, right, top, width: Int
    var low, high: [Float]
    var layers: [[Float]] = []
    var populated = false

    init(
        _ mesh: PartSolid, origin: ExplosionPoint, axis: ExplosionPoint, pitch: Float, clip: Int? = nil, collectLayers: Bool = false
    ) throws {
        let u: ExplosionPoint = collectLayers ? [1, 0, 0] : normalize(cross(axis, abs(axis.z) < 0.9 ? [0, 0, 1] : [1, 0, 0]))
        let v = cross(axis, u)
        var lo = ExplosionPoint(repeating: .infinity)
        var hi = -lo
        let points = mesh.vertices.map { point in
            let p = point - origin
            let q = ExplosionPoint(dot(p, u) / pitch, dot(p, v) / pitch, dot(p, axis))
            lo = simd_min(lo, q)
            hi = simd_max(hi, q)
            return q
        }
        guard lo.x > -1e8, lo.y > -1e8, hi.x < 1e8, hi.y < 1e8 else { throw ProjectionError.range }
        left = max(Int(floor(lo.x)), -(clip ?? 100_000_000))
        bottom = max(Int(floor(lo.y)), -(clip ?? 100_000_000))
        right = min(Int(ceil(hi.x)), (clip ?? 100_000_000))
        top = min(Int(ceil(hi.y)), (clip ?? 100_000_000))
        width = max(0, right - left + 1)
        guard width <= 660, top - bottom <= 660 else { throw ProjectionError.range }
        low = Array(repeating: .infinity, count: width * max(0, top - bottom + 1))
        high = Array(repeating: -.infinity, count: low.count)
        if collectLayers { layers = Array(repeating: [], count: low.count) }
        if low.isEmpty { return }
        let indices = mesh.indices
        for i in stride(from: 0, to: indices.count - 2, by: 3) {
            if i % 3072 == 0 { try Task.checkCancellation() }
            let a = points[Int(indices[i])]
            let b = points[Int(indices[i + 1])]
            let c = points[Int(indices[i + 2])]
            let d = b - a
            let e = c - a
            let det = d.x * e.y - d.y * e.x
            guard abs(det) > 1e-10 else { continue }
            let x0 = max(left, Int(ceil(min(a.x, b.x, c.x))))
            let x1 = min(right, Int(floor(max(a.x, b.x, c.x))))
            let y0 = max(bottom, Int(ceil(min(a.y, b.y, c.y))))
            let y1 = min(top, Int(floor(max(a.y, b.y, c.y))))
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 {
                let dy = Float(y) - a.y
                for x in x0...x1 {
                    let dx = Float(x) - a.x
                    let s = (dx * e.y - dy * e.x) / det
                    let t = (dy * d.x - dx * d.y) / det
                    guard s >= -1e-6, t >= -1e-6, s + t <= 1.000001 else { continue }
                    let z = a.z + s * d.z + t * e.z
                    let k = (y - bottom) * width + x - left
                    low[k] = min(low[k], z)
                    high[k] = max(high[k], z)
                    if collectLayers { layers[k].append(z) }
                    populated = true
                }
            }
        }
    }

    // Keep every positive edge for strict planning. For a locked assembly
    // discount only the depth already shared on this ray. Keep a small
    // positive cost for separating a press fit, even if overlap only shrinks.
    func resistance(to other: Self, tolerance: Float, cropped: Bool = false) -> Float {
        let x0 = max(left, other.left), x1 = min(right, other.right)
        let y0 = max(bottom, other.bottom), y1 = min(top, other.top)
        guard x0 <= x1, y0 <= y1 else { return 0 }
        // An empty local crop does not invalidate the full silhouette.
        guard populated && other.populated else { return cropped ? 0 : .infinity }
        var cost: Float = 0
        for y in y0...y1 {
            var i = (y - bottom) * width + x0 - left
            var j = (y - other.bottom) * other.width + x0 - other.left
            for _ in x0...x1 {
                let depth = other.high[j] - low[i]
                if depth > tolerance {
                    // A nested interval may be a rail or cavity. Discount
                    // only when both endpoints lead the stationary ones.
                    let separating = low[i] > other.low[j] + tolerance
                        && high[i] > other.high[j] + tolerance
                    cost += separating ? tolerance : depth
                }
                i += 1
                j += 1
            }
        }
        return cost
    }
    func obstruction(_ other: Self, tolerance: Float, first: Bool = false, excludeRadius: Int = 0)
        -> Int
    {
        var hits = 0
        let x0 = max(left, other.left)
        let x1 = min(right, other.right)
        let y0 = max(bottom, other.bottom)
        let y1 = min(top, other.top)
        guard x0 <= x1, y0 <= y1 else { return 0 }
        guard populated && other.populated else { return 1 }
        for y in y0...y1 {
            var i = (y - bottom) * width + x0 - left
            var j = (y - other.bottom) * other.width + x0 - other.left
            for x in x0...x1 {
                if low[i] + tolerance < other.high[j]
                    && (excludeRadius == 0 || x * x + y * y > excludeRadius * excludeRadius)
                {
                    if first { return 1 }
                    hits += 1
                }
                i += 1
                j += 1
            }
        }
        return hits
    }
}

enum ProjectionError: Error { case range }

struct ExplosionDirection {
    let axis: ExplosionPoint
    var blockers: [[Int]]
    var costs: [[Int: Float]] = []

    static func project(_ solids: [PartSolid], scale: Float) throws -> [Self] {
        var axes: [ExplosionPoint] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        // Area-weighted normal votes recover tilted end caps in baked meshes.
        var votes: [Int: (normal: ExplosionPoint, area: Float, largest: Float)] = [:]
        for solid in solids {
            try Task.checkCancellation()
            let indices = solid.indices
            for i in stride(from: 0, to: indices.count - 2, by: 3) {
                let a = solid.vertices[Int(indices[i])]
                let b = solid.vertices[Int(indices[i + 1])]
                let c = solid.vertices[Int(indices[i + 2])]
                var n = cross(b - a, c - a)
                let area = length(n)
                guard area.isFinite, area > 0 else { continue }
                n /= area
                if (n.x, n.y, n.z) < (0, 0, 0) { n = -n }
                let key =
                    Int(round(n.x * 100)) * 50000 + Int(round(n.y * 100)) * 220 + Int(round(n.z * 100))
                // Use the largest face for direction so the first sliver in
                // a bin cannot skew the axis of a long threaded joint.
                var vote = votes[key] ?? (normal: n, area: Float.zero, largest: Float.zero)
                vote.area += area
                if area > vote.largest {
                    vote.normal = n
                    vote.largest = area
                }
                votes[key] = vote
            }
        }
        for (_, vote) in votes.sorted(by: { ($0.value.area, $0.key) > ($1.value.area, $1.key) }) {
            if axes.allSatisfy({ abs(dot($0, vote.normal)) < 0.9999 }) { axes.append(vote.normal) }
            if axes.count == 9 { break }
        }
        // Bound both depth buffers together to roughly 128 MiB per axis
        // even when every part spans the entire projection.
        let resolution = min(ExplosionTolerances.projectionCells, sqrt(ExplosionTolerances.projectionBudget / Float(solids.count)))
        let boxes = try solids.map { try ExplosionBox($0) }
        let pitch = scale / resolution
        var result: [Self] = []
        for axis in axes {
            let maps = try solids.map {
                try DepthMap($0, origin: solids[0].vertices[0], axis: axis, pitch: pitch)
            }
            var forward = Array(repeating: [Int](), count: maps.count)
            var reverse = forward
            var costs = Array(repeating: [Int: Float](), count: maps.count)
            var reversedCosts = costs
            // Re-sample narrow shared footprints on a cropped grid.
            // Limit mesh re-rasterization and normalize costs by cell area.
            var remaining = 8
            var refined = [Int: Float]()
            for i in maps.indices {
                try Task.checkCancellation()
                for j in maps.indices where i != j {
                    let a = maps[i], b = maps[j]
                    let x = max(a.left, b.left), y = max(a.bottom, b.bottom)
                    let w = min(a.right, b.right) - x, h = min(a.top, b.top) - y
                    guard w >= 0, h >= 0 else { continue }
                    let key = i * maps.count + j
                    if i < j, remaining > 0, min(w, h) <= 3, max(w, h) <= 64,
                       solids[i].indices.count + solids[j].indices.count < 120_000 {
                        remaining -= 1
                        let u = normalize(cross(axis, abs(axis.z) < 0.9 ? [0, 0, 1] : [1, 0, 0]))
                        let center = solids[0].vertices[0] + pitch * (Float(x + w / 2) * u + Float(y + h / 2) * cross(axis, u))
                        let fine = try [i, j].map {
                            try DepthMap(solids[$0], origin: center, axis: axis, pitch: pitch / 4, clip: 136)
                        }
                        let epsilon = pitch * ExplosionTolerances.depthToleranceInCells / 4
                        refined[key] = fine[0].resistance(to: fine[1], tolerance: epsilon, cropped: a.populated && b.populated) / 16
                        refined[j * maps.count + i] = fine[1].resistance(to: fine[0], tolerance: epsilon, cropped: a.populated && b.populated) / 16
                    }
                    let cost = refined[key] ?? a.resistance(to: b, tolerance: pitch * ExplosionTolerances.depthToleranceInCells)
                    guard cost > 0 else { continue }
                    costs[i][j] = boxes[i].captive(on: boxes[j], along: axis)
                        ? cost * ExplosionTolerances.transversePenalty : cost
                    reversedCosts[j][i] = boxes[j].captive(on: boxes[i], along: axis)
                        ? cost * ExplosionTolerances.transversePenalty : cost
                    forward[i].append(j)
                    reverse[j].append(i)
                }
            }
            result.append(Self(axis: axis, blockers: forward, costs: costs))
            result.append(Self(axis: -axis, blockers: reverse, costs: reversedCosts))
        }
        return result
    }
}

extension DepthMap {
    /// Rotate the sampling grid in the projection plane. Axial depths are
    /// unchanged by a twist. Use the least obstructive of four neighbours
    /// at a boundary so a narrow opening can reach the mesh verification.
    func rotatedLow(_ angle: Float, extent: Int, into buffer: inout [Float]) throws {
        let c = cos(angle), s = sin(angle)
        let side = 2 * extent + 1
        for y in -extent...extent {
            if y % 64 == 0 { try Task.checkCancellation() }
            let dx = Float(y) * s, dy = Float(y) * c
            var idx = (y + extent) * side
            for x in -extent...extent {
                let u = Int(floor(Float(x) * c + dx))
                let v = Int(floor(dy - Float(x) * s))
                if u >= left && u < right && v >= bottom && v < top {
                    let k = (v - bottom) * width + u - left
                    buffer[idx] = max(low[k], low[k+1], low[k+width], low[k+width+1])
                } else {
                    buffer[idx] = .infinity
                }
                idx += 1
            }
        }
    }

    func obstruction(rotatedLow: [Float], extent: Int, tolerance: Float) -> Int {
        guard populated else { return 0 }
        var hits = 0
        for y in bottom...top {
            var k = (y + extent) * (2 * extent + 1) + left + extent
            var j = (y - bottom) * width
            for _ in 0..<width {
                if rotatedLow[k] + tolerance < high[j] { hits += 1 }
                j += 1
                k += 1
            }
        }
        return hits
    }
}
