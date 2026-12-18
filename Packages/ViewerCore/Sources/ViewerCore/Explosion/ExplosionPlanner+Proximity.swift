import Foundation
import simd

// A bounding volume hierarchy in world millimetres, shared by proximity,
// thread interference and the finer axial exit check.
struct ExplosionTriangle {
    let a, b, c: ExplosionPoint
    var normal: ExplosionPoint { cross(b - a, c - a) }
    var low: ExplosionPoint { simd_min(a, simd_min(b, c)) }
    var high: ExplosionPoint { simd_max(a, simd_max(b, c)) }

    func isWithinDistance(_ other: Self, squared limit: Float) -> Bool {
        let d = simd_max(.zero, simd_max(low - other.high, other.low - high))
        if length_squared(d) > limit { return false }
        // Closest features are a vertex and face, or two edges. Also
        // check edges piercing the interior of the opposite triangle.
        func faces(_ p: Self, _ q: Self) -> Bool? {
            let n = q.normal
            let n2 = length_squared(n)
            guard n2 > 0 else { return nil }
            let x = dot(n, p.a - q.a)
            let y = dot(n, p.b - q.a)
            let z = dot(n, p.c - q.a)
            let separationGap = max(min(x, y, z), -max(x, y, z))
            if separationGap > 0 && separationGap * separationGap > limit * n2 { return false }
            func inside(_ v: ExplosionPoint) -> Bool {
                dot(cross(q.b - q.a, v - q.a), n) >= 0 && dot(cross(q.c - q.b, v - q.b), n) >= 0
                    && dot(cross(q.a - q.c, v - q.c), n) >= 0
            }
            func edge(_ a: ExplosionPoint, _ b: ExplosionPoint, _ s: Float, _ t: Float) -> Bool {
                if s * s <= limit * n2 && inside(a) { return true }
                if s * t < 0 { return inside(a + (b - a) * (s / (s - t))) }
                return false
            }
            if edge(p.a, p.b, x, y) || edge(p.b, p.c, y, z) || edge(p.c, p.a, z, x) { return true }
            return nil
        }
        if let answer = faces(self, other) { return answer }
        if let answer = faces(other, self) { return answer }
        func clamp(_ x: Float) -> Float { min(1, max(0, x)) }
        func segments(
            _ p: ExplosionPoint, _ u: ExplosionPoint, _ q: ExplosionPoint, _ v: ExplosionPoint
        ) -> Bool {
            let r = p - q
            let a = dot(u, u)
            let b = dot(u, v)
            let c = dot(v, v)
            let d = dot(u, r)
            let e = dot(v, r)
            let det = a * c - b * b
            var s: Float = det > 0 ? clamp((b * e - c * d) / det) : 0
            let t: Float = c > 0 ? clamp((b * s + e) / c) : 0
            if a > 0 { s = clamp((b * t - d) / a) }
            return length_squared((r + u * s) - v * t) <= limit
        }
        func test(_ p: ExplosionPoint, _ u: ExplosionPoint) -> Bool {
            segments(p, u, other.a, other.b - other.a) || segments(p, u, other.b, other.c - other.b)
                || segments(p, u, other.c, other.a - other.c)
        }
        return test(a, b - a) || test(b, c - b) || test(c, a - c)
    }
}

final class ExplosionTree {
    typealias P = ExplosionPoint
    private struct Node {
        var low: P, high: P, range: Range<Int>
        var children: (Int, Int)?
    }
    private var nodes = [Node]()
    private var triangles = [ExplosionTriangle]()

