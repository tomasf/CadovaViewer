import Foundation
import simd

/// Sample occupied intervals, keeping cavities and separate walls distinct.
/// Only constructed for finalists after the ordinary exits have failed.
struct RecoveryField {
    let pitch, volume, area: Float
    let left, bottom, width: Int
    let rays: [[Float]]
    let points: [ExplosionPoint]

    init(_ solid: PartSolid, box: ExplosionBox) throws {
        let size = box.high - box.low
        let pitch = size.max() / 72
        guard pitch > 0 else { throw ProjectionError.range }
        let map = try DepthMap(solid, origin: .zero, axis: [0, 0, 1], pitch: pitch, collectLayers: true)
        self.pitch = pitch
        left = map.left
        bottom = map.bottom
        width = map.width
        var layers = map.layers
        var spans = [(cell: Int, high: Float, end: Float)]()
        var total: Float = 0
        for k in layers.indices where !layers[k].isEmpty {
            let sorted = layers[k].sorted()
            let ray = sorted.indices.compactMap { j in
                j == 0 || sorted[j] - sorted[j - 1] > pitch * 1e-5 ? sorted[j] : nil
            }
            layers[k] = ray
            for j in stride(from: 1, to: ray.count, by: 2) {
                total += ray[j] - ray[j - 1]
                spans.append((k, ray[j], total))
            }
        }
        guard total > 0, total.isFinite else { throw ProjectionError.range }
        rays = layers
        volume = total * pitch * pitch
        area = length_squared(size)
        // Stratification by occupied length avoids bias towards dense triangles.
        var samples = [ExplosionPoint]()
        var j = 0
        for i in 0..<512 {
            let d = total * ((Float(i) + 0.5) / 512)
            while spans[j].end < d { j += 1 }
            let (k, high, end) = spans[j]
            samples.append([Float(left + k % width) * pitch, Float(bottom + k / width) * pitch, high - (end - d)])
        }
        points = samples
    }

    func contains(_ point: ExplosionPoint) -> Bool {
        let x = (point.x / pitch).rounded() - Float(left)
        let y = (point.y / pitch).rounded() - Float(bottom)
        guard x >= 0, x < Float(width), y >= 0, y < Float(rays.count / width) else { return false }
        let ray = rays[Int(y) * width + Int(x)]
        for j in stride(from: 1, to: ray.count, by: 2) where point.z > ray[j - 1] && point.z < ray[j] {
            return true
        }
        return false
    }

    /// Probe the smaller part in the other part's rest frame. Count only
    /// increases above the lowest overlap seen so far, including re-entry.
    func resistance(to other: Self, move: ExplosionPlanner.AssemblySplit, travel: Float, delta: ExplosionPoint) -> Float {
        let reverse = volume > other.volume
        let probe = reverse ? other : self
        let target = reverse ? self : other
        let turn = move.releases.first
        var offset = ExplosionPoint.zero
        var rotation = simd_quatf(angle: 0, axis: move.axis)
        var allowance = Int.max, peak = 0
        func visit() {
            var count = 0
            for point in probe.points {
                var p = reverse ? point - offset : point
                if let turn { p = turn.center + rotation.act(p - turn.center) }
                if !reverse { p += offset }
                if target.contains(p) { count += 1 }
            }
            allowance = min(allowance, count)
            peak = max(peak, count - allowance)
        }
        visit()
        if let turn {
            let n = max(1, Int(ceil(abs(turn.angle) * 12)))
            for k in 1...n {
                let angle = turn.angle * Float(k) / Float(n)
                rotation = simd_quatf(angle: reverse ? -angle : angle, axis: move.axis)
                visit()
            }
        }
        func segment(to end: ExplosionPoint) {
            let start = offset
            let steps = Int(min(96, max(8, ceil(48 * distance(start, end) / sqrt(probe.area)))))
            // Include closest approach even when a thin wall lies between ticks.
            let path = end - start
            let t = dot(delta - start, path) / length_squared(path)
            for k in 1...steps {
                if t > Float(k - 1) / Float(steps), t < Float(k) / Float(steps) {
                    offset = start + path * t
                    visit()
                }
                offset = start + (end - start) * (Float(k) / Float(steps))
                visit()
            }
        }
        if let waypoint = move.waypoint { segment(to: waypoint) }
        segment(to: move.axis * travel + (move.waypoint ?? .zero))
        return Float(peak) * probe.volume / (Float(probe.points.count) * probe.area)
    }
}

extension ExplosionPlanner {
    private mutating func field(_ i: Int) throws -> RecoveryField {
        if let cached = recoveryFields[i] { return cached }
        let result = try RecoveryField(solids[i], box: boxes[i])
        recoveryFields[i] = result
        return result
    }

