import simd

extension ExplosionBox {
    /// A transverse exit can pull a washer through the shaft spanning it.
    /// Keep the option finite for locked assemblies with no axial escape.
    func captive(on other: Self, along axis: ExplosionPoint) -> Bool {
        guard overlaps(other) else { return false }
        let delta = abs(center - other.center)
        for k in 0..<3 where abs(axis[k]) < 0.1 && other.low[k] < low[k] && other.high[k] > high[k] {
            if delta[(k + 1) % 3] < 0.005 && delta[(k + 2) % 3] < 0.005 { return true }
        }
        return false
    }

    /// Ray against the Minkowski difference of the fixed and moving boxes.
    func sweptHit(_ other: Self, along axis: ExplosionPoint) -> Bool {
        var enter: Float = 0, leave = Float.infinity
        for k in 0..<3 {
            let lo = other.low[k] - high[k], hi = other.high[k] - low[k]
            if abs(axis[k]) < 1e-7 {
                if lo > 0 || hi < 0 { return false }
            } else {
                enter = max(enter, min(lo / axis[k], hi / axis[k]))
                leave = min(leave, max(lo / axis[k], hi / axis[k]))
            }
        }
        return enter <= leave
    }
}

extension ExplosionPlanner {
    /// A one-sided press fit can scrape along a recess during withdrawal.
    /// Estimate its contact patch from the obstacle vertices inside the
    /// moving bounds. Keep the original axis when another part is in the way.
    func peelingAxis(_ axis: ExplosionPoint, moving i: Int, fixed: [Int]) throws -> ExplosionPoint {
        let box = boxes[i]
        let touching = fixed.filter { box.overlaps(boxes[$0]) }
        guard touching.count == 1, let j = touching.first else { return axis }
        // A fully enclosed insert may be constrained by a guide.
        // Require an obstacle spanning the part transverse to its exit.
        let obstacle = boxes[j]
        guard (0..<3).contains(where: { k in
            abs(axis[k]) < 0.1 && obstacle.low[k] < box.low[k] && obstacle.high[k] > box.high[k]
        }) else { return axis }
        var patch = SIMD3<Double>.zero
        var count = 0
        for (index, point) in solids[j].vertices.enumerated() {
            if index % 4096 == 0 { try Task.checkCancellation() }
            if (point - box.high).max() <= 0 && (box.low - point).max() <= 0 {
                patch += SIMD3<Double>(point)
                count += 1
            }
        }
        guard count > 0 else { return axis }
        let offset = box.center - ExplosionPoint(patch / Double(count))
        let away = offset - axis * dot(offset, axis)
        guard length(away) > length(box.high - box.low) * ExplosionTolerances.patchOffsetFraction else { return axis }
        let tilted = normalize(axis + normalize(away) * ExplosionTolerances.peelSlope)
        for k in fixed where k != j && box.sweptHit(boxes[k], along: tilted) { return axis }
        return tilted
    }
}
