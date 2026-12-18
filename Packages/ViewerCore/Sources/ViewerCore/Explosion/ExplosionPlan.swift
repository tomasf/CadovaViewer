import Foundation
import simd

/// Signed angle in radians about a world-space unit axis. Axial travel
/// in millimetres is zero for a twist lock and nonzero for a screw.
struct ExplosionTurn: Sendable, Codable {
    let part: Int, level: Int
    let center, axis: ExplosionPoint
    let radius, angle, axialTravel: Float
}

/// Absolute world-space rigid motions. Independent branches play concurrently.
public struct ExplosionPlan: Sendable, Codable {
    let tracks: [[ExplosionPoint]]
    let stageEndProgress: [Float]
    let rotationalReleases: [ExplosionTurn]
    /// Stationary part in input order, if the assembly has a root.
    public let rootIndex: Int?
    /// True for inferred rotations, relaxed exits or a box layout.
    public let approximate: Bool

    public let decisions: [String]

    /// Input order defines the indices returned by offsets and transforms.
    /// Coordinates are world millimetres. Reuse the plan for every viewport.
    public init(solids: [PartSolid]) throws {
        // Canonical geometry order keeps ties stable across export order.
        // Round to microns so exporter noise rarely changes a tie.
        let keys = try solids.map { solid -> [Float] in
            let box = try ExplosionBox(solid)
            return [box.low.x, box.low.y, box.low.z, box.high.x, box.high.y, box.high.z,
                    Float(solid.indices.count)].map { ($0 * 1000).rounded() }
        }
        let order = solids.indices.sorted { keys[$0].lexicographicallyPrecedes(keys[$1]) }
        var planner = try ExplosionPlanner(order.map { solids[$0] })
        planner.sourceIDs = order
        let result = try planner.solve(Array(solids.indices))
        var restored = planner.tracks
        for (local, original) in order.enumerated() { restored[original] = planner.tracks[local] }
        tracks = restored
        rotationalReleases = planner.rotationalReleases.map {
            ExplosionTurn(part: order[$0.part], level: $0.level, center: $0.center, axis: $0.axis,
                          radius: $0.radius, angle: $0.angle, axialTravel: $0.axialTravel)
        }
        rootIndex = planner.root.map { order[$0] }
        decisions = planner.decisions
        approximate = planner.approximate
        stageEndProgress = ExplosionTimeline.boundaries(
            tracks: tracks, rotationalReleases: rotationalReleases, usesRelaxedExits: result.usedRelaxedExit)
    }
}
