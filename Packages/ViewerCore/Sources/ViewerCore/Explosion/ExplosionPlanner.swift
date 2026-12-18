import Foundation
import simd

struct ExplosionBox {
    func overlaps(_ other: Self, _ tolerance: Float = 0) -> Bool {
        simd_max(low - other.high, other.low - high).max() <= tolerance
    }
    var center: ExplosionPoint { (low + high) / 2 }
    var low = ExplosionPoint(repeating: .infinity)
    var high = ExplosionPoint(repeating: -.infinity)

    init(_ solid: PartSolid) throws {
        guard !solid.vertices.isEmpty else { throw ProjectionError.range }
        for point in solid.vertices {
            guard point.x.isFinite, point.y.isFinite, point.z.isFinite else {
                throw ProjectionError.range
            }
            low = simd_min(low, point)
            high = simd_max(high, point)
        }
    }
}

/// Short-lived planning state. Trees and contact scores belong to this
/// branch and are discarded when the immutable ExplosionPlan is returned.
struct ExplosionPlanner {
    let solids: [PartSolid]
    var inspectedRims = Set<Int>()
    var rims = [Int: OpenRim]()
    var swept = [Int: ExplosionBox]()
    var recoveryFields = [Int: RecoveryField]()
    var trees = [Int: ExplosionTree]()
    var threadCache = ThreadCache()
    var twistScores = [TwistKey: TwistScores]()
    var root: Int?
    var sockets = [Int: (mate: Int, axis: ExplosionPoint, high: Float)]()
    var rotationalReleases = [ExplosionTurn]()
    let boxes: [ExplosionBox]
    let separationGap: Float
    var tracks: [[ExplosionPoint]]
    var directions: [ExplosionDirection] = []
    var decisions = [String]()
    var sourceIDs: [Int]
    var approximate = false

    private typealias Partition = (axis: Int, left: [Int], right: [Int])
    private var cut: Partition?
    private let depth: Int

    init(_ solids: [PartSolid], depth: Int = 0) throws {
        sourceIDs = Array(solids.indices)
        self.depth = depth
        self.solids = solids
        boxes = try solids.map { try ExplosionBox($0) }
        tracks = Array(repeating: [.zero], count: solids.count)
        let sizes = boxes.map { length($0.high - $0.low) }.sorted()
        separationGap = sizes.isEmpty ? 0 : max(0.001, sizes[sizes.count / 2] * ExplosionTolerances.gapFraction)
        let indices = solids.reduce(0) { $0 + $1.indices.count }
        let large = solids.count > (depth == 0 ? 96 : 32) || indices > 3 * ExplosionTolerances.partitionTriangles
        if depth < 16 && (large || solids.count >= 4),
           let cut = try Self.partition(boxes, clusterGap: large ? nil : separationGap) {
            self.cut = cut
            return
        }
        guard solids.count > 1, solids.count <= ExplosionTolerances.detailedParts,
            indices <= 3 * ExplosionTolerances.detailedTriangles,
            solids.allSatisfy({
                !$0.indices.isEmpty && $0.indices.count % 3 == 0
                    && ($0.indices.max() ?? 0) < $0.vertices.count
            })
        else {
            // Avoid mesh allocation for oversized scenes. For very large lists
            // also avoid a quadratic pass just to select the anchor.
            func score(_ i: Int) -> (Int, Float) {
                let size = boxes[i].high - boxes[i].low
                let count = boxes.count > 512 ? 0 : boxes.filter { boxes[i].overlaps($0, separationGap / 9) }.count
                return (count, size.x * size.y * size.z)
            }
            let scores = boxes.indices.map(score)
            root = boxes.indices.max { scores[$0] < scores[$1] }
            return
        }
        root = try structuralRoot()
        do {
            directions = try ExplosionDirection.project(solids, scale: max(sizes.last!, 1e-6))
            try bindSockets()
        } catch ProjectionError.range {
            // Excessive coordinate range: use the same layout as oversized models.
        }
    }

    /// A clear plane lets us plan each side at its own resolution. Prefer
    /// balanced cuts so remapping indices and tracks stays near O(n log n).
    private static func partition(_ boxes: [ExplosionBox], clusterGap: Float?) throws -> Partition? {
        let n = boxes.count
        var best: (axis: Int, order: [Int], cut: Int, imbalance: Int)?
        for axis in 0..<3 {
            try Task.checkCancellation()
            let order = boxes.indices.sorted { boxes[$0].low[axis] < boxes[$1].low[axis] }
            var high = -Float.infinity
            for k in 1..<n {
                high = max(high, boxes[order[k - 1]].high[axis])
                guard high <= boxes[order[k]].low[axis] else { continue }
                // Recognise spatial modules only across a genuine gap.
                // Both sides must contain a close pair, never lone hardware.
                if let gap = clusterGap {
                    guard k >= 2, n - k >= 2, boxes[order[k]].low[axis] - high > gap else { continue }
                    func hasContact(_ ids: ArraySlice<Int>) -> Bool {
                        ids.contains { i in ids.contains { j in i != j && boxes[i].overlaps(boxes[j], gap / 9) } }
                    }
                    guard hasContact(order.prefix(k)), hasContact(order.dropFirst(k)) else { continue }
                }
                let imbalance = abs(n - 2 * k)
                if imbalance < (best?.imbalance ?? Int.max) {
                    best = (axis, order, k, imbalance)
                }
            }
        }
        guard let best else { return nil }
        return (best.axis, Array(best.order.prefix(best.cut)), Array(best.order.dropFirst(best.cut)))
    }

