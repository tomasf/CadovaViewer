import Foundation
import simd

struct ExplosionFrame {
    let axis, u, v: ExplosionPoint
    var center: ExplosionPoint
    init(_ axis: ExplosionPoint, _ center: ExplosionPoint) {
        self.axis = axis
        self.center = center
        u = normalize(cross(axis, abs(axis.z) < 0.9 ? [0, 0, 1] : [1, 0, 0]))
        v = cross(axis, u)
    }
    func project(_ p: ExplosionPoint) -> ExplosionPoint {
        let q = p - center
        return [dot(q, u), dot(q, v), dot(q, axis)]
    }
}

// Clip a moving triangle against the shadow of an obstacle triangle
// in the exit frame. A positive projected area blocks axial withdrawal.
private func overlap(_ a: ExplosionTriangle, _ b: ExplosionTriangle) -> Double {
    typealias V = SIMD3<Double>
    let p = V(b.a)
    let q = V(b.b)
    let r = V(b.c)
    let normal = normalize(cross(q - p, r - p))
    guard abs(normal.z) > 1e-10 else { return 0 }
    let sign: Double = normal.z > 0 ? 1 : -1
    var polygon = [V(a.a), V(a.b), V(a.c)]
    func clip(_ distance: (V) -> Double) -> Bool {
        var previous = polygon.last!
        var d = distance(previous)
        var result = [V]()
        for point in polygon {
            let e = distance(point)
            if (d > 0) != (e > 0) { result.append(previous + (point - previous) * (d / (d - e))) }
            if e > 0 { result.append(point) }
            previous = point
            d = e
        }
        polygon = result
        return polygon.count >= 3
    }
    func side(_ x: V, _ y: V) -> Bool { clip { sign * cross(y - x, $0 - x).z } }
    guard side(p, q), side(q, r), side(r, p), clip({ sign * dot(normal, p - $0) - 0.0001 }) else {
        return 0
    }
    var area = 0.0
    for i in 2..<polygon.count {
        area += abs(cross(polygon[i - 1] - polygon[0], polygon[i] - polygon[0]).z) / 2
    }
    return area
}

extension ExplosionPlanner {
    static func releaseAngle(radius: Double, score: (Double) throws -> Double) throws -> (
        angle: Double, cost: Double
    ) {
        let target = ExplosionTolerances.rimResolutionMM * 180 / (Double.pi * radius)
        var scale = 1
        while 1 / Double(scale) > target && scale <= Int.max / 1000 { scale *= 10 }
        var samples = [Int: Double]()
        var best = (angle: Double.infinity, cost: Double.infinity)
        func probe(_ tick: Int) throws -> Bool {
            try Task.checkCancellation()
            let angle = Double(tick) / Double(scale)
            let cost = try samples[tick] ?? score(angle)
            samples[tick] = cost
            if tick != 0 && (cost, abs(angle)) < (best.cost, abs(best.angle)) { best = (angle, cost) }
            return cost == 0
        }
        let coarse = 5 * scale
        for n in 1...18 {
            if try probe(n * coarse) || probe(-n * coarse) { return best }
        }
        _ = try probe(0)
        var width = coarse
        while width > 1 && Double(width) / Double(scale) > target {
            var intervals = [(Double, Int, Int)]()
            for (lo, cost) in samples where lo % width == 0 {
                if let high = samples[lo + width] {
                    intervals.append((min(cost, high), abs(lo + width / 2), lo))
                }
            }
            intervals.sort { $0 < $1 }
            let step = width == coarse ? scale : width / 10
            for (_, _, lo) in intervals.prefix(ExplosionTolerances.refinementIntervals) {
                for tick in stride(from: lo + step, to: lo + width, by: step) {
                    if try probe(tick) { return best }
                }
            }
            width = step
        }
        return best
    }

    func turnSplit(_ partIndices: [Int], _ t: ExplosionTurn, cost: Float) -> AssemblySplit {
        AssemblySplit(moving: [t.part], fixed: partIndices.filter { $0 != t.part }, axis: t.axis, cost: cost, releases: [t])
    }

