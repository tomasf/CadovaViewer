import Foundation
import Testing
import simd
@testable import ViewerCore

struct ExplosionRegressionTests {
    private let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/Explosion")

    private struct Joint: Decodable {
        let name: String
        let lead, travel: Float
        let root: Int
    }

    @Test func sharedJointExpectations() throws {
        let data = try Data(contentsOf: directory.appendingPathComponent("expectations.json"))
        for joint in try JSONDecoder().decode([Joint].self, from: data) {
            let model = try ModelData(url: directory.appendingPathComponent(joint.name + ".3mf"), includeEdges: false)
            let solids = model.parts.compactMap(\.capSolid)
            let plan = try ExplosionPlan(solids: solids)
            let repeatPlan = try ExplosionPlan(solids: solids)
            #expect(plan.rootIndex == joint.root)
            let turn = try #require(plan.rotationalReleases.first)
            #expect(abs(turn.axialTravel - joint.travel) < 0.03)
            #expect(abs(turn.angle * joint.lead / (2 * .pi) - joint.travel) < 0.04)
            for end in plan.stageEndProgress {
                #expect(plan.offsets(at: end)[joint.root] == .zero)
                #expect(plan.transforms(at: end) == repeatPlan.transforms(at: end))
                let before = plan.offsets(at: end.nextDown)
                let after = plan.offsets(at: min(1, end.nextUp))
                for (a, b) in zip(before, after) { #expect(distance(a, b) < 0.001) }
            }
            #expect(plan.transforms(at: 0).allSatisfy { $0 == matrix_identity_float4x4 })
        }
    }

    @Test func timelineUsesLongestComposedMotion() {
        let track: [ExplosionPoint] = [.zero, [4, 0, 0], [10, 0, 0]]
        let releases = [
            ExplosionTurn(part: 0, level: 0, center: .zero, axis: [1, 0, 0], radius: 2, angle: 1, axialTravel: 4),
            ExplosionTurn(part: 0, level: 1, center: .zero, axis: [1, 0, 0], radius: 4, angle: -2, axialTravel: 6),
        ]
        let ends = ExplosionTimeline.boundaries(tracks: [track], rotationalReleases: releases, usesRelaxedExits: false)
        #expect(ends == [pow(Float(4) / 12, 0.64), 1])
    }

    @Test func cancellationStopsPlanning() async {
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            let solid = PartSolid(vertices: [.zero, [1, 0, 0], [0, 1, 0]], indices: [0, 1, 2])
            return try ExplosionPlan(solids: [solid, solid])
        }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Cancelled plan completed")
        } catch {
            #expect(error is CancellationError)
        }
    }

    /// File loading and scene construction stay outside the timed interval.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EXPLOSION_ASSEMBLY"] != nil))
    func benchmarkAssemblies() throws {
        let path = try #require(ProcessInfo.processInfo.environment["EXPLOSION_ASSEMBLY"])
        let url = URL(fileURLWithPath: path)
        let model = try ModelData(url: url, includeEdges: false)
        let solids = model.parts.compactMap(\.capSolid)
        try #require(solids.count > 1, "Benchmark requires a multipart assembly")
        var samples: [Double] = []
        var stages: [Float]?
        for _ in 0..<3 {
            let start = DispatchTime.now().uptimeNanoseconds
            let plan = try ExplosionPlan(solids: solids)
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            if let stages { #expect(plan.stageEndProgress == stages) }
            stages = plan.stageEndProgress
        }
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print("PEAK_KIB", usage.ru_maxrss / 1024)
        print("BENCH", url.lastPathComponent, samples.sorted()[1], "ms", stages?.count ?? 0, "stages")
    }
}
