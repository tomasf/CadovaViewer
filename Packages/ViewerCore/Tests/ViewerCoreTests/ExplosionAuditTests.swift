import Foundation
import Testing
import simd
@testable import ViewerCore

struct ExplosionAuditTests {
    @Test func avoidTransverseExitsAndPreserveEnclosedGuides() throws {
        let unit = cube(0)
        func scaled(_ size: ExplosionPoint, _ offset: ExplosionPoint) -> PartSolid {
            PartSolid(vertices: unit.vertices.map { $0 * size + offset }, indices: unit.indices)
        }
        let shaft = scaled([0.2, 0.2, 3], [0.4, 0.4, -1])
        let bounds = try ExplosionBox(unit)
        let spindle = try ExplosionBox(shaft)
        #expect(bounds.captive(on: spindle, along: [1, 0, 0]))
        #expect(!bounds.captive(on: spindle, along: [0, 0, 1]))

        let insert = scaled([0.5, 0.5, 0.1], [0.25, 0.25, 0.05])
        let guide = try ExplosionPlanner([unit, insert])
        let axis: ExplosionPoint = [0, 1, 0]
        #expect(try guide.peelingAxis(axis, moving: 0, fixed: [1]) == axis)
    }

    @Test func refineNarrowProjection() throws {
        let unit = cube(0)
        let tabs = [Float(0), 1].map { i in
            PartSolid(vertices: unit.vertices.map {
                SIMD3($0.x * 0.28 + 0.5 * i, $0.y * 2, $0.z + 2 * i)
            }, indices: unit.indices)
        }
        let axes = try ExplosionDirection.project(tabs, scale: 640)
        let z = try #require(axes.first { $0.axis.z == 1 })
        #expect(!z.blockers[0].contains(1))
    }

    @Test func modulesSurviveReordering() throws {
        let parts = [cube(0), cube(1), cube(8), cube(9)]
        let plan = try ExplosionPlan(solids: parts)
        let reversed = try ExplosionPlan(solids: parts.reversed())
        let first = plan.offsets(at: try #require(plan.stageEndProgress.first))
        #expect(first[0] == first[1] && first[2] == first[3] && first[0] != first[2])
        for time in plan.stageEndProgress {
            #expect(plan.transforms(at: time) == Array(reversed.transforms(at: time).reversed()))
        }
    }

    @Test func cacheRecoversAndInvalidates() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        func files() throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        }
        let parts = [cube(0), cube(1)]
        let plan = try ExplosionPlan.cached(solids: parts, directory: folder)
        let file = try #require(files().first)
        let hit = try ExplosionPlan.cached(solids: parts, directory: folder)
        #expect(plan.transforms(at: 1) == hit.transforms(at: 1))
        try Data("bad".utf8).write(to: file)
        _ = try ExplosionPlan.cached(solids: parts, directory: folder)
        #expect(try Data(contentsOf: file).count > 3)
        _ = try ExplosionPlan.cached(solids: [cube(0), cube(2)], directory: folder)
        #expect(try files().count == 2)
    }

    /// Export the actual interpolated world matrices for the external mesh audit.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EXPLOSION_AUDIT"] != nil))
    func exportMotion() throws {
        let folder = try #require(ProcessInfo.processInfo.environment["EXPLOSION_AUDIT"])
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/Explosion")
        var models = ["m4", "left", "mixed"].map { ($0, fixtures.appendingPathComponent($0 + ".3mf")) }
        if let path = ProcessInfo.processInfo.environment["EXPLOSION_ASSEMBLY"] {
            models.append(("assembly", URL(fileURLWithPath: path)))
        }
        for (name, url) in models {
            let model = try ModelData(url: url, includeEdges: false)
            if name == "assembly" {
                let bounds = try model.parts.compactMap(\.capSolid).map { solid -> [Float] in
                    let box = try ExplosionBox(solid)
                    return [box.low.x, box.low.y, box.low.z, box.high.x, box.high.y, box.high.z]
                }
                let file = URL(fileURLWithPath: folder).appendingPathComponent("bounds.json")
                try JSONEncoder().encode(bounds).write(to: file)
            }
            let plan = try ExplosionPlan(solids: model.parts.compactMap(\.capSolid))
            var frames = [[[Float]]]()
            var start: Float = 0
            for end in plan.stageEndProgress {
                for sample in 1...8 {
                    let time = start + (end - start) * Float(sample) / 8
                    frames.append(plan.transforms(at: time).map { matrix in
                        (0..<4).flatMap { column in (0..<4).map { matrix[column][$0] } }
                    })
                }
                start = end
            }
            let data = try JSONEncoder().encode(frames)
            try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".json"))
        }
    }
}
