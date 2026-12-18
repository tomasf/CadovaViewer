import Foundation
import simd

extension ExplosionPlanner {
    struct AssemblySplit {
        let moving, fixed: [Int]
        let axis: ExplosionPoint
        let cost: Float
        var releases: [ExplosionTurn] = []
        var relaxed = false
        var waypoint: ExplosionPoint?
        var shifts: [Int: ExplosionPoint] = [:]
        var orbit = false
        var captive = false
        var compound: Bool { !releases.isEmpty && waypoint != nil }
        var hasLeadIn: Bool { waypoint != nil || !releases.isEmpty }
    }

    /// Record only a few example external blockers per axis. Local part
    /// indices cannot be shown directly after sorting and partitioning.
    mutating func recordDecision(_ split: AssemblySplit, level: Int) {
        let method = split.captive ? "rotate in captive channel" : split.relaxed ? "least obstruction" : split.releases.isEmpty ? "clear slide" : "rotation"
        let fixed = Set(split.fixed)
        func label(_ axis: ExplosionPoint) -> String {
            String(format: "(%.2f %.2f %.2f)", axis.x, axis.y, axis.z)
        }
        let candidates = directions.map { direction in
            var obstacles = Set<Int>()
            for i in split.moving {
                for j in direction.blockers[i] where fixed.contains(j) { obstacles.insert(sourceIDs[j]) }
            }
            return label(direction.axis) + " → " + String(describing: Array(obstacles.sorted().prefix(3)))
        }
        let moved = split.moving.map { sourceIDs[$0] }
        let summary = "Parts \(moved) · \(method) \(label(split.axis)) · cost \(split.cost)"
        let detail = summary + "\nAxes → blockers (first three) " + candidates.joined(separator: "  ")
        decisions.append("Stage \(level + 1) · " + detail)
        if split.captive { return }
        var stage = level + 1
        if !split.shifts.isEmpty {
            stage += 1
            decisions.append("Stage \(stage) · release \(moved)")
        }
        if split.compound {
            stage += 1
            decisions.append("Stage \(stage) · shift \(moved)")
        }
        if split.hasLeadIn {
            stage += 1
            decisions.append("Stage \(stage) · withdraw \(moved)")
        }
        if !split.shifts.isEmpty { decisions.append("Stage \(stage + 1) · restore neighbours") }
    }

    func linearRelease(_ partIndices: [Int], preferredAxis: ExplosionPoint?, candidates: [ExplosionDirection]? = nil) throws -> AssemblySplit? {
        let members = Set(partIndices)
        var best: AssemblySplit?
        for direction in candidates ?? directions {
            try Task.checkCancellation()
            for seed in partIndices {
                var moving = [seed]
                var seen: Set<Int> = [seed]
                var index = 0
                while index < moving.count && moving.count <= partIndices.count / 2 {
                    for j in direction.blockers[moving[index]]
                    where members.contains(j) && seen.insert(j).inserted {
                        moving.append(j)
                    }
                    index += 1
                }
                guard moving.count <= partIndices.count / 2 else { continue }
                let fixed = partIndices.filter { !seen.contains($0) }
                var travel: Float = separationGap
                for i in moving {
                    for j in fixed {
                        travel = max(travel, clearance(i, j, direction.axis, stage: 0))
                    }
                }
                let deviation = preferredAxis.map { 1 - abs(dot($0, direction.axis)) } ?? 0
                let cost = travel + separationGap * (Float(moving.count - 1) + 5 * deviation)
                if cost < (best?.cost ?? .infinity) {
                    best = AssemblySplit(moving: moving, fixed: fixed, axis: direction.axis, cost: cost)
                }
            }
        }
        return best
    }

    /// Preserve rigid and helical constraints before considering overlap.
    mutating func chooseSplit(_ partIndices: [Int], level: Int,
                              preferredAxis: ExplosionPoint?) throws -> AssemblySplit? {
        guard !directions.isEmpty else { return nil }
        if let slide = try linearRelease(partIndices, preferredAxis: preferredAxis) { return slide }
        let rings = try openRims(partIndices)
        var turn: AssemblySplit?
        do {
            if let screw = try threaded(partIndices, level: level) { return screw }
            if let arc = arcRelease(partIndices, rings: rings, level: level) { return arc }
            turn = try twist(partIndices, level: level)
            // A round sleeve has a known axial guide even with an interference fit.
            if let turn, turn.cost == 0 || turn.releases.isEmpty { return turn }
        } catch ProjectionError.range {
            // Local raster exceeds the memory budget. Existing projections
            // still provide obstruction estimates. Propagate cancellation.
        }
        approximate = true
        guard let slide = try leastBlockedExit(partIndices) else { return turn }
        if partIndices.count > 16, !rings.isEmpty,
           let stack = try stackExit(partIndices, rings: rings, limit: slide.cost) { return stack }
        do {
            return try recover(partIndices, turn: turn, slide: slide)
        } catch ProjectionError.range {
            return turn ?? slide
        }
    }
}