    mutating func twist(_ partIndices: [Int], level: Int) throws -> AssemblySplit? {
        guard partIndices.count <= 12 else { return nil }
        var best: AssemblySplit?
        for i in partIndices where i != root && solids[i].indices.count <= 150000 {
            let rest = partIndices.filter { $0 != i }
            let mesh = solids[i]
            for d in directions {
                guard
                    rest.contains(where: {
                        !d.blockers[i].contains($0) && d.blockers[$0].contains(i)
                            && boxes[i].overlaps(boxes[$0])
                    })
                else { continue }
                let key = TwistKey(part: i, axis: d.axis)
                let f = ExplosionFrame(d.axis, boxes[i].center)
                var radii = Array(repeating: Float.zero, count: 24)
                for point in mesh.vertices {
                    let p = f.project(point)
                    let sector = Int((atan2(p.y, p.x) / Float.pi + 1) * 12) % 24
                    radii[sector] = max(radii[sector], hypot(p.x, p.y))
                }
                let radius = radii.max()!
                guard radius > 0, radii.min()! > radius * 0.99 else { continue }
                let cache: TwistScores
                if let existing = twistScores[key] {
                    cache = existing
                } else {
                    cache = TwistScores(symmetric: f.isRoundSleeve(mesh, radius: radius))
                    twistScores[key] = cache
                }
                let pitch = radius / 256
                let extent = 257
                func map(_ m: PartSolid) throws -> DepthMap {
                    try DepthMap(m, origin: f.center, axis: d.axis, pitch: pitch, clip: extent)
                }

                // A round press fit can be blocked at every angle. Retain
                // its axial pull as a best effort instead of adding a spin
                // or scattering a sleeve sideways through its shaft.
                if cache.symmetric {
                    var hits = 0
                    var original: DepthMap?
                    for j in rest {
                        if let count = cache.axial[j] {
                            hits += count
                            continue
                        }
                        let source = try original ?? map(mesh)
                        original = source
                        let count = try source.obstruction(map(solids[j]), tolerance: pitch * ExplosionTolerances.depthToleranceInCells)
                        cache.axial[j] = count
                        hits += count
                    }
                    let cost = Float(max(1, hits))
                    if cost < (best?.cost ?? .infinity) {
                        best = AssemblySplit(moving: [i], fixed: rest, axis: d.axis, cost: cost)
                    }
                    continue
                }

                // Only retain scores between stages. The larger grids and
                // trees live for this search, and are built on cache misses.
                var moving: DepthMap?
                var obstacles = [Int: DepthMap]()
                var buffer = [Float]()
                var trees = [Int: ExplosionTree]()
                let result = try Self.releaseAngle(radius: Double(radius)) { degrees in
                    let angle = Float(degrees * .pi / 180)
                    var hits = 0
                    var sampled = false
                    for j in rest {
                        if let count = cache.hits[degrees]?[j] {
                            hits += count
                            continue
                        }
                        if !sampled {
                            let source = try moving ?? map(mesh)
                            if moving == nil {
                                moving = source
                                buffer = Array(repeating: .infinity, count: (2 * extent + 1) * (2 * extent + 1))
                            }
                            try source.rotatedLow(angle, extent: extent, into: &buffer)
                            sampled = true
                        }
                        let obstacle = try obstacles[j] ?? map(solids[j])
                        obstacles[j] = obstacle
                        let count = obstacle.obstruction(rotatedLow: buffer, extent: extent, tolerance: pitch * ExplosionTolerances.depthToleranceInCells)
                        cache.hits[degrees, default: [:]][j] = count
                        hits += count
                    }
                    if hits > 0 { return Double(hits) }

                    // Verify potential exits against the original triangles.
                    var worst = 0.0
                    var points = [ExplosionPoint]()
                    for j in rest {
                        if let area = cache.areas[degrees]?[j] {
                            worst = max(worst, area)
                            continue
                        }
                        if points.isEmpty {
                            let q = simd_quatf(angle: angle, axis: d.axis)
                            points = mesh.vertices.map { f.project(f.center + q.act($0 - f.center)) }
                        }
                        let tree = try trees[j] ?? ExplosionTree(solids[j], transform: f.project)
                        trees[j] = tree
                        var area = 0.0
                        for k in stride(from: 0, to: mesh.indices.count, by: 3) {
                            if k % 3072 == 0 { try Task.checkCancellation() }
                            func point(_ j: Int) -> ExplosionPoint { points[Int(mesh.indices[k + j])] }
                            let a = ExplosionTriangle(a: point(0), b: point(1), c: point(2))
                            if abs(a.normal.z) < 1e-12 { continue }
                            var high = a.high
                            high.z = .infinity
                            tree.query(low: a.low, high: high) { area = max(area, overlap(a, $0)) }
                        }
                        cache.areas[degrees, default: [:]][j] = area
                        worst = max(worst, area)
                    }
                    return worst < 1e-12 ? 0 : worst / (worst + Double(pitch * pitch))
                }
                let t = ExplosionTurn(
                    part: i, level: level, center: f.center, axis: d.axis, radius: radius,
                    angle: Float(result.angle * .pi / 180), axialTravel: 0)
                if result.cost == 0 { return turnSplit(partIndices, t, cost: 0) }
                if Float(result.cost) < (best?.cost ?? .infinity)
                    || (Float(result.cost) == best?.cost && abs(t.angle) < abs(best?.releases.first?.angle ?? 0))
                {
                    best = turnSplit(partIndices, t, cost: Float(result.cost))
                }
            }
        }
        return best
    }
}

