import Foundation
import simd

// Scoped to one planner with immutable meshes. Stage and remaining parts
// do not affect a pairwise test, but the mating surface exemption does.
struct ThreadCache {
    fileprivate struct TraceKey: Hashable {
        let part: Int
        let center, axis: ExplosionPoint
    }

    private struct SweepKey: Hashable {
        let part, mate: Int
        let center, axis: ExplosionPoint
        let radius, angle, travel: Float
    }

    final class SweepEntry {
        let sweep: ThreadSweep
        var collisions = [Int: Bool]()

        init(_ sweep: ThreadSweep) {
            self.sweep = sweep
        }
    }

    fileprivate var traces = [TraceKey: [ThreadTrace]]()
    private var sweeps = [SweepKey: SweepEntry]()

    mutating func entry(for turn: ExplosionTurn, mate: Int, mesh: PartSolid) throws -> SweepEntry {
        let key = SweepKey(
            part: turn.part, mate: mate, center: turn.center, axis: turn.axis,
            radius: turn.radius, angle: turn.angle, travel: turn.axialTravel)
        if let entry = sweeps[key] { return entry }
        let entry = try SweepEntry(ThreadSweep(mesh, turn: turn))
        sweeps[key] = entry
        return entry
    }
}

extension ExplosionPlanner {
    mutating func traces(_ part: Int, _ frame: ExplosionFrame) throws -> [ThreadTrace] {
        let key = ThreadCache.TraceKey(part: part, center: frame.center, axis: frame.axis)
        if let result = threadCache.traces[key] { return result }
        let result = try ThreadTrace.find(solids[part], frame: frame)
        threadCache.traces[key] = result
        return result
    }
}

struct ThreadTrace {
    var low = Float.infinity, high = -Float.infinity
    var inner = Float.infinity, outer: Float = 0
    var weight: Double = 0, sum: Double = 0
    var sectors = 0
    var lead: Double { sum / weight }

    static func find(_ mesh: PartSolid, frame: ExplosionFrame) throws -> [Self] {
        let turn = 2 * Double.pi
        let sectorCount = ExplosionTolerances.sectorCount
        let points = mesh.vertices.map { vertex -> (Float, Double, Float) in
            let p = frame.project(vertex)
            return (hypot(p.x, p.y), atan2(Double(p.y), Double(p.x)), p.z)
        }
        var bins = [Int: Self]()
        let indices = mesh.indices
        // A helical edge advances by the signed lead per revolution.
        // The two meshes need not share a starting phase.
        for k in indices.indices {
            if k % 8192 == 0 { try Task.checkCancellation() }
            let i = Int(indices[k])
            let j = Int(indices[k % 3 == 2 ? k - 2 : k + 1])
            guard i < j else { continue }
            let (radius, theta, z) = points[i]
            let (other, phi, end) = points[j]
            guard radius > 0, abs(radius - other) <= radius * ExplosionTolerances.relativeRadiusError else { continue }
            var angle = phi - theta
            if angle > .pi { angle -= turn }
            if angle < -.pi { angle += turn }
            guard ExplosionTolerances.threadEdgeAngles.contains(abs(angle)) else { continue }
            let lead = Double(end - z) * turn / angle
            guard abs(lead) >= Double(radius) * ExplosionTolerances.minimumLeadRatio,
                abs(lead) <= Double(radius) * ExplosionTolerances.maximumLeadRatio, lead.isFinite
            else { continue }
            let key = (lead < 0 ? -1 : 1) * (100000 + Int(floor(log(abs(lead)) * 40 + 0.5)))
            var bin = bins[key] ?? Self()
            bin.low = min(bin.low, z, end)
            bin.high = max(bin.high, z, end)
            bin.inner = min(bin.inner, radius)
            bin.outer = max(bin.outer, radius)
            bin.weight += abs(angle)
            bin.sum += lead * abs(angle)
            for a in [theta, theta + angle / 2, phi] {
                bin.sectors |= 1 << (Int((a / turn + 1.5) * Double(sectorCount)) % sectorCount)
            }
            bins[key] = bin
        }
        let found = bins.values.filter {
            $0.weight >= ExplosionTolerances.minimumRevolutions * turn
                && $0.sectors == ExplosionTolerances.allSectorsMask
                && Double($0.high - $0.low) >= ExplosionTolerances.minimumThreadSpan * abs($0.lead)
                && $0.outer - $0.inner >= ExplosionTolerances.minimumThreadDepth * $0.outer
        }
        // Suppress diagonal edges that mimic a second, steeper helix.
        return found.filter { a in
            !found.contains { b in
                b.weight > 2 * a.weight && max(a.inner, b.inner) < min(a.outer, b.outer)
            }
        }.sorted { $0.lead < $1.lead }
    }
}

