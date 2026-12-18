import Foundation
import Testing
import ViewerCore
@testable import CadovaViewer

@MainActor
struct ExplosionPlaybackTests {
    private func waitUntil(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !ready() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ready())
    }

    @Test func splitPanesSharePlanningAndResetOnReplacement() async throws {
        let document = Document()
        let scene = SceneController(document: document)
        let measurements = MeasurementController()
        func pane() -> ViewportController {
            ViewportController(viewportID: UUID(), document: document,
                               sceneController: scene, measurements: measurements)
        }
        let first = pane()
        let second = pane()
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Packages/ViewerCore/Fixtures/Explosion/m4.3mf")
        let model = try ModelData(url: url, includeEdges: false)
        document.applyLiveLinkUpdate(modelData: model, buildUUID: UUID())
        try await waitUntil { scene.explosionTask != nil }
        let task = try #require(scene.explosionTask)
        first.setExplosion(0.25)
        first.setExplosion(0.75)
        second.setExplosion(0.5)
        try await waitUntil {
            if case .ready = first.explosionState, case .ready = second.explosionState { return true }
            return false
        }
        #expect(scene.explosionTask == task)
        #expect(first.explosionTravel == 0.75)
        #expect(second.explosionTravel == 0.5)
        first.setExplosion(0)
        first.toggleExplosionPlayback()
        try await waitUntil { first.explosionTravel > 0 }
        #expect(second.explosionTravel == 0.5)
        document.applyLiveLinkUpdate(modelData: ModelData(), buildUUID: UUID())
        try await waitUntil { scene.explosionTask == nil }
        for viewport in [first, second] {
            #expect(viewport.explosionTravel == 0)
            #expect(viewport.explosionPlayback == nil)
            #expect(viewport.explosionTransforms.isEmpty)
            if case .idle = viewport.explosionState { continue }
            Issue.record("Reload retained the previous plan")
        }
    }
}
