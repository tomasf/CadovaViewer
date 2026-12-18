import Foundation
import simd

/// A thin annular sector. Its bounds are off-centre, so fit the circle
/// through two distant rim points and the point farthest from their chord.
struct OpenRim {
    let k: Int
    let center, axis: ExplosionPoint
    let radius, inner, gap, mid: Float

    init?(_ solid: PartSolid, box: ExplosionBox) {
        let size = box.high - box.low
        let k = (0..<3).min { size[$0] < size[$1] }!
        let u = (k + 1) % 3, v = (k + 2) % 3
        let width = min(size[u], size[v])
        guard width > 0, size[k] <= 0.18 * width, width >= 0.7 * size.max() else { return nil }
        let points = solid.vertices.map { SIMD2<Float>($0[u], $0[v]) }
        let origin = SIMD2<Float>(box.center[u], box.center[v])
        let a = points.max { distance_squared($0, origin) < distance_squared($1, origin) }!
        let b = points.max { distance_squared($0, a) < distance_squared($1, a) }!
        let d = b - a
        func height(_ p: SIMD2<Float>) -> Float { abs(d.x * (p.y - a.y) - d.y * (p.x - a.x)) }
        let e = points.max { height($0) < height($1) }! - a
        let det = 2 * (d.x * e.y - d.y * e.x)
        guard abs(det) > 1e-8 else { return nil }
        let m = length_squared(d), n = length_squared(e)
        let c = a + SIMD2<Float>(m * e.y - n * d.y, n * d.x - m * e.x) / det
        var lo = Float.infinity, hi: Float = 0
        for p in points {
            let r = distance(p, c)
            lo = min(lo, r)
            hi = max(hi, r)
        }
        guard lo >= 0.35 * hi, hi <= 0.56 * size.max() else { return nil }
        var angles = points.map { atan2($0.y - c.y, $0.x - c.x) }.sorted()
        angles.append(angles[0] + 2 * .pi)
        var opening: Float = 0, middle: Float = 0
        for (x, y) in zip(angles, angles.dropFirst()) where y - x > opening {
            opening = y - x
            middle = (x + y) / 2
        }
        guard (1.6...2.9).contains(opening) else { return nil }
        var pivot = box.center, normal = ExplosionPoint.zero
        pivot[u] = c.x
        pivot[v] = c.y
        normal[k] = 1
        self.k = k
        axis = normal
        center = pivot
        radius = hi
        inner = lo
        gap = opening
        mid = middle
    }

    func radial(_ angle: Float) -> ExplosionPoint {
        var p = ExplosionPoint.zero
        p[(k + 1) % 3] = cos(angle)
        p[(k + 2) % 3] = sin(angle)
        return p
    }

    func transverse(_ point: ExplosionPoint) -> ExplosionPoint {
        var p = point - center
        p[k] = 0
        return p
    }

    func open(_ solid: PartSolid) -> Bool {
        let out = radial(mid), limit = cos(gap * 0.42)
        return !solid.vertices.contains {
            let p = transverse($0), r = length(p)
            return r > 0.35 * radius && dot(p, out) > r * limit
        }
    }

    func channel(_ solid: PartSolid, box: ExplosionBox) -> Bool {
        var inside = false, outside = false
        for p in solid.vertices where p[k] >= box.low[k] && p[k] <= box.high[k] {
            let r = length(transverse(p))
            inside = inside || r < inner
            outside = outside || r > radius
        }
        return inside && outside
    }
}

extension ExplosionPlanner {
    mutating func openRims(_ ids: [Int]) throws -> [Int: OpenRim] {
        var result = [Int: OpenRim]()
        for i in ids {
            try Task.checkCancellation()
            if inspectedRims.insert(i).inserted { rims[i] = OpenRim(solids[i], box: boxes[i]) }
            result[i] = rims[i]
        }
        return result
    }

