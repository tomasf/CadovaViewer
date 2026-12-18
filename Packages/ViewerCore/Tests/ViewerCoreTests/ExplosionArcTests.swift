import Testing
import simd
import Foundation
@testable import ViewerCore

struct ExplosionArcTests {
    // The fit only needs boundary samples. Offset the centre so that
    // rotations about the origin or the box centre both fail.
    private func sector(_ radii: [Float], half: Int = 120) -> PartSolid {
        var points: [ExplosionPoint] = []
        for r in radii {
            for a in stride(from: -half, through: half, by: 2) {
                let angle = Float(a) * .pi / 180
                for z: Float in [2, 4] {
                    points.append([15 + r * cos(angle), -7 + r * sin(angle), z])
                }
            }
        }
        return PartSolid(vertices: points, indices: [0, 1, 2])
    }

    @Test func sectorAndHousing() throws {
        let insert = sector([6, 10])
        let rim = try #require(OpenRim(insert, box: ExplosionBox(insert)))
        #expect(distance(rim.center, [15, -7, 3]) < 0.001)
        #expect(abs(rim.gap - 2 * .pi / 3) < 0.001)
        let closed = sector([10, 12], half: 180)
        #expect(!rim.open(closed))
        #expect(rim.open(sector([10, 12])))
        let box = try ExplosionBox(insert)
        #expect(rim.channel(sector([4, 12]), box: box))
        #expect(!rim.channel(sector([10.1, 12]), box: box))
    }
}
