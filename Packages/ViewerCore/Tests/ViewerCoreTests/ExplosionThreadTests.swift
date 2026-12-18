import Foundation
import SceneKit
import Testing
import simd

@testable import ViewerCore

struct ExplosionThreadTests {
    @Test func sweptContactBetweenLegacySamples() throws {
        // An off-axis lug meets a pin at 1/8 revolution. The old poses
        // (1/16, 0.37, 0.73 and 1) all miss it.
        let unit = cube(0)
        func lug(_ center: ExplosionPoint) -> PartSolid {
            PartSolid(vertices: unit.vertices.map { center + ($0 - 0.5) * 0.1 }, indices: unit.indices)
        }
        let t = ExplosionTurn(part: 0, level: 0, center: .zero, axis: [0, 0, 1],
                              radius: 1, angle: 4 * .pi, axialTravel: 2)
        let sweep = try ThreadSweep(lug([5, 0, 0]), turn: t)
        let d = 5 / sqrt(Float(2))
        #expect(try sweep.intersects(ExplosionTree(lug([d, d, 0.125])), mate: false))
        #expect(try !sweep.intersects(ExplosionTree(lug([d, d, 0.625])), mate: false))
    }

    private func fixture(_ file: String) throws -> [PartSolid] {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/Explosion")
        let model = try ModelData(url: fixtures.appendingPathComponent(file + ".3mf"), includeEdges: false)
        return model.parts.compactMap(\.capSolid)
    }

    @Test func screwsInUncutStock() throws {
        let unit = cube(0)
        for (file, lead) in [("m4", Float(0.7)), ("left", Float(-3))] {
            let screw = try fixture(file)[0]
            for (bottom, top) in [(Float(4), Float(12)), (-4, 7), (0, 12), (0, 16)] {
                let body = PartSolid(vertices: unit.vertices.map {
                    $0 * ExplosionPoint(24, 24, top - bottom) + ExplosionPoint(-10, -13, bottom)
                }, indices: unit.indices)
                let plan = try ExplosionPlan(solids: [screw, body])
                let turn = try #require(plan.rotationalReleases.first)
                #expect(turn.part == 0)
                #expect(turn.axis.z > 0.999)
                #expect(abs(turn.axialTravel - top) < 0.03)
                #expect(abs(turn.angle * lead / (2 * .pi) - top) < 0.04)
            }
        }
    }

    @Test func emptyChamberIsNotAThreadedSocket() throws {
        let unit = cube(0)
        let outer = unit.vertices.map { $0 * 30 - ExplosionPoint(15, 15, 8) }
        let inner = unit.vertices.map { $0 * 20 - ExplosionPoint(10, 10, 3) }
        let shell = PartSolid(vertices: outer + inner,
                              indices: unit.indices + unit.indices.reversed().map { $0 + 8 })
        let plan = try ExplosionPlan(solids: [fixture("m4")[0], shell])
        #expect(plan.rotationalReleases.allSatisfy { $0.axialTravel == 0 })
    }

    @Test func independentScrewsTurnTogether() throws {
        let pair = try fixture("m4")
        let delta = ExplosionPoint(18, 0, 0)
        let second = PartSolid(vertices: pair[0].vertices.map { $0 + delta }, indices: pair[0].indices)
        let tile = pair[1]
        let plate = PartSolid(vertices: tile.vertices + tile.vertices.map { $0 + delta },
                              indices: tile.indices + tile.indices.map { $0 + UInt32(tile.vertices.count) })
        let plan = try ExplosionPlan(solids: [pair[0], second, plate])
        #expect(plan.rootIndex == 2)
        #expect(plan.rotationalReleases.map(\.level) == [0, 0])
        #expect(Set(plan.rotationalReleases.map(\.part)) == [0, 1])
    }

