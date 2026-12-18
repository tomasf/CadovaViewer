import Foundation
import SceneKit
import Testing
import simd

@testable import ViewerCore

struct ExplosionProximityTests {
    @Test func refittedTreeMatchesFreshBuild() throws {
        let solid = cube(0)
        let source = try ExplosionTree(solid)
        let obstacle = try ExplosionTree(cube(1.25))
        for step in 0...16 {
            let t = Float(step) / 16
            let spin = simd_quatf(angle: t * 4 * .pi, axis: [0, 0, 1])
            func pose(_ point: ExplosionPoint) -> ExplosionPoint {
                spin.act(point - 0.5) + 0.5 + ExplosionPoint(3 * t, 0, 0)
            }
            let refit = try ExplosionTree(refitting: source, transform: pose)
            let rebuilt = try ExplosionTree(solid, transform: pose)
            for tolerance: Float in [0, 0.1, 0.25] {
                let expected = try rebuilt.isWithinDistance(obstacle, tolerance: tolerance)
                #expect(try refit.isWithinDistance(obstacle, tolerance: tolerance) == expected)
            }
        }
    }

    @Test func proximityThreshold() throws {
        let a = try ExplosionTree(cube(0))
        let b = try ExplosionTree(cube(1.25))
        #expect(try a.isWithinDistance(b, tolerance: 0.25))
        #expect(try !b.isWithinDistance(a, tolerance: 0.2499))
        let c = try ExplosionTree(cube(0.5))
        #expect(try a.isWithinDistance(c, tolerance: 0))
    }
}
