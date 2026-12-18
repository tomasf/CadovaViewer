import Foundation
import SceneKit
import ViewerCore

extension ViewportController {
    /// Planning belongs to the document. Each pane decides when to consume
    /// that shared result and keeps its own playhead and transforms.
    enum ExplosionState {
        case idle
        case planning
        case ready(ExplosionPlan)
        case failed

        var failed: Bool {
            if case .failed = self { return true }
            return false
        }
    }

    func resetExplosion() {
        pauseExplosion()
        explosionTravel = 0
        explosionState = .idle
        explosionTransforms.removeAll()
        measurementRenderer.parentNode.isHidden = false
    }

    func setExplosion(_ travel: Float) {
        pauseExplosion()
        explosionTravel = travel
        switch explosionState {
        case .ready(let plan):
            applyExplosion(plan)
        case .idle where travel > 0:
            prepareExplosion()
        default:
            break
        }
    }

    /// Scrubbing while a plan is pending only changes the target travel.
    /// Ignore late completions from a model replaced by LiveLink or reload.
    private func prepareExplosion() {
        guard case .idle = explosionState, let task = sceneController.explosionTask else { return }
        explosionState = .planning
        Task { @MainActor [weak self] in
            let result = await task.result
            guard let self, sceneController.explosionTask == task, !task.isCancelled else { return }
            switch result {
            case .success(let plan):
                explosionState = .ready(plan)
                applyExplosion(plan)
            case .failure:
                explosionState = .failed
                explosionTravel = 0
                pauseExplosion()
            }
        }
    }

    func pauseExplosion() {
        explosionPlayback?.cancel()
        explosionPlayback = nil
    }

    func toggleExplosionPlayback() {
        guard explosionPlayback == nil else { return pauseExplosion() }
        guard !explosionState.failed, let task = sceneController.explosionTask else { return }
        if explosionTravel >= 1 { setExplosion(0) }
        prepareExplosion()
        explosionPlayback = Task { @MainActor [weak self] in
            // Suspend while planning, without polling at the display rate.
            guard case .success(let plan) = await task.result, !Task.isCancelled else { return }
            var last = ContinuousClock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                let now = ContinuousClock.now
                let elapsed = last.duration(to: now).components
                last = now
                let seconds = Float(elapsed.seconds) + Float(elapsed.attoseconds) * 1e-18
                explosionTravel = plan.playbackTravel(from: explosionTravel, seconds: seconds)
                applyExplosion(plan)
                if explosionTravel >= 1 { break }
            }
            self?.explosionPlayback = nil
        }
    }

    private func applyExplosion(_ plan: ExplosionPlan) {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        defer { SCNTransaction.commit() }
        let transforms = plan.transforms(at: explosionTravel)
        let scale = modelInstance.root.simdTransform
        let inverseScale = scale.inverse
        for (part, motion) in zip(parts.lazy.filter({ $0.capSolid != nil }), transforms) {
            guard let node = modelInstance.partContainers[part.id] else { continue }
            // Root scale converts document units to millimetres. Always start
            // from the master so scrubbing back to zero restores exact positions.
            node.simdTransform = explosionTravel == 0 ? part.nodes.container.simdTransform
                : inverseScale * motion * scale * part.nodes.container.simdTransform
            explosionTransforms[part.id] = motion
            let ghost = motion * scale * part.nodes.container.simdTransform
            crossSectionGhostFillNodes[part.id]?.simdTransform = ghost
            if highlightedPartID == part.id { highlightGhostNode?.simdTransform = ghost }
        }
        measurementRenderer.parentNode.isHidden = explosionTravel > 0
        updateCrossSectionCap()
        sceneView.setNeedsRedraw()
    }
}