    init(_ mesh: PartSolid, transform: (P) -> P = { $0 }) throws {
        let points = mesh.vertices.map(transform)
        for i in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
            func vertex(_ j: Int) -> P { points[Int(mesh.indices[i + j])] }
            triangles.append(ExplosionTriangle(a: vertex(0), b: vertex(1), c: vertex(2)))
        }
        _ = try build(triangles.indices, depth: 0)
    }
    // Rigid motion preserves the partition. Refit children before parents
    // using the same world-space vertices as a fresh build.
    init(refitting source: ExplosionTree, transform: (P) -> P) throws {
        nodes = source.nodes
        triangles = source.triangles.map {
            ExplosionTriangle(a: transform($0.a), b: transform($0.b), c: transform($0.c))
        }
        for i in nodes.indices.reversed() {
            if i % 256 == 0 { try Task.checkCancellation() }
            let node = nodes[i]
            if let (l, r) = node.children {
                nodes[i].low = simd_min(nodes[l].low, nodes[r].low)
                nodes[i].high = simd_max(nodes[l].high, nodes[r].high)
            } else {
                var low = P(repeating: .infinity)
                var high = -low
                for j in node.range {
                    low = simd_min(low, triangles[j].low)
                    high = simd_max(high, triangles[j].high)
                }
                nodes[i].low = low
                nodes[i].high = high
            }
        }
    }

    private func build(_ range: Range<Int>, depth: Int) throws -> Int {
        if nodes.count % 256 == 0 { try Task.checkCancellation() }
        let index = nodes.count
        var low = P(repeating: .infinity)
        var high = -low
        for i in range {
            low = simd_min(low, triangles[i].low)
            high = simd_max(high, triangles[i].high)
        }
        nodes.append(Node(low: low, high: high, range: range))
        if range.count > 8 {
            let extent = high - low
            let k = extent.x >= max(extent.y, extent.z) ? 0 : (extent.y > extent.z ? 1 : 2)
            let mid = (low[k] + high[k]) * 1.5
            var split = range.lowerBound
            if depth < 32 {
                for i in range {
                    let t = triangles[i]
                    if t.a[k] + t.b[k] + t.c[k] < mid {
                        triangles.swapAt(split, i)
                        split += 1
                    }
                }
            }
            if split == range.lowerBound || split == range.upperBound {
                split = range.lowerBound + range.count / 2
            }
            let left = try build(range.lowerBound..<split, depth: depth + 1)
            let right = try build(split..<range.upperBound, depth: depth + 1)
            nodes[index].children = (left, right)
        }
        return index
    }
    func isWithinDistance(_ other: ExplosionTree, tolerance: Float) throws -> Bool {
        let limit = tolerance * tolerance
        var calls = 0
        func visit(_ i: Int, _ j: Int) throws -> Bool {
            calls += 1
            if calls % 2048 == 0 { try Task.checkCancellation() }
            let a = nodes[i]
            let b = other.nodes[j]
            let d = simd_max(.zero, simd_max(a.low - b.high, b.low - a.high))
            if length_squared(d) > limit { return false }
            if let (l, r) = a.children, b.children == nil || a.range.count >= b.range.count {
                return try visit(l, j) || visit(r, j)
            }
            if let (l, r) = b.children { return try visit(i, l) || visit(i, r) }
            for x in a.range {
                for y in b.range where triangles[x].isWithinDistance(other.triangles[y], squared: limit) { return true }
            }
            return false
        }
        return try visit(0, 0)
    }
    func query(low: P, high: P, body: (ExplosionTriangle) -> Void) {
        func visit(_ i: Int) {
            let n = nodes[i]
            if (simd_max(low - n.high, n.low - high)).max() > 0 { return }
            if let (l, r) = n.children {
                visit(l)
                visit(r)
            } else {
                for j in n.range { body(triangles[j]) }
            }
        }
        visit(0)
    }
}

extension ExplosionPlanner {
    // Resolve the largest possible degree first. Each failed probe lowers
    // both upper bounds. A resolved leader cannot be overtaken.
    mutating func structuralRoot() throws -> Int {
        var pending = Array(repeating: IndexSet(), count: boxes.count)
        let tolerance = separationGap / 9
        for i in boxes.indices {
            for j in 0..<i where boxes[i].overlaps(boxes[j], tolerance) {
                pending[i].insert(j)
                pending[j].insert(i)
            }
        }
        var degree = pending.map(\.count)
        var volumes = [Int: Double]()
        func volume(_ i: Int) -> Double {
            if let v = volumes[i] { return v }
            let m = solids[i]
            let origin = SIMD3<Double>(boxes[i].low)
            var sum = 0.0
            for k in stride(from: 0, to: m.indices.count - 2, by: 3) {
                func p(_ j: Int) -> SIMD3<Double> {
                    SIMD3<Double>(m.vertices[Int(m.indices[k + j])]) - origin
                }
                sum += dot(p(0), cross(p(1), p(2)))
            }
            volumes[i] = abs(sum)
            return abs(sum)
        }
        while true {
            try Task.checkCancellation()
            var i = 0
            for j in boxes.indices.dropFirst()
            where degree[j] > degree[i] || (degree[j] == degree[i] && volume(j) > volume(i)) { i = j }
            guard let j = pending[i].max(by: { degree[$0] < degree[$1] }) else { return i }
            pending[i].remove(j)
            pending[j].remove(i)
            let first = try tree(i)
            if try !first.isWithinDistance(tree(j), tolerance: tolerance) {
                degree[i] -= 1
                degree[j] -= 1
            }
        }
    }
    mutating func tree(_ i: Int) throws -> ExplosionTree {
        if let existing = trees[i] { return existing }
        let result = try ExplosionTree(solids[i])
        trees[i] = result
        return result
    }
}