    /// Separate the branches before running their local stages concurrently.
    /// Reserve enough space for every subsequent key, including rotating heads.
    private mutating func solveBranches(_ cut: Partition, level: Int) throws -> BranchResult {
        var result = BranchResult()
        let (axis, left, right) = cut
        let anchorLeft = left.count >= right.count
        var edges = [Float]()
        for (index, group) in [left, right].enumerated() {
            var child = try ExplosionPlanner(group.map { solids[$0] }, depth: depth + 1)
            child.sourceIDs = group.map { sourceIDs[$0] }
            let branch = try child.solve(Array(group.indices), level: level + 1)
            if index == (anchorLeft ? 0 : 1), let local = child.root { root = group[local] }
            decisions += child.decisions
            result.include(branch)
            approximate = approximate || child.approximate
            var rotationBounds = [Int: Float]()
            for t in child.rotationalReleases {
                let id = group[t.part]
                rotationalReleases.append(ExplosionTurn(part: id, level: t.level, center: t.center, axis: t.axis,
                                           radius: t.radius, angle: t.angle, axialTravel: t.axialTravel))
                rotationBounds[id] = 2 * solids[id].vertices.reduce(Float.zero) {
                    max($0, length(cross($1 - t.center, t.axis)))
                }
            }
            let sign: Float = index == 0 ? 1 : -1
            var edge = -Float.infinity
            for (local, id) in group.enumerated() {
                let face = sign > 0 ? boxes[id].high[axis] : -boxes[id].low[axis]
                let displacement = child.tracks[local].map { sign * $0[axis] }.max()!
                edge = max(edge, face + displacement + (rotationBounds[id] ?? 0))
                tracks[id] = child.tracks[local]
            }
            edges.append(edge)
        }
        var shift = ExplosionPoint.zero
        shift[axis] = (anchorLeft ? 1 : -1) * max(separationGap, edges[0] + edges[1] + separationGap)
        for id in anchorLeft ? right : left {
            tracks[id] = tracks[id].map { $0 + shift }
        }
        for id in solids.indices { tracks[id].insert(.zero, at: 0) }
        return result
    }

    /// Only ancestors of a relaxed exit need to reserve later clearance.
    /// A sibling's decision must not affect an independent branch.
    struct BranchResult {
        var usedRelaxedExit = false

        mutating func include(_ child: BranchResult) {
            usedRelaxedExit = usedRelaxedExit || child.usedRelaxedExit
        }
    }

    mutating func solve(_ partIndices: [Int], level: Int = 0,
                        preferredAxis: ExplosionPoint? = nil) throws -> BranchResult {
        try Task.checkCancellation()
        guard partIndices.count > 1 else { return BranchResult() }
        if let cut {
            decisions.append("Stage \(level + 1) · clear plane on axis \(cut.axis) · modules \(cut.left.count) + \(cut.right.count)")
            return try solveBranches(cut, level: level)
        }
        guard var split = try chooseSplit(partIndices, level: level, preferredAxis: preferredAxis) else {
            decisions.append("Stage \(level + 1) · box fallback")
            try applyFallback(to: partIndices)
            return BranchResult()
        }
        var result = BranchResult(usedRelaxedExit: split.relaxed)
        if split.moving.contains(where: { $0 == root }) {
            split = AssemblySplit(moving: split.fixed, fixed: split.moving, axis: -split.axis, cost: split.cost, relaxed: split.relaxed)
        }
        recordDecision(split, level: level)
        if !split.releases.isEmpty {
            rotationalReleases += split.releases
            approximate = true
        }
        let childStart = rotationalReleases.count
        if split.captive {
            for i in partIndices { tracks[i].append(.zero) }
            return result
        }
        let stages = split.compound ? 3 : split.hasLeadIn ? 2 : 1
        let next = level + stages + (split.shifts.isEmpty ? 0 : 2)
        if !split.hasLeadIn {
            result.include(try solve(split.moving, level: next))
        }
        let opensSocket = rotationalReleases[childStart...].contains { $0.axialTravel > 0 }
        let preferred = split.hasLeadIn ? split.axis : nil
        result.include(try solve(split.fixed, level: next, preferredAxis: preferred))
        composeTracks(for: split, in: partIndices, reserveClearance: result.usedRelaxedExit, opensSocket: opensSocket)
        if split.compound {
            for i in partIndices { tracks[i].insert(.zero, at: 0) }
        }
        if !split.shifts.isEmpty {
            for i in partIndices {
                let delta = split.shifts[i] ?? .zero
                let end = tracks[i][stages]
                tracks[i].insert(end, at: stages)
                for k in 0...stages { tracks[i][k] += delta }
                tracks[i].insert(.zero, at: 0)
            }
        }
        return result
    }
}