    private mutating func score(_ move: AssemblySplit) throws -> Float {
        let i = move.moving[0], box = boxes[i]
        let pivot = move.releases.first.map { distance(box.center, $0.center) } ?? 0
        var peak: Float = 0, total: Float = 0, hits: Float = 0
        for j in move.fixed {
            try Task.checkCancellation()
            let other = boxes[j], delta = other.center - box.center
            let span = (length(box.high - box.low) + length(other.high - other.low)) / 2
            let radius = span + 2 * pivot + length(move.waypoint ?? .zero)
            let axial = dot(delta, move.axis)
            guard axial + radius > 0, length(delta - move.axis * max(0, axial)) <= radius else { continue }
            let moving = try field(i), fixed = try field(j)
            let cost = moving.resistance(to: fixed, move: move, travel: axial + radius, delta: delta)
            if cost > 0 { hits += 1 }
            peak = max(peak, cost)
            total += cost
        }
        return peak + total * 0.1 + hits * separationGap * 0.0001
    }

    // A transverse pull on a flush sleeve must carry its concentric
    // inserts. Split that subassembly after it clears the outside contact.
    private func guidedExit(_ ids: [Int], _ slide: AssemblySplit) -> AssemblySplit? {
        let i = slide.moving[0], a = boxes[i]
        let nested = ids.filter { abs(boxes[$0].center - a.center).max() < 0.005 }
        for j in nested where j != i {
            let gap = a.high - boxes[j].high
            for k in 0..<3 where abs(gap[k]) < 0.005 {
                let x = gap[(k + 1) % 3], y = gap[(k + 2) % 3]
                guard min(abs(x), abs(y)) > 0.005, x * y > 0 else { continue }
                guard abs(slide.axis[k]) < 0.1, nested.count < ids.count,
                      !nested.contains(where: { $0 == root }),
                      let d = directions.first(where: { $0.axis == slide.axis && !$0.costs.isEmpty })
                else { return slide }
                let fixed = ids.filter { !nested.contains($0) }
                // Only carry inserts when they add no new external blockers.
                let existing = Set(d.blockers[i])
                for part in nested {
                    for other in fixed where d.blockers[part].contains(other) {
                        guard existing.contains(other), d.costs[part][other]?.isFinite == true else { return slide }
                    }
                }
                return AssemblySplit(moving: nested, fixed: fixed, axis: slide.axis, cost: slide.cost, relaxed: true)
            }
        }
        return nil
    }

    mutating func recover(_ ids: [Int], turn: AssemblySplit?, slide: AssemblySplit) throws -> AssemblySplit {
        guard ids.count <= 16 else { return turn ?? slide }
        if let guided = guidedExit(ids, slide) { return turn ?? guided }
        var best = slide
        var low = try score(slide)
        func consider(_ move: AssemblySplit) throws {
            let cost = try score(move)
            if cost < low { best = move; low = cost }
        }
        if let turn { try consider(turn) }

        // Prefer blockers whose removal opens another exit on the next split.
        let active = Set(ids)
        var alternatives = [(id: Int, axis: ExplosionPoint, rank: Float, opens: Bool)]()
        for i in ids where i != root && ids.count >= 3 {
            var rank = Float.infinity, axis = ExplosionPoint.zero
            for d in directions where !d.costs.isEmpty {
                var cost: Float = 0
                for j in d.blockers[i] where active.contains(j) { cost += d.costs[i][j] ?? .infinity }
                if cost < rank { rank = cost; axis = d.axis }
            }
            guard rank.isFinite else { continue }
            let unlocks = ids.contains { k in
                k != i && k != root && directions.contains { d in
                    d.blockers[k].contains(i) && d.blockers[k].allSatisfy { $0 == i || !active.contains($0) }
                }
            }
            alternatives.append((i, axis, unlocks ? rank / 2 : rank, unlocks))
        }
        // Even zero sampled overlap can hide a thin wall. Prefer a shallow
        // removal that gives another part a projection-clear exit next.
        alternatives.sort { $0.rank < $1.rank }
        if let candidate = alternatives.first(where: { $0.opens }),
           !alternatives.contains(where: { $0.opens && $0.id == best.moving[0] }) {
            let i = candidate.id
            let fixed = ids.filter { $0 != i }
            let axis = try peelingAxis(candidate.axis, moving: i, fixed: fixed)
            let move = AssemblySplit(moving: [i], fixed: fixed, axis: axis, cost: candidate.rank, relaxed: true)
            let cost = try score(move)
            if cost <= low + length(boxes[i].high - boxes[i].low) / 500 {
                // A lateral detour can hit a guide that the straight pull clears.
                return move
            }
        }
        if low > 0 {
            for (i, axis, rank, _) in alternatives.filter({ $0.id != slide.moving[0] }).prefix(2) {
                let fixed = ids.filter { $0 != i }
                let exit = try peelingAxis(axis, moving: i, fixed: fixed)
                try consider(AssemblySplit(moving: [i], fixed: fixed, axis: exit, cost: rank, relaxed: true))
            }
        }
        guard low > 0, best.releases.isEmpty, best.relaxed else { return best }
        let seed = best, box = boxes[best.moving[0]]
        let scale = (box.high - box.low).min()
        var trial = seed
        for d in directions.prefix(6) where abs(dot(d.axis, seed.axis)) <= 0.9 {
            trial.waypoint = d.axis * (scale * 0.4)
            try consider(trial)
        }
        if let shift = best.waypoint, low > 0 {
            for factor: Float in [0.5, 1.5] {
                trial.waypoint = shift * factor
                try consider(trial)
            }
        }
        return best
    }
}
