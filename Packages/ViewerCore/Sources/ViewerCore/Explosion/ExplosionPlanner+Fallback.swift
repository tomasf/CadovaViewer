import Foundation
import simd

extension ExplosionPlanner {
    // A locked branch can still separate in stages. Rank individual exits
    // by integrated obstruction, then retry exact planning on the remainder.
    // Reuse the original projections and ignore parts already removed.
    func leastBlockedExit(_ partIndices: [Int]) throws -> AssemblySplit? {
        let active = Set(partIndices)
        var best: (cost: Float, travel: Float, id: Int, axis: ExplosionPoint)?
        for direction in directions where !direction.costs.isEmpty {
            try Task.checkCancellation()
            for i in partIndices where i != root {
                var cost: Float = 0
                for j in direction.blockers[i] where active.contains(j) {
                    cost += direction.costs[i][j] ?? .infinity
                    if cost > (best?.cost ?? .infinity) { break }
                }
                guard cost.isFinite, cost <= (best?.cost ?? .infinity) else { continue }
                var travel = separationGap
                for j in partIndices where i != j {
                    travel = max(travel, clearance(i, j, direction.axis, stage: 0))
                }
                if let best, cost == best.cost && travel >= best.travel { continue }
                best = (cost, travel, i, direction.axis)
            }
        }
        guard let exit = best else { return nil }
        let fixed = partIndices.filter { $0 != exit.id }
        let axis = try peelingAxis(exit.axis, moving: exit.id, fixed: fixed)
        return AssemblySplit(moving: [exit.id], fixed: fixed, axis: axis, cost: exit.cost, relaxed: true)
    }

    mutating func applyFallback(to partIndices: [Int]) throws {
        approximate = true
        let offsets = try Self.layout(partIndices.map { boxes[$0] })
        let anchor = partIndices.firstIndex(where: { $0 == root }).map { offsets[$0] } ?? .zero
        for (id, offset) in zip(partIndices, offsets) { tracks[id].append(offset - anchor) }
    }

    /// Assign each pair one separating coordinate. Ordering by original center
    /// and then index keeps each coordinate's constraints acyclic even for ties.
    static func layout(_ boxes: [ExplosionBox]) throws -> [ExplosionPoint] {
        try Task.checkCancellation()
        let sizes = boxes.map { $0.high - $0.low }
        let centers = boxes.map { ($0.low + $0.high) / 2 }
        let separationGap = max(0.001, sizes.map { length($0) }.sorted()[boxes.count / 2] * 0.22)
        var offsets = Array(repeating: ExplosionPoint.zero, count: boxes.count)
        // Bound pair storage by recursively separating spatial halves.
        if boxes.count > 256 {
            let extent =
                centers.dropFirst().reduce(centers[0], simd_max)
                - centers.dropFirst().reduce(centers[0], simd_min)
            let axis = (0..<3).max { extent[$0] < extent[$1] }!
            let order = boxes.indices.sorted { centers[$0][axis] < centers[$1][axis] }
            let mid = order.count / 2
            let left = order[..<mid]
            let right = order[mid...]
            for group in [left, right] {
                let moves = try layout(group.map { boxes[$0] })
                for (i, move) in zip(group, moves) { offsets[i] = move }
            }
            let end = left.map { boxes[$0].high[axis] + offsets[$0][axis] }.max()!
            let start = right.map { boxes[$0].low[axis] + offsets[$0][axis] }.min()!
            let shift = max(0, end + separationGap - start) / 2
            for i in left { offsets[i][axis] -= shift }
            for i in right { offsets[i][axis] += shift }
            return offsets
        }

        struct Edge {
            let a, b, axis: Int
            let need: Float
        }
        var edges: [Edge] = []
        for i in boxes.indices {
            for j in 0..<i {
                let delta = centers[i] - centers[j]
                let span = (sizes[i] + sizes[j]) / 2
                let need = span + separationGap - simd_abs(delta)
                func score(_ k: Int) -> Float {
                    need[k] <= separationGap ? need[k] - separationGap : need[k] / sqrt(span[k] + separationGap)
                }
                let k = (0..<3).min { score($0) < score($1) }!
                let (a, b) = delta[k] < 0 ? (i, j) : (j, i)
                edges.append(Edge(a: a, b: b, axis: k, need: need[k]))
            }
        }
        // Share motion between neighbours before resolving residuals in order.
        for _ in 0..<24 {
            try Task.checkCancellation()
            var largest: Float = 0
            for edge in edges {
                let k = edge.axis
                let d = edge.need + offsets[edge.a][k] - offsets[edge.b][k]
                guard d > 0 else { continue }
                offsets[edge.a][k] -= d / 2
                offsets[edge.b][k] += d / 2
                largest = max(largest, d)
            }
            if largest < separationGap * 0.001 { break }
        }
        for k in 0..<3 {
            let ordered = edges.filter { $0.axis == k }.sorted {
                (centers[$0.a][k], $0.a) < (centers[$1.a][k], $1.a)
            }
            for edge in ordered {
                offsets[edge.b][k] = max(offsets[edge.b][k], offsets[edge.a][k] + edge.need)
            }
        }
        return offsets
    }
}