extension ExplosionTree {
    /// Pair surface crossings so empty space inside a housing stays empty.
    fileprivate func intervals(
        at origin: ExplosionPoint, along axis: ExplosionPoint,
        bounds: ExplosionBox
    ) -> [ClosedRange<Float>] {
        let center = dot(bounds.center - origin, axis)
        let extent = length(bounds.high - bounds.low) + 1
        let start = origin + axis * (center - extent)
        let end = origin + axis * (center + extent)
        var hits: [Float] = []
        query(low: simd_min(start, end), high: simd_max(start, end)) { triangle in
            let u = triangle.b - triangle.a
            let v = triangle.c - triangle.a
            let h = cross(axis, v)
            let determinant = dot(u, h)
            guard abs(determinant) > 1e-10 else { return }
            let delta = origin - triangle.a
            let s = dot(delta, h) / determinant
            let q = cross(delta, u)
            let t = dot(axis, q) / determinant
            guard s >= 0, t >= 0, s + t <= 1 else { return }
            hits.append(dot(v, q) / determinant)
        }
        var depths: [Float] = []
        for z in hits.sorted() where z - (depths.last ?? -.infinity) > ExplosionTolerances.crossingSeparationMM {
            depths.append(z)
        }
        guard depths.count.isMultiple(of: 2) else { return [] }
        return stride(from: 1, to: depths.count, by: 2).map { depths[$0 - 1]...depths[$0] }
    }
}

extension ExplosionPlanner {
    /// Infer a socket only where both the screw core and the receiving
    /// solid occupy the same material within the helical span.
    mutating func embeddedMate(
        _ trace: ThreadTrace, frame: ExplosionFrame,
        screw: Int, body: Int
    ) throws -> ThreadTrace? {
        // When both exits are blocked, the shortest path could drag the
        // head through the shank. Only infer a socket facing the head.
        let middle = (trace.low + trace.high) / 2
        var shoulder: Float = 0
        for vertex in solids[screw].vertices {
            let p = frame.project(vertex)
            if hypot(p.x, p.y) > trace.outer * ExplosionTolerances.shoulderRadiusRatio { shoulder += p.z - middle }
        }
        guard shoulder >= 0 else { return nil }
        let offset = (frame.u * 0.31 + frame.v * 0.17) * trace.inner
        var mate = trace
        mate.high = -.infinity
        for point in [frame.center - offset, frame.center + offset] {
            let core = try tree(screw).intervals(at: point, along: frame.axis, bounds: boxes[screw])
            let spans = try tree(body).intervals(at: point, along: frame.axis, bounds: boxes[body])
            var exit = -Float.infinity
            for span in spans {
                for shaft in core {
                    let lo = max(trace.low, span.lowerBound, shaft.lowerBound)
                    let hi = min(trace.high, span.upperBound, shaft.upperBound)
                    if hi - lo > ExplosionTolerances.minimumEngagementMM { exit = max(exit, span.upperBound) }
                }
            }
            guard exit.isFinite else { return nil }
            mate.high = max(mate.high, exit)
        }
        return mate
    }
}

extension ExplosionPlanner {
    func threadFrame(_ mesh: PartSolid, axis: ExplosionPoint) -> ExplosionFrame? {
        var f = ExplosionFrame(axis, .zero)
        var low = ExplosionPoint(repeating: .infinity)
        var high = -low
        for p in mesh.vertices {
            let q = f.project(p)
            low = simd_min(low, q)
            high = simd_max(high, q)
        }
        let size = high - low
        guard min(size.x, size.y) >= ExplosionTolerances.minimumThreadAspect * max(size.x, size.y) else { return nil }
        let mid = (low + high) / 2
        f.center = f.u * mid.x + f.v * mid.y
        return f
    }

    // Nominal-diameter smooth bores often omit the internal thread.
    // Only bind a ring spanning the threaded tip, never a clearance hole.
    private func socketFace(_ mesh: PartSolid, frame: ExplosionFrame, trace: ThreadTrace) throws -> Float? {
        var low = Float.infinity
        var high = -Float.infinity
        var sectors = 0
        let count = ExplosionTolerances.sectorCount
        for (index, vertex) in mesh.vertices.enumerated() {
            if index % 8192 == 0 { try Task.checkCancellation() }
            let p = frame.project(vertex)
            guard abs(hypot(p.x, p.y) / trace.outer - 1) <= ExplosionTolerances.socketRadiusError else { continue }
            low = min(low, p.z)
            high = max(high, p.z)
            let phase = atan2(p.y, p.x) / (2 * Float.pi) + 1.5
            sectors |= 1 << (Int(phase * Float(count)) % count)
        }
        guard sectors == ExplosionTolerances.allSectorsMask, low < trace.low,
            high > trace.low + Float(abs(trace.lead)) / 2, high <= trace.high + ExplosionTolerances.socketEndErrorMM
        else { return nil }
        return high
    }

    mutating func bindSockets() throws {
        for index in directions.indices {
            let d = directions[index]
            for i in solids.indices where sockets[i] == nil {
                let hosts = solids.indices.filter { j in
                    boxes[i].overlaps(boxes[j]) && !d.blockers[i].contains(j) && d.blockers[j].contains(i)
                }
                guard !hosts.isEmpty, let frame = threadFrame(solids[i], axis: d.axis) else { continue }
                search: for trace in try traces(i, frame) {
                    for j in hosts {
                        guard let high = try socketFace(solids[j], frame: frame, trace: trace),
                            try traces(j, frame).isEmpty
                        else { continue }
                        sockets[i] = (j, d.axis, high)
                        // A slide may carry both parts, but cannot split this joint.
                        for k in directions.indices {
                            for (a, b) in [(i, j), (j, i)] {
                                if !directions[k].blockers[a].contains(b) { directions[k].blockers[a].append(b) }
                                directions[k].costs[a][b] = .infinity
                            }
                        }
                        break search
                    }
                }
            }
        }
    }
}
