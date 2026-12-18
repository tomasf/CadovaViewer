import Foundation
import simd

extension ExplosionPlanner {
    private struct ThreadCandidate {
        var turn: ExplosionTurn
        var mate: Int
        var inferred: Bool
        var blocked: Bool
        var weight: Double
    }

    private mutating func hasThreadClearance(_ candidate: ThreadCandidate, among parts: [Int]) throws -> Bool {
        let turn = candidate.turn
        let entry = try threadCache.entry(for: turn, mate: candidate.mate, mesh: solids[turn.part])
        for obstacle in parts where obstacle != turn.part {
            let isMate = obstacle == candidate.mate
            if isMate && candidate.inferred { continue }
            if let hit = entry.collisions[obstacle] {
                if hit { return false }
                continue
            }
            let hit = try entry.sweep.intersects(tree(obstacle), mate: isMate)
            entry.collisions[obstacle] = hit
            if hit { return false }
        }
        return true
    }

    private mutating func threadCandidates(_ partIndices: [Int], level: Int) throws -> [ThreadCandidate] {
        var candidates = [ThreadCandidate]()
        for i in partIndices where i != root {
            let mesh = solids[i]
            for d in directions {
                let stops = d.blockers[i].filter { partIndices.contains($0) }
                guard stops.count == 1, let j = stops.first, d.blockers[j].contains(i) else { continue }
                let socket = sockets[i]
                if let socket, socket.mate != j || socket.axis != d.axis { continue }
                guard let f = threadFrame(mesh, axis: d.axis) else { continue }
                let moving = try traces(i, f)
                guard !moving.isEmpty else { continue }
                let fixed = try traces(j, f)
                for a in moving {
                    // A modelled thread always takes precedence, even if incompatible.
                    var mates = fixed
                    if let socket {
                        var bore = a
                        bore.high = socket.high
                        mates = [bore]
                    } else if fixed.isEmpty, let inferred = try embeddedMate(a, frame: f, screw: i, body: j) {
                        mates.append(inferred)
                    }
                    for b in mates {
                        let lead = (a.lead + b.lead) / 2
                        guard abs(a.lead / b.lead - 1) <= ExplosionTolerances.relativeLeadError,
                            max(a.inner, b.inner) < min(a.outer, b.outer),
                            fixed.isEmpty || Double(min(a.high, b.high) - max(a.low, b.low)) >= 0.5 * abs(lead)
                        else { continue }
                        let travel = b.high - a.low
                        let angle = Float(2 * Double.pi * Double(travel) / lead)
                        guard angle.isFinite else { continue }
                        // Outside the thread radius, a head must clear the plate.
                        let cells = ExplosionTolerances.threadRadiusCells
                        let pitch = max(a.outer, b.outer) / Float(cells)
                        let head = try DepthMap(mesh, origin: f.center, axis: d.axis, pitch: pitch, clip: cells * 2)
                        let body = try DepthMap(
                            solids[j], origin: f.center, axis: d.axis, pitch: pitch, clip: cells * 2)
                        let blocked =
                            head.obstruction(
                                body, tolerance: pitch * ExplosionTolerances.depthToleranceInCells,
                                first: true, excludeRadius: cells + 1) > 0
                        let turn = ExplosionTurn(
                            part: i, level: level, center: f.center, axis: d.axis, radius: a.outer, angle: angle,
                            axialTravel: travel)
                        candidates.append(
                            ThreadCandidate(
                                turn: turn, mate: j, inferred: fixed.isEmpty && socket == nil,
                                blocked: blocked, weight: min(a.weight, b.weight)))
                    }
                }
            }
        }
        return candidates.sorted {
            if $0.blocked != $1.blocked { return !$0.blocked }
            if $0.weight != $1.weight { return $0.weight > $1.weight }
            return $0.turn.axialTravel < $1.turn.axialTravel
        }
    }

    mutating func threaded(_ partIndices: [Int], level: Int) throws -> AssemblySplit? {
        let candidates = try threadCandidates(partIndices, level: level)
        guard let preferred = candidates.first else { return nil }

        // Batch only exits that are already open in this state. Disjoint swept
        // cylinders keep heads clear throughout both rotation and the free pull.
        var batch: [(candidate: ThreadCandidate, radius: Float)] = []
        var best: AssemblySplit?
        for candidate in candidates.prefix(while: { $0.blocked == preferred.blocked }) {
            if candidate.blocked && !candidate.inferred { continue }
            let t = candidate.turn
            if let first = batch.first, first.candidate.turn.axis != t.axis { continue }
            let radius = solids[t.part].vertices.reduce(Float.zero) {
                max($0, length(cross($1 - t.center, t.axis)))
            }
            guard
                batch.allSatisfy({ item in
                    let other = item.candidate
                    return other.turn.part != candidate.mate && other.mate != t.part
                        && length(cross(other.turn.center - t.center, t.axis)) > radius + item.radius
                })
            else { continue }
            guard try hasThreadClearance(candidate, among: partIndices) else { continue }
            if best == nil { best = turnSplit(partIndices, t, cost: 0) }
            if !candidate.blocked { batch.append((candidate, radius)) }
        }
        if batch.count > 1 {
            let releases = batch.map { $0.candidate.turn }
            let moving = releases.map(\.part)
            return AssemblySplit(
                moving: moving, fixed: partIndices.filter { !moving.contains($0) },
                axis: releases[0].axis, cost: 0, releases: releases)
        }
        return best
    }
}