/// A complete cylinder or sleeve can only change its silhouette by the
/// faceting error. Check both end rings and the sides, including the bore.
/// A keyway, lug or helical flank must still reach the release search.
extension ExplosionFrame {
    func isRoundSleeve(_ mesh: PartSolid, radius: Float) -> Bool {
        let points = mesh.vertices.map(project)
        let epsilon = min(Float(0.001), radius * 0.0001)
        let zs = points.map(\.z)
        guard let bottom = zs.min(), let top = zs.max(), top - bottom > 2 * epsilon else { return false }
        let rs = points.map { hypot($0.x, $0.y) }
        guard let inner = rs.min() else { return false }
        var rings = Array(repeating: [Float](), count: 4)
        for i in points.indices {
            let p = points[i]
            guard p.z <= bottom + epsilon || p.z >= top - epsilon else { return false }
            if rs[i] <= epsilon { continue }
            guard rs[i] <= inner + epsilon || rs[i] >= radius - epsilon else { return false }
            let ring = (p.z <= bottom + epsilon ? 0 : 2) + (rs[i] >= radius - epsilon ? 0 : 1)
            rings[ring].append(atan2(p.y, p.x))
        }
        for (i, ring) in rings.enumerated() {
            if i % 2 == 1 && (inner <= epsilon || inner >= radius - epsilon) { continue }
            guard ring.count >= 24 else { return false }
            let angles = ring.sorted()
            var previous = angles.last! - 2 * .pi
            for a in angles {
                let r = i % 2 == 0 ? radius : inner
                if r * (1 - cos((a - previous) / 2)) > 0.005 { return false }
                previous = a
            }
        }
        var wall = false
        for k in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = Int(mesh.indices[k]), b = Int(mesh.indices[k + 1]), c = Int(mesh.indices[k + 2])
            if max(zs[a], zs[b], zs[c]) - min(zs[a], zs[b], zs[c]) <= epsilon { continue }
            wall = true
            if max(rs[a], rs[b], rs[c]) - min(rs[a], rs[b], rs[c]) > epsilon { return false }
            // No flat spanning a large chord of a ring.
            for (i, j) in [(a,b), (b,c), (c,a)] {
                let m = (points[i] + points[j]) / 2
                if rs[i] - hypot(m.x, m.y) > 0.005 { return false }
            }
        }
        return wall
    }
}

/// Local to one planner. Geometry and the rotation frame stay fixed within
/// a branch, but the set of obstacles shrinks as other parts are removed.
struct TwistKey: Hashable {
    let part: Int
    let axis: ExplosionPoint
}

final class TwistScores {
    let symmetric: Bool

    init(symmetric: Bool) {
        self.symmetric = symmetric
    }

    var axial = [Int: Int]()
    var areas = [Double: [Int: Double]]()
    var hits = [Double: [Int: Int]]()
}
