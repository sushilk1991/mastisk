import Foundation

/// Force-directed positions (Fruchterman–Reingold): connected nodes pull together, all
/// nodes push apart. Same graph and seed, same picture.
public enum GraphLayout {
    /// Positions of a `NoteGraph` keyed by node id; see `layout(count:links:)`.
    public static func layout(_ graph: NoteGraph, iterations: Int = 250, seed: UInt64 = 1) -> [String: (x: Double, y: Double)] {
        let ids = graph.nodes.map(\.id)
        guard !ids.isEmpty else { return [:] }
        var index: [String: Int] = [:]
        for (position, id) in ids.enumerated() where index[id] == nil { index[id] = position }
        let links: [Link] = graph.edges.compactMap { edge in
            guard let a = index[edge.from], let b = index[edge.to], a != b else { return nil }
            // Structural edges hold clusters together; similarity edges pull by how alike.
            return Link(a: a, b: b, pull: edge.kind == .similar ? 0.4 + 0.6 * edge.strength : 1)
        }
        let points = layout(count: ids.count, links: links, iterations: iterations, seed: seed)
        var result: [String: (x: Double, y: Double)] = [:]
        for (id, position) in index { result[id] = points[position] }
        return result
    }

    public struct Link: Sendable {
        public var a: Int
        public var b: Int
        public var pull: Double
        public init(a: Int, b: Int, pull: Double = 1) {
            self.a = a
            self.b = b
            self.pull = pull
        }
    }

    /// One position per node index, both coordinates in 0...1. The layout keeps its
    /// proportions: the longer side spans 0...1 and the shorter one is centred.
    ///
    /// Cost is nodes² per iteration; past a thousand nodes the iteration count is cut so
    /// the call stays in the low seconds. Call it off the main actor.
    ///
    /// `gravity` pulls everything toward the middle (0.6 is mild); a map of many loosely
    /// connected parts wants more, or the stragglers drift out and squeeze the rest. With
    /// `robust` the picture is scaled to where 96% of the nodes are and the outliers are
    /// pinned to the edge, instead of letting one far node set the scale.
    public static func layout(count: Int, links: [Link], iterations: Int = 250, seed: UInt64 = 1,
                              gravity: Double = 0.6, robust: Bool = false) -> [(x: Double, y: Double)] {
        guard count > 0 else { return [] }
        guard count > 1 else { return [(x: 0.5, y: 0.5)] }

        var rng = SplitMix64(seed: seed)
        let k = (1 / Double(count)).squareRoot()   // ideal distance between neighbours
        let budget = 60_000_000 / (count * count)
        let steps = max(1, min(iterations, max(30, budget)))

        // Raw buffers: the pair loop is the whole cost, and checked array access in it makes a
        // debug build several times slower.
        let x = UnsafeMutablePointer<Double>.allocate(capacity: count)
        let y = UnsafeMutablePointer<Double>.allocate(capacity: count)
        let dx = UnsafeMutablePointer<Double>.allocate(capacity: count)
        let dy = UnsafeMutablePointer<Double>.allocate(capacity: count)
        defer { x.deallocate(); y.deallocate(); dx.deallocate(); dy.deallocate() }
        for i in 0..<count { x[i] = rng.unit() }
        for i in 0..<count { y[i] = rng.unit() }

        for step in 0..<steps {
            for i in 0..<count { dx[i] = 0; dy[i] = 0 }
            for i in 0..<count {
                for j in (i + 1)..<count {
                    var ex = x[i] - x[j], ey = y[i] - y[j]
                    var distance = (ex * ex + ey * ey).squareRoot()
                    if distance < 1e-9 {
                        // Coincident nodes: nudge apart in a direction that depends only on the pair.
                        ex = Double((i * 31 + j * 17) % 7 + 1) * 1e-4
                        ey = Double((i * 13 + j * 29) % 5 + 1) * 1e-4
                        distance = (ex * ex + ey * ey).squareRoot()
                    }
                    let force = k * k / distance
                    dx[i] += ex / distance * force; dy[i] += ey / distance * force
                    dx[j] -= ex / distance * force; dy[j] -= ey / distance * force
                }
            }
            for link in links {
                let ex = x[link.a] - x[link.b], ey = y[link.a] - y[link.b]
                let distance = max((ex * ex + ey * ey).squareRoot(), 1e-9)
                let force = distance * distance / k * link.pull
                dx[link.a] -= ex / distance * force; dy[link.a] -= ey / distance * force
                dx[link.b] += ex / distance * force; dy[link.b] += ey / distance * force
            }
            let temperature = 0.12 * (1 - Double(step) / Double(steps)) + 0.002
            for i in 0..<count {
                dx[i] += (0.5 - x[i]) * k * gravity
                dy[i] += (0.5 - y[i]) * k * gravity
                let length = max((dx[i] * dx[i] + dy[i] * dy[i]).squareRoot(), 1e-12)
                let move = min(length, temperature)
                x[i] += dx[i] / length * move
                y[i] += dy[i] / length * move
            }
        }

        func bounds(_ values: UnsafeMutablePointer<Double>) -> (low: Double, high: Double) {
            let sorted = (0..<count).map { values[$0] }.sorted()
            guard robust, count >= 25 else { return (sorted[0], sorted[count - 1]) }
            return (sorted[count / 50], sorted[count - 1 - count / 50])
        }
        let (minX, maxX) = bounds(x), (minY, maxY) = bounds(y)
        let span = max(maxX - minX, maxY - minY, 1e-9)
        let offsetX = (1 - (maxX - minX) / span) / 2, offsetY = (1 - (maxY - minY) / span) / 2
        return (0..<count).map { i in
            (x: min(max((x[i] - minX) / span + offsetX, 0), 1),
             y: min(max((y[i] - minY) / span + offsetY, 0), 1))
        }
    }
}
