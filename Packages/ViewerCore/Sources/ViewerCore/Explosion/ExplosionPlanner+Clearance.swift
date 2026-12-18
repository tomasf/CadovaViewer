import Foundation
import simd

extension ExplosionPlanner {
    /// Minimum travel that separates the two boxes along one coordinate.
    /// Require the same coordinate to separate both ends of a child motion,
    /// so linear interpolation keeps them apart throughout that interval.
    func clearance(_ i: Int, _ j: Int, _ axis: ExplosionPoint, stage: Int, waypoint: ExplosionPoint = .zero) -> Float {
        func at(_ id: Int, _ k: Int) -> ExplosionPoint {
            tracks[id][min(k, tracks[id].count - 1)]
        }
        let a = swept[i] ?? boxes[i], b = swept[j] ?? boxes[j]
        let start = at(j, stage) - at(i, stage) - waypoint
        let end = at(j, stage + 1) - at(i, stage + 1) - waypoint
        var best = Float.infinity
        for c in 0..<3 {
            let positive = b.high[c] - a.low[c] + separationGap + max(start[c], end[c])
            let negative = a.high[c] - b.low[c] + separationGap - min(start[c], end[c])
            if abs(axis[c]) < 1e-7 {
                if min(positive, negative) <= 0 { return 0 }
            } else {
                best = min(best, (axis[c] > 0 ? positive : negative) / abs(axis[c]))
            }
        }
        return max(0, best)
    }

    /// Compose child motion after both branches have been planned.
    mutating func composeTracks(for split: AssemblySplit, in partIndices: [Int], reserveClearance: Bool, opensSocket: Bool) {
        let count = partIndices.map { tracks[$0].count }.max()!
        var travel: Float = max(separationGap, split.releases.map(\.axialTravel).max() ?? 0)
        if split.orbit, let turn = split.releases.first {
            var box = boxes[turn.part]
            for k in 0..<3 where turn.axis[k] == 0 {
                box.low[k] = turn.center[k] - turn.radius * 1.2
                box.high[k] = turn.center[k] + turn.radius * 1.2
            }
            swept[turn.part] = box
            let span = length(boxes[turn.part].high - boxes[turn.part].low)
            for j in split.fixed {
                for t in tracks[j] { travel = max(travel, dot(t, split.axis) + separationGap + span) }
            }
        }
        var displacementKeyframes: [ExplosionPoint] = []
        for k in 0..<count {
            for i in split.moving {
                for j in split.fixed {
                    travel = max(travel, clearance(i, j, split.axis, stage: k, waypoint: split.waypoint ?? .zero))
                }
            }
            displacementKeyframes.append(split.axis * travel + (split.waypoint ?? .zero))
        }
        // Park an extracted part clear of later best-effort motions. Otherwise
        // each new exit can push the entire chain of earlier parts again.
        // Finish lifting a subassembly before turning its captive screws.
        let threaded = split.releases.contains { $0.axialTravel > 0 }
        if opensSocket || threaded || (reserveClearance && (split.moving.count == 1 || !split.releases.isEmpty)) {
            displacementKeyframes = Array(repeating: displacementKeyframes.last!, count: displacementKeyframes.count)
        }
        for i in split.moving {
            let child = tracks[i]
            tracks[i] = displacementKeyframes.indices.map { displacementKeyframes[$0] + child[min($0, child.count - 1)] }
        }
        for i in partIndices {
            if split.hasLeadIn {
                let axialTravel = split.releases.first { $0.part == i }?.axialTravel ?? 0
                let shift = split.moving.first == i ? split.waypoint : nil
                tracks[i].insert(shift ?? split.axis * axialTravel, at: 0)
            }
            tracks[i].insert(.zero, at: 0)
        }
    }
}
