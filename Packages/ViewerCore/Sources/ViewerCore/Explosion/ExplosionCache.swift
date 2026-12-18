import CryptoKit
import Foundation

extension ExplosionPlan {
    /// Persist only final motion, never model meshes or temporary search state.
    /// Bump the namespace whenever the solver or serialization changes.
    public static func cached(solids: [PartSolid], directory: URL? = nil) throws -> Self {
        let manager = FileManager.default
        let folder = directory ?? URL.cachesDirectory.appending(path: "CadovaViewer/Explosion-v20")
        var hash = SHA256()
        for solid in solids {
            try Task.checkCancellation()
            [solid.vertices.count, solid.indices.count].withUnsafeBytes { hash.update(bufferPointer: $0) }
            solid.vertices.withUnsafeBytes { hash.update(bufferPointer: $0) }
            solid.indices.withUnsafeBytes { hash.update(bufferPointer: $0) }
        }
        let key = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let file = folder.appending(path: key + ".json")
        if let data = try? Data(contentsOf: file),
           let entry = try? JSONDecoder().decode(CacheEntry.self, from: data),
           entry.key == key, entry.plan.tracks.count == solids.count,
           entry.plan.tracks.allSatisfy({ !$0.isEmpty }),
           entry.plan.rotationalReleases.allSatisfy({
               solids.indices.contains($0.part) && entry.plan.stageEndProgress.indices.contains($0.level)
           }) {
            try Task.checkCancellation()
            return entry.plan
        }

        let plan = try Self(solids: solids)
        try Task.checkCancellation()
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(CacheEntry(key: key, plan: plan)).write(to: file, options: .atomic)
        if let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) {
            let entries = files.filter { $0.pathExtension == "json" && $0.deletingPathExtension().lastPathComponent.count == 64 }
            if entries.count > 32 {
                let dates = entries.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
                for (url, _) in dates.sorted(by: { $0.1 > $1.1 }).dropFirst(32) { try? manager.removeItem(at: url) }
            }
        }
        return plan
    }

    private struct CacheEntry: Codable {
        let key: String
        let plan: ExplosionPlan
    }

    public func diagnostics(at travel: Float) -> String {
        let stage = (stageEndProgress.firstIndex { $0 >= travel } ?? 0) + 1
        let lines = decisions.filter { $0.hasPrefix("Stage \(stage) ·") }
        return (["Anchor " + (rootIndex.map(String.init) ?? "none")] + lines).joined(separator: "\n")
    }
}
