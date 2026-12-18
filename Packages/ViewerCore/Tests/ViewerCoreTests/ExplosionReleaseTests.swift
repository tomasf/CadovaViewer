import Foundation
import SceneKit
import Testing
import simd

@testable import ViewerCore

struct ExplosionReleaseTests {
    @Test func rootAndAdaptiveSearch() throws {
        let plan = try ExplosionPlan(solids: [cube(0), cube(1), cube(2)])
        #expect(plan.rootIndex == 1)
        #expect(plan.offsets(at: 1)[1] == .zero)
        for angle in [29.04, -29.04, 89.99] {
            let result = try ExplosionPlanner.releaseAngle(radius: 10) { abs($0 - angle) }
            #expect(result.angle == angle)
        }
        let blocked = try ExplosionPlanner.releaseAngle(radius: 100) { 1 + abs($0 - 29.037) }
        #expect(blocked.angle == 29.037)
    }
    @Test func roundSleeveUsesAxialFallbackAndChecksTheBore() throws {
        var points = [ExplosionPoint]()
        var triangles = [UInt32]()
        let n = 96
        for i in 0..<n {
            let angle = 2 * Float.pi * Float(i) / Float(n)
            for (r, z): (Float, Float) in [(2, 0), (5, 0), (5, 8), (2, 8)] {
                points.append([r * cos(angle), r * sin(angle), z])
            }
            for j in 0..<4 {
                let a = UInt32(i * 4 + j), b = UInt32(i * 4 + (j + 1) % 4)
                let c = (a + 4) % UInt32(4 * n), d = (b + 4) % UInt32(4 * n)
                triangles += [a, b, c, b, d, c]
            }
        }
        let sleeve = PartSolid(vertices: points, indices: triangles)
        let frame = ExplosionFrame([0, 0, 1], .zero)
        #expect(frame.isRoundSleeve(sleeve, radius: 5))
        points[0].x += 0.1
        #expect(!frame.isRoundSleeve(PartSolid(vertices: points, indices: triangles), radius: 5))

        var planner = try ExplosionPlanner([sleeve, cube(2), cube(3)])
        planner.root = 1
        planner.directions = [ExplosionDirection(axis: frame.axis, blockers: [[], [0], [0]])]
        let both = try #require(try planner.twist([0, 1, 2], level: 0))
        #expect(both.releases.isEmpty)
        #expect(both.axis == frame.axis)
        let key = TwistKey(part: 0, axis: frame.axis)
        let cached = try #require(planner.twistScores[key])
        #expect(cached.hits.isEmpty)
        #expect(cached.axial.count == 2)
        let reduced = try #require(try planner.twist([0, 1], level: 2))
        #expect(reduced.cost < both.cost)
        let remaining = try #require(cached.axial[1])
        #expect(reduced.cost == Float(remaining))
    }
    // A 2° tab under the lid must pass through a 2.06° gap at 29.04°.
    // Neither 29.0 nor 29.1 works. With a 1.98° gap, keep the best effort.
    @Test func narrowReleaseWindow() throws {
        func ring(_ inner: Float, _ outer: Float, _ z: Float, _ start: Float, _ span: Float, _ count: Int)
            -> PartSolid
        {
            var vertices = [ExplosionPoint]()
            var indices = [UInt32]()
            for i in 0...count {
                let theta = (start + span * Float(i) / Float(count)) * .pi / 180
                for r in [inner, outer] { vertices.append([r * cos(theta), r * sin(theta), z]) }
                if i > 0 {
                    let k = UInt32(i * 2)
                    indices += [k - 2, k - 1, k, k, k - 1, k + 1]
                }
            }
            return PartSolid(vertices: vertices, indices: indices)
        }
        let rim = ring(1, 10, 1, 0, 360, 128)
        let tab = ring(7, 9, -1, -1, 2, 12)
        let lid = PartSolid(
            vertices: rim.vertices + tab.vertices,
            indices: rim.indices + tab.indices.map { $0 + UInt32(rim.vertices.count) })
        let insert = cube(3)
        for width: Float in [2.06, 1.98] {
            let collar = ring(6, 10, 0, 29.04 + width / 2, 360 - width, 256)
            var planner = try ExplosionPlanner([lid, collar, insert])
            planner.root = 1
            planner.directions = [ExplosionDirection(axis: [0, 0, 1], blockers: [[1], [0], [0]])]
            let split = try #require(try planner.twist([0, 1, 2], level: 0))
            let t = try #require(split.releases.first)
            #expect(abs(t.angle * 180 / Float.pi - 29.04) < 0.031)
            #expect((split.cost == 0) == (width > 2))
            let key = TwistKey(part: 0, axis: [0, 0, 1])
            let scores = try #require(planner.twistScores[key])
            #expect(!scores.hits.isEmpty)
            let warmed = try #require(try planner.twist([0, 1, 2], level: 2))
            #expect(warmed.releases.first?.angle == t.angle)
            #expect(warmed.releases.first?.level == 2)
            #expect(warmed.cost == split.cost)
        }
    }
}
