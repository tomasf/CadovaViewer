import Foundation
import SceneKit
import Testing
import simd

@testable import ViewerCore

struct ExplosionPlanTests {

    @Test func stagedExtraction() throws {
        let plan = try ExplosionPlan(solids: [cube(0), cube(1), cube(2)])
        #expect(!plan.approximate)
        #expect(plan.offsets(at: 0.1).filter { $0 != .zero }.count == 1)
        let end = plan.offsets(at: 1)
        #expect(end[0].x + 1 < end[1].x + 1)
        #expect(end[1].x + 2 < end[2].x + 2)
        #expect(plan.offsets(at: 0) == [.zero, .zero, .zero])
        #expect(plan.offsets(at: 1) == end)
    }

    @Test func tiltedFacesContributeDirections() throws {
        let original = cube(0)
        let rotation = simd_quatf(angle: .pi / 4, axis: [0, 0, 1])
        let tilted = PartSolid(vertices: original.vertices.map { rotation.act($0) }, indices: original.indices)
        let directions = try ExplosionDirection.project([tilted], scale: 2)
        let diagonal = normalize(SIMD3<Float>(1, 1, 0))
        #expect(directions.contains { dot($0.axis, diagonal) > 0.999 })
    }

    @Test func separatedPartsStillMove() throws {
        let plan = try ExplosionPlan(solids: [cube(0), cube(10)])
        #expect(plan.offsets(at: 1).contains { $0 != .zero })
    }

    @Test func overlappingStackReleasesInStages() throws {
        let solids = (0..<7).map { cube(Float($0) * 0.9) }
        let plan = try ExplosionPlan(solids: solids)
        #expect(plan.approximate)
        #expect(plan.stageEndProgress.count == solids.count - 1)
        let anchor = try #require(plan.rootIndex)
        var last = plan.offsets(at: 0)
        for t in plan.stageEndProgress {
            let next = plan.offsets(at: t)
            #expect(next.indices.filter { distance(next[$0], last[$0]) > 0.001 }.count == 1)
            #expect(next[anchor] == .zero)
            last = next
        }
    }

    @Test func coincidentPartsUseApproximation() throws {
        let plan = try ExplosionPlan(solids: [cube(0), cube(0)])
        #expect(plan.approximate)
        let end = plan.offsets(at: 1)
        #expect(distance(end[0], end[1]) > 1)
    }

    @Test func spatialBranchesPreserveDetailedMotion() throws {
        let solids = (0..<128).map { cube(Float($0)) }
        let plan = try ExplosionPlan(solids: solids)
        #expect(!plan.approximate)
        let root = try #require(plan.rootIndex)
        #expect(plan.stageEndProgress.count > 2)
        for u in plan.stageEndProgress {
            let positions = plan.offsets(at: u)
            #expect(positions[root] == .zero)
            for i in 1..<solids.count {
                let delta = positions[i] - positions[i - 1]
                #expect(delta.x >= -0.0001 || abs(delta.y) >= 1 || abs(delta.z) >= 1)
            }
        }
    }

    @Test func largeAssemblyAndSinglePart() throws {
        let plan = try ExplosionPlan(solids: Array(repeating: cube(0), count: 257))
        #expect(plan.approximate)
        #expect(Set(plan.offsets(at: 1)).count == 257)
        let single = try ExplosionPlan(solids: [cube(0)])
        #expect(single.offsets(at: 1) == [.zero])
    }
}

func cube(_ x: Float) -> PartSolid {
    let points: [SIMD3<Float>] = [
        [0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0],
        [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1],
    ]
    return PartSolid(
        vertices: points.map { $0 + SIMD3(x, 0, 0) },
        indices: [
            0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7, 0, 1, 5, 0, 5, 4,
            1, 2, 6, 1, 6, 5, 2, 3, 7, 2, 7, 6, 3, 0, 4, 3, 4, 7,
        ])
}
