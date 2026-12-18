import Foundation
import simd

/// Normalized end positions for each dependency level. Parallel motions
/// share the interval of the longest translation or rotational arc.
enum ExplosionTimeline {
    static func boundaries(tracks: [[ExplosionPoint]], rotationalReleases: [ExplosionTurn],
                           usesRelaxedExits: Bool) -> [Float] {
        var durations = Array(repeating: Float.zero, count: (tracks.map(\.count).max() ?? 1) - 1)
        for track in tracks {
            for k in 1..<track.count {
                durations[k - 1] = max(durations[k - 1], distance(track[k], track[k - 1]))
            }
        }
        for release in rotationalReleases {
            let arc = abs(release.angle) * release.radius
            durations[release.level] = max(durations[release.level], arc)
        }
        let total = durations.reduce(0, +)
        guard total > 0 else { return [] }
        var elapsed: Float = 0
        return durations.enumerated().map { index, duration in
            elapsed += duration
            let weighted = pow(elapsed / total, ExplosionTolerances.progressExponent)
            // Reserve slider space for short exits following long parking moves.
            guard usesRelaxedExits else { return weighted }
            return (weighted + Float(index + 1) / Float(durations.count)) / 2
        }
    }
}

extension ExplosionPlan {
    /// Limit the fastest concurrent rotation, even after a missed frame.
    /// Stop at level boundaries so a translation cannot skip a short twist.
    public func playbackTravel(from travel: Float, seconds: Float) -> Float {
        guard let level = stageEndProgress.firstIndex(where: { $0 > travel }) else { return 1 }
        let start = level == 0 ? 0 : stageEndProgress[level - 1]
        let span = stageEndProgress[level] - start
        let angle = rotationalReleases.lazy.filter { $0.level == level }.map { abs($0.angle) }.max() ?? 0
        let playbackRate: Float = 5
        let duration = max(0.25, span * 8, angle / (4 * .pi)) / playbackRate
        return min(stageEndProgress[level], travel + span * min(max(seconds, 0), 1.0 / 48) / duration)
    }

    /// World-space matrices in input order. Apply to the original pose on
    /// every frame so repeated scrubbing cannot accumulate rotation error.
    public func transforms(at travel: Float) -> [simd_float4x4] {
        let offsets = offsets(at: travel)
        var result = Array(repeating: matrix_identity_float4x4, count: offsets.count)
        for t in rotationalReleases {
            let start = t.level == 0 ? 0 : stageEndProgress[t.level - 1]
            guard travel > start else { continue }
            let fraction = min(1, (travel - start) / (stageEndProgress[t.level] - start))
            let q = simd_quatf(angle: t.angle * fraction, axis: t.axis)
            var m = simd_float4x4(q)
            m.columns.3 = SIMD4(t.center - q.act(t.center), 1)
            result[t.part] = m * result[t.part]
        }
        for i in result.indices { result[i].columns.3 += SIMD4(offsets[i], 0) }
        return result
    }

    /// Translation only, in millimetres. Use transforms(at:) for screw motion.
    public func offsets(at travel: Float) -> [SIMD3<Float>] {
        guard travel > 0, let level = stageEndProgress.firstIndex(where: { $0 >= min(travel, 1) }) else {
            return Array(repeating: .zero, count: tracks.count)
        }
        let start = level == 0 ? 0 : stageEndProgress[level - 1]
        let fraction = (min(travel, 1) - start) / (stageEndProgress[level] - start)
        return tracks.map { track in
            guard level + 1 < track.count else { return track.last! }
            return track[level] + (track[level + 1] - track[level]) * fraction
        }
    }
}
