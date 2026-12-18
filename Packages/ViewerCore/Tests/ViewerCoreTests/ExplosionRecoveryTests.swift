import Foundation
import Testing
import simd
@testable import ViewerCore

struct ExplosionRecoveryTests {
    private func box(_ center: ExplosionPoint, size: ExplosionPoint = .one) -> PartSolid {
        let unit = cube(0)
        return PartSolid(vertices: unit.vertices.map { ($0 - 0.5) * size + center }, indices: unit.indices)
    }

    @Test func preferSoleBlockerOnlyForShallowExits() throws {
        for (offset, expected) in [(Float(2), 1), (Float(0), 0)] {
            var planner = try ExplosionPlanner([box(.zero), box([2, 0, 0]), box([4, offset, 0])])
            planner.root = 2
            planner.directions = [ExplosionDirection(axis: [1, 0, 0], blockers: [[1], [2], []],
                                                    costs: [[1: 1], [2: 3], [:]])]
            let slide = ExplosionPlanner.AssemblySplit(moving: [0], fixed: [1, 2], axis: [0, 1, 0], cost: 1, relaxed: true)
            let move = try planner.recover([0, 1, 2], turn: nil, slide: slide)
            #expect(move.moving == [expected])
        }
    }

    @Test func thinWallBetweenTicks() throws {
        var planner = try ExplosionPlanner([
            box(.zero, size: [0.02, 1, 1]), box([9.7, -0.49, 0], size: [0.02, 0.1, 1])
        ])
        planner.root = 1
        planner.directions = [ExplosionDirection(axis: [0, 1, 0], blockers: [[], []])]
        let slide = ExplosionPlanner.AssemblySplit(moving: [0], fixed: [1], axis: [1, 0, 0], cost: 1, relaxed: true)
        let move = try planner.recover([0, 1], turn: nil, slide: slide)
        let shift = try #require(move.waypoint)
        #expect(shift.y > 0)
        planner.composeTracks(for: move, in: [0, 1], reserveClearance: true, opensSocket: false)
        #expect(planner.tracks[0][1] == shift)
        #expect(planner.tracks[0][2].y == shift.y)
        #expect(planner.tracks[1][1] == .zero)
    }

    @Test func flushConcentricFitKeepsProjectedOrder() throws {
        var planner = try ExplosionPlanner([
            box(.zero), box(.zero, size: [2, 2, 1]), box([3, -0.49, 0])
        ])
        planner.root = 2
        planner.directions = [ExplosionDirection(axis: [0, 1, 0], blockers: [[], [], []])]
        let slide = ExplosionPlanner.AssemblySplit(moving: [0], fixed: [1, 2], axis: [1, 0, 0], cost: 1, relaxed: true)
        let move = try planner.recover([0, 1, 2], turn: nil, slide: slide)
        #expect(move.moving == [0])
        #expect(move.waypoint == nil)
    }

    @Test func transverseSleeveExitCarriesItsInsert() throws {
        var planner = try ExplosionPlanner([
            box(.zero), box(.zero, size: [2, 2, 1]), box([1.4, 0, 0])
        ])
        planner.root = 2
        planner.directions = [ExplosionDirection(axis: [-1, 0, 0], blockers: [[1], [0, 2], []],
                                                costs: [[1: 1], [0: 1, 2: 1], [:]])]
        let slide = ExplosionPlanner.AssemblySplit(moving: [1], fixed: [0, 2], axis: [-1, 0, 0], cost: 2, relaxed: true)
        let move = try planner.recover([0, 1, 2], turn: nil, slide: slide)
        #expect(move.moving == [0, 1])
        #expect(move.fixed == [2])
    }

    @Test func sweptRotationAndWithdrawal() throws {
        for full in [true, false] {
            let solids = full ? [box([2, 0, 0]), box([0, 2, 0]), box([4, 0.49, 0], size: [1, 0.1, 1])]
                              : [box(.zero), box([0, 0, 2])]
            var planner = try ExplosionPlanner(solids)
            let ids = Array(solids.indices)
            let release = ExplosionTurn(part: 0, level: 0, center: .zero, axis: [0, 0, 1],
                                        radius: 2, angle: full ? 2 * .pi : .pi / 2, axialTravel: 0)
            let turn = planner.turnSplit(ids, release, cost: 1)
            let slide = ExplosionPlanner.AssemblySplit(moving: [0], fixed: Array(ids.dropFirst()),
                                                       axis: [1, 0, 0], cost: 1, relaxed: true)
            let move = try planner.recover(ids, turn: turn, slide: slide)
            #expect(move.releases.isEmpty)
            #expect(move.axis == slide.axis)
        }
    }

    @Test func successiveWorldPivots() throws {
        let data = """
        {"tracks":[[[0,0,0],[0,0,0],[0,0,0]]],"stageEndProgress":[0.5,1],"decisions":[],"approximate":true,
         "rotationalReleases":[
           {"part":0,"level":0,"center":[1,0,0],"axis":[0,0,1],"radius":1,"angle":1.570796327,"axialTravel":0},
           {"part":0,"level":1,"center":[0,0,0],"axis":[1,0,0],"radius":1,"angle":1.570796327,"axialTravel":0}]}
        """
        let plan = try JSONDecoder().decode(ExplosionPlan.self, from: Data(data.utf8))
        for t: Float in [1, 0.75, 0.5, 1] {
            let p = plan.transforms(at: t)[0] * SIMD4<Float>(2, 0, 0, 1)
            let angle = (t - 0.5) * Float.pi
            #expect(distance(p, [1, cos(angle), sin(angle), 1]) < 1e-5)
        }
    }
}
