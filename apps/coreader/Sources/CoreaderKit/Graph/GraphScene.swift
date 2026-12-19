import Foundation

/// The part of a `GraphData` that is on screen, with positions: a phone cannot lay out or
/// draw the 23,000 pages of a real wiki, so a scene is either the best-connected pages and
/// the pages around them (`overview`) or one page and what it links to (`focus`).
public struct GraphScene: Sendable {
    public struct Node: Sendable, Identifiable {
        /// Index into the `GraphData` the scene was built from.
        public var id: Int
        public var kind: Int
        public var degree: Int
        /// 0...1, same proportions as the layout.
        public var x: Double
        public var y: Double
    }

    public var nodes: [Node]
    /// Pairs of positions in `nodes`.
    public var edges: [(a: Int, b: Int)]
    /// Position in `nodes` of the page the scene is about; nil for an overview.
    public var focus: Int?
    /// The graph has more pages than the scene shows.
    public var isPartial: Bool

    public static let empty = GraphScene(nodes: [], edges: [], focus: nil, isPartial: false)

    public func position(of dataIndex: Int) -> Int? { nodes.firstIndex { $0.id == dataIndex } }

    /// Positions (in `nodes`) next to `node` in the scene.
    public func neighbours(of node: Int) -> Set<Int> {
        var found = Set<Int>()
        for edge in edges {
            if edge.a == node { found.insert(edge.b) } else if edge.b == node { found.insert(edge.a) }
        }
        return found
    }
}

public enum GraphSceneBuilder {
    /// Most nodes in a scene. Layout is nodes² per step and every frame draws them all.
    public static let overviewLimit = 350
    public static let focusLimit = 120

    /// The most linked pages (of the kinds in `kinds`), then each one's most linked
    /// neighbours until the scene is full, so the hubs are joined to each other instead
    /// of floating alone. Call it off the main actor.
    public static func overview(_ data: GraphData, kinds: Set<Int>, limit: Int = overviewLimit) -> GraphScene {
        let eligible = data.nodes.indices.filter { kinds.contains(data.nodes[$0].kind) }
        guard !eligible.isEmpty, limit > 0 else { return .empty }
        let ranked = eligible.sorted { rank(data, $0, before: $1) }
        let seedCount = min(ranked.count, max(limit / 4, 1))
        var chosen = Array(ranked.prefix(seedCount))
        var included = Set(chosen)
        let perSeed = 6
        for seed in chosen where included.count < limit {
            let near = data.neighbours(of: seed).filter { kinds.contains(data.nodes[$0].kind) && !included.contains($0) }
                .sorted { rank(data, $0, before: $1) }
            for node in near.prefix(perSeed) where included.count < limit {
                included.insert(node)
                chosen.append(node)
            }
        }
        // Fill what is left with the next most linked, connected or not.
        for node in ranked where included.count < limit {
            if included.insert(node).inserted { chosen.append(node) }
        }
        return scene(data, nodes: chosen, focus: nil, isPartial: eligible.count > chosen.count)
    }

    /// `center`, its most linked neighbours, and a few of theirs.
    public static func focus(_ data: GraphData, on center: Int, kinds: Set<Int>, limit: Int = focusLimit) -> GraphScene {
        guard data.nodes.indices.contains(center) else { return .empty }
        let first = data.neighbours(of: center).filter { kinds.contains(data.nodes[$0].kind) }.sorted { rank(data, $0, before: $1) }
        let firstTier = Array(first.prefix(max(limit / 2, 1)))
        var chosen = [center] + firstTier
        var included = Set(chosen)
        // The next ring, two per neighbour, so the neighbourhood has some depth.
        for node in firstTier where included.count < limit {
            let next = data.neighbours(of: node).filter { kinds.contains(data.nodes[$0].kind) && !included.contains($0) }
                .sorted { rank(data, $0, before: $1) }
            for far in next.prefix(2) where included.count < limit {
                included.insert(far)
                chosen.append(far)
            }
        }
        let total = 1 + first.count
        return scene(data, nodes: chosen, focus: 0, isPartial: total > 1 + firstTier.count)
    }

    @_optimize(speed)
    private static func rank(_ data: GraphData, _ a: Int, before b: Int) -> Bool {
        let da = data.nodes[a].degree, db = data.nodes[b].degree
        return da != db ? da > db : data.nodes[a].title < data.nodes[b].title
    }

    private static func scene(_ data: GraphData, nodes chosen: [Int], focus: Int?, isPartial: Bool) -> GraphScene {
        var slot: [Int: Int] = [:]
        for (position, node) in chosen.enumerated() { slot[node] = position }
        var links: [GraphLayout.Link] = []
        for (position, node) in chosen.enumerated() {
            for other in data.neighbours(of: node) {
                if let otherPosition = slot[other], otherPosition > position { links.append(.init(a: position, b: otherPosition)) }
            }
        }
        let points = GraphLayout.layout(count: chosen.count, links: links, gravity: 2.5, robust: true)
        let nodes = chosen.enumerated().map { position, node in
            GraphScene.Node(id: node, kind: data.nodes[node].kind, degree: data.nodes[node].degree,
                            x: points[position].x, y: points[position].y)
        }
        return GraphScene(nodes: nodes, edges: links.map { ($0.a, $0.b) }, focus: focus, isPartial: isPartial)
    }
}