    @Test func mixedAssembly() throws {
        let parts = try fixture("mixed")
        try #require(parts.count == 14)
        let plan = try ExplosionPlan(solids: parts)
        #expect(plan.rootIndex == 0)
        #expect(Set(plan.rotationalReleases.map(\.part)) == Set(1...12))
        #expect(Set(plan.rotationalReleases.map(\.level)) == [1])
        for t in plan.rotationalReleases {
            let lead: Float = t.part.isMultiple(of: 2) ? -3 : 0.7
            #expect(abs(t.angle * lead / (2 * .pi) - 12) < 0.04)
            #expect(abs(t.axialTravel - 12) < 0.03)
        }
        let lifted = plan.offsets(at: try #require(plan.stageEndProgress.first))
        #expect(lifted[13].z > 0)
        #expect(lifted[0...12].allSatisfy { $0 == .zero })
        #expect(plan.offsets(at: 1)[0] == .zero)
    }

    @Test func mixedMotionSequence() throws {
        let plan = try ExplosionPlan(solids: fixture("mixed"))
        let ends = plan.stageEndProgress
        try #require(ends.count == 3)

        // Guard lift, threaded withdrawal, then straight pull. The two
        // thread profiles have slightly different measured engagement.
        let guardHeights: [Float] = [0, 14.767, 18.534, 18.534]
        for stage in ends.indices {
            let start = stage == 0 ? 0 : ends[stage - 1]
            for sample in 1...16 {
                let fraction = Float(sample) / 16
                let pose = plan.transforms(at: start + fraction * (ends[stage] - start))
                let lift = guardHeights[stage] + fraction * (guardHeights[stage + 1] - guardHeights[stage])
                #expect(abs(pose[13].columns.3.z - lift) < 0.01)
                #expect(pose[0] == matrix_identity_float4x4)
                for part in 1...12 {
                    let left = part.isMultiple(of: 2)
                    let depth: Float = left ? 12 : 11.988
                    let heights: [Float] = [0, 0, depth, 15.767]
                    let z = heights[stage] + fraction * (heights[stage + 1] - heights[stage])
                    #expect(abs(pose[part].columns.3.z - z) < 0.01)
                    // Signed total radians from the original fixture motion.
                    let turn: Float = left ? -25.12945 : 107.57134
                    let angle = turn * min(z / depth, 1)
                    let axis = SIMD4<Float>(cos(angle), sin(angle), 0, 0)
                    #expect(distance(pose[part].columns.0, axis) < 0.02)
                }
            }
        }
    }

    @Test func partitionedAssembliesKeepLocalThreads() throws {
        let parts = try fixture("mixed")
        var solids = [PartSolid]()
        for copy in 0..<8 {
            let offset = ExplosionPoint(Float(copy * 100), 0, 0)
            for part in parts {
                solids.append(PartSolid(vertices: part.vertices.map { $0 + offset }, indices: part.indices))
            }
        }
        let plan = try ExplosionPlan(solids: solids)
        let expected = solids.indices.filter { (1...12).contains($0 % parts.count) }
        #expect(Set(plan.rotationalReleases.map(\.part)) == Set(expected))
        let root = try #require(plan.rootIndex)
        for end in plan.stageEndProgress { #expect(plan.offsets(at: end)[root] == .zero) }
    }

    @Test func threadExtraction() throws {
        for (file, lead) in [("m4", Float(0.7)), ("left", Float(-3))] {
            let original = try fixture(file)
            try #require(original.count == 2)
            for phase: Float in [0, 37, file == "left" ? 90 : 180] {
                let tilt = simd_quatf(angle: phase == 0 ? 0 : 0.39, axis: [0, 1, 0])
                let shift = ExplosionPoint(35, -10, 9)
                let solids = original.enumerated().map { i, mesh in
                    let rotation = simd_quatf(angle: i == 0 ? phase * .pi / 180 : 0, axis: [0, 0, 1])
                    return PartSolid(
                        vertices: mesh.vertices.map { tilt.act(rotation.act($0)) + shift }, indices: mesh.indices)
                }
                let plan = try ExplosionPlan(solids: solids)
                let t = try #require(plan.rotationalReleases.first)
                #expect(t.part == 0)
                #expect(abs(t.axialTravel - 12) < 0.03)
                #expect(abs(t.angle * lead / (2 * .pi) - 12) < 0.04)
                #expect(dot(t.axis, tilt.act([0, 0, 1])) > 0.9999)
                for f: Float in [1, 0.17, 0.5, 0.83, 0.25, 0] {
                    let m = plan.transforms(at: plan.stageEndProgress[0] * f)
                    let start = SIMD4(tilt.act([1, 0, 0]) + shift, 1)
                    let angle = t.angle * f
                    let expected = tilt.act([cos(angle), sin(angle), t.axialTravel * f]) + shift
                    #expect(distance(m[0] * start, SIMD4(expected, 1)) < 0.005)
                    #expect(simd_equal(m[1], matrix_identity_float4x4))
                }
            }
        }
    }
}