    func arcRelease(_ ids: [Int], rings: [Int: OpenRim], level: Int) -> AssemblySplit? {
        guard ids.count <= 16 else { return nil }
        func span(_ i: Int) -> Float { length(boxes[i].high - boxes[i].low) }
        for i in ids.sorted(by: { (rings[$0]?.radius ?? 0) > (rings[$1]?.radius ?? 0) }) {
            guard let r = rings[i], i != root else { continue }
            let box = boxes[i], rest = ids.filter { $0 != i }
            let hosts = rest.filter { box.overlaps(boxes[$0]) && span($0) > 2.6 * r.radius && r.open(solids[$0]) }
            guard !hosts.isEmpty else { continue }
            func turn(_ part: Int, _ angle: Float, delay: Int = 0) -> ExplosionTurn {
                ExplosionTurn(part: part, level: level + delay, center: r.center, axis: r.axis,
                              radius: r.radius, angle: angle, axialTravel: 0)
            }
            // Peel the nearest insert out of the open sector before the next one.
            var nearby = [(Int, Float)]()
            for j in rest where span(j) < r.radius * 0.8 {
                let delta = r.transverse(boxes[j].center)
                if length(delta) > r.inner && length(delta) < r.radius &&
                    abs(boxes[j].center[r.k] - r.center[r.k]) < r.radius {
                    nearby.append((j, atan2(dot(delta, r.radial(r.mid + .pi / 2)), dot(delta, r.radial(r.mid)))))
                }
            }
            if nearby.count + hosts.count == rest.count, hosts.contains(where: { $0 == root }),
               let (j, angle) = nearby.min(by: { abs($0.1) < abs($1.1) }) {
                return AssemblySplit(moving: [j], fixed: ids.filter { $0 != j }, axis: r.radial(r.mid),
                                     cost: 0, releases: [turn(j, -angle)], relaxed: true, orbit: true)
            }
            for d in directions where abs(dot(d.axis, r.axis)) > 0.99999 {
                let blockers = rest.filter { d.blockers[i].contains($0) }
                guard blockers.count == 1, let h = blockers.first, hosts.contains(h) else { continue }
                let others = rest.filter { $0 != h && box.overlaps(boxes[$0]) }
                if !others.isEmpty {
                    // Carry the collar with its housing and ease the peripheral
                    // inserts inwards until the housing has passed.
                    let external = rest.filter { $0 != h && d.blockers[h].contains($0) }
                    if h != root, !external.isEmpty, external.allSatisfy({ span($0) < r.radius * 0.8 }) {
                        var shifts = [Int: ExplosionPoint]()
                        for j in external {
                            let delta = r.transverse(boxes[j].center)
                            if length(delta) > 0 { shifts[j] = normalize(delta) * (-r.radius * 0.012) }
                        }
                        if shifts.count == external.count && !external.contains(where: { $0 == root }) {
                            return AssemblySplit(moving: [i, h], fixed: rest.filter { $0 != h }, axis: d.axis,
                                                 cost: 0, relaxed: true, shifts: shifts)
                        }
                    }
                    // Shift the shaft with its passengers to clear the inside rim.
                    let shaft = others[0], guide = boxes[shaft]
                    guard others.count == 1, rings[shaft] == nil, guide.high[r.k] - guide.low[r.k] > r.radius * 0.5
                    else { continue }
                    let angle = r.gap * 0.992, side = r.radial(r.mid + angle / 2)
                    var shifts = [Int: ExplosionPoint]()
                    for j in rest where j != h && rings[j] == nil && guide.overlaps(boxes[j]) {
                        shifts[j] = side * (r.radius * 0.007)
                    }
                    guard !shifts.keys.contains(where: { $0 == root }) else { continue }
                    return AssemblySplit(moving: [i], fixed: rest, axis: d.axis, cost: 0,
                                         releases: [turn(i, angle, delay: 1)], relaxed: true,
                                         waypoint: side * (r.radius * 0.024), shifts: shifts)
                }
                if rest.count == 1 && r.channel(solids[h], box: box) {
                    return AssemblySplit(moving: [i], fixed: rest, axis: d.axis, cost: 0,
                                         releases: [turn(i, .pi)], relaxed: true, captive: true)
                }
                let angle = r.gap * 0.86
                return AssemblySplit(moving: [i], fixed: rest, axis: d.axis, cost: 0,
                                     releases: [turn(i, angle)], relaxed: true,
                                     waypoint: r.radial(r.mid + angle / 2) * (r.radius * 0.16))
            }
        }
        return nil
    }
}

extension ExplosionPlanner {
    // Keep a locked stack together until it has passed the opening.
    // Remove weak edges in ascending cost and retry the ordinary closure.
    func stackExit(_ ids: [Int], rings: [Int: OpenRim], limit: Float) throws -> AssemblySplit? {
        let active = Set(ids)
        var best: AssemblySplit?
        for d in directions where !d.costs.isEmpty {
            let edges: [(Int, Int, Float)] = ids.flatMap { i in
                d.blockers[i].filter { active.contains($0) }.map { (i, $0, d.costs[i][$0] ?? Float.infinity) }
            }.sorted { $0.2 < $1.2 }
            var lo = 0, hi = edges.count
            var choice: AssemblySplit?
            while lo < hi {
                let m = (lo + hi) / 2
                guard edges[m].2 < (best?.cost ?? limit) else { hi = m; continue }
                var test = d
                for (i, j, _) in edges[...m] { test.blockers[i].removeAll { $0 == j } }
                if let split = try linearRelease(ids, preferredAxis: nil, candidates: [test]) {
                    choice = split
                    hi = m
                } else {
                    lo = m + 1
                }
            }
            guard let split = choice, split.moving.count > 1 else { continue }
            let moving = Set(split.moving)
            var cost: Float = 0
            for (i, j, value) in edges where moving.contains(i) && !moving.contains(j) { cost += value }
            guard cost < (best?.cost ?? limit) else { continue }
            var axis = split.axis
            for i in split.fixed {
                guard let rim = rings[i], dot(rim.radial(rim.mid), axis) > 0.98,
                      moving.contains(where: { boxes[$0].overlaps(boxes[i]) }) else { continue }
                let mean = split.moving.reduce(Float.zero) { $0 + dot(boxes[$1].center - rim.center, rim.axis) }
                axis = normalize(rim.radial(rim.mid) + rim.axis * (mean < 0 ? -0.12 : 0.12))
                break
            }
            best = AssemblySplit(moving: split.moving, fixed: split.fixed, axis: axis, cost: cost, relaxed: true)
        }
        return best
    }
}
