import Foundation

/// A graph to explore: nodes with a kind, and who links to whom, stored flat so tens of
/// thousands of nodes stay cheap to hold and to walk. It is the one shape the Graph screen
/// draws, whether it came from Mastisk's wiki (`init(compactJSON:)`) or from the local
/// books and notes (`init(_ noteGraph:)`).
public struct GraphData: Sendable {
    public struct Kind: Sendable, Hashable, Identifiable {
        /// Index into `kinds`, and what `Node.kind` holds.
        public var id: Int
        public var name: String
        public var count: Int
    }

    public struct Node: Sendable, Hashable {
        public var id: String
        public var title: String
        public var kind: Int
        /// Distinct neighbours, either direction.
        public var degree: Int
    }

    public private(set) var kinds: [Kind]
    public private(set) var nodes: [Node]
    /// Distinct undirected links.
    public private(set) var edgeCount: Int
    private var offsets: [Int32]
    private var targets: [Int32]
    private let index: [String: Int]
    private let folded: [String]

    /// `directed` pairs of node indexes; self links and repeats are dropped. Out of range
    /// pairs are ignored: a server that races an update must not crash the phone.
    public init(kinds: [(name: String, count: Int)], nodes rawNodes: [(id: String, title: String, kind: Int)], links directed: [(Int, Int)]) {
        let count = rawNodes.count
        var degrees = [Int32](repeating: 0, count: count)
        var pairs: [UInt64] = []
        pairs.reserveCapacity(directed.count)
        for (a, b) in directed where a != b && (0..<count).contains(a) && (0..<count).contains(b) {
            pairs.append(UInt64(min(a, b)) << 32 | UInt64(max(a, b)))
        }
        pairs.sort()
        var unique: [UInt64] = []
        unique.reserveCapacity(pairs.count)
        for pair in pairs where unique.last != pair { unique.append(pair) }
        for pair in unique {
            degrees[Int(pair >> 32)] += 1
            degrees[Int(pair & 0xFFFF_FFFF)] += 1
        }
        var offsets = [Int32](repeating: 0, count: count + 1)
        for i in 0..<count { offsets[i + 1] = offsets[i] + degrees[i] }
        var cursor = Array(offsets.dropLast())
        var targets = [Int32](repeating: 0, count: Int(offsets[count]))
        for pair in unique {
            let a = Int(pair >> 32), b = Int(pair & 0xFFFF_FFFF)
            targets[Int(cursor[a])] = Int32(b); cursor[a] += 1
            targets[Int(cursor[b])] = Int32(a); cursor[b] += 1
        }

        // A node whose kind the list does not have (the server sends -1) goes under "Other".
        var kindList = kinds.enumerated().map { Kind(id: $0.offset, name: $0.element.name, count: $0.element.count) }
        let strays = rawNodes.filter { !kindList.indices.contains($0.kind) }.count
        if strays > 0 { kindList.append(Kind(id: kindList.count, name: "Other", count: strays)) }
        let other = kindList.count - 1
        self.kinds = kindList
        self.nodes = rawNodes.enumerated().map { entry in
            let kind = (0..<kinds.count).contains(entry.element.kind) ? entry.element.kind : other
            return Node(id: entry.element.id, title: entry.element.title, kind: kind, degree: Int(degrees[entry.offset]))
        }
        self.edgeCount = unique.count
        self.offsets = offsets
        self.targets = targets
        var lookup: [String: Int] = [:]
        lookup.reserveCapacity(count)
        for (position, node) in rawNodes.enumerated() where lookup[node.id] == nil { lookup[node.id] = position }
        self.index = lookup
        self.folded = rawNodes.map { Self.fold($0.title) }
    }

    public var isEmpty: Bool { nodes.isEmpty }

    public func index(of id: String) -> Int? { index[id] }

    /// Every distinct link once, as `[a0, b0, a1, b1, ...]` with `a < b`: what a renderer
    /// uploads as one buffer.
    public func edgePairs() -> [UInt32] {
        var pairs: [UInt32] = []
        pairs.reserveCapacity(edgeCount * 2)
        for node in 0..<nodes.count {
            for slot in Int(offsets[node])..<Int(offsets[node + 1]) where Int(targets[slot]) > node {
                pairs.append(UInt32(node))
                pairs.append(UInt32(targets[slot]))
            }
        }
        return pairs
    }

    /// Nodes linked to `node`, either direction, each once.
    public func neighbours(of node: Int) -> [Int] {
        guard nodes.indices.contains(node) else { return [] }
        return targets[Int(offsets[node])..<Int(offsets[node + 1])].map(Int.init)
    }

    /// Titles that contain `text` (case and accents ignored), starts-with first, then the
    /// most linked.
    public func search(_ text: String, limit: Int = 20) -> [Int] {
        let needle = Self.fold(text)
        guard !needle.isEmpty, limit > 0 else { return [] }
        var starts: [Int] = [], inside: [Int] = []
        for position in folded.indices {
            guard let range = folded[position].range(of: needle) else { continue }
            if range.lowerBound == folded[position].startIndex { starts.append(position) } else { inside.append(position) }
        }
        func best(_ list: [Int]) -> [Int] {
            list.sorted { (nodes[$0].degree, nodes[$1].title) > (nodes[$1].degree, nodes[$0].title) }
        }
        return Array((best(starts) + best(inside)).prefix(limit))
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

// MARK: Mastisk

public extension GraphData {
    /// `GET /api/graph/compact`:
    /// `{"kinds":[{kind,count}],"nodes":[[id,title,kindIndex,size,degree]],"edges":[[from,to,weight]]}`
    /// with edges holding node positions. Decoded in one pass off the main actor: the wiki
    /// is tens of thousands of nodes and a few hundred thousand numbers.
    init(compactJSON data: Data) throws {
        let payload = try JSONDecoder().decode(Compact.self, from: data)
        let rows = payload.nodes.map { (id: $0.id, title: $0.title, kind: $0.kind) }
        let kinds = payload.kinds.map { (name: $0.kind, count: $0.count) }
        self.init(kinds: kinds, nodes: rows, links: payload.edges.map { ($0.from, $0.to) })
    }

    private struct Compact: Decodable {
        struct Kind: Decodable { var kind: String; var count: Int }
        struct Node: Decodable {
            var id: String
            var title: String
            var kind: Int
            init(from decoder: Decoder) throws {
                var row = try decoder.unkeyedContainer()
                id = try row.decode(String.self)
                title = try row.decode(String.self)
                // -1 is a kind the server does not list.
                kind = try row.decode(Int.self)
            }
        }
        struct Edge: Decodable {
            var from: Int
            var to: Int
            init(from decoder: Decoder) throws {
                var row = try decoder.unkeyedContainer()
                from = try row.decode(Int.self)
                to = try row.decode(Int.self)
            }
        }
        var kinds: [Kind]
        var nodes: [Node]
        var edges: [Edge]
    }
}

// MARK: Local books and notes

public extension GraphData {
    /// Books, passages and concepts of the local library. A node's id is its book id, its
    /// annotation id or `NoteGraph.conceptID`, so the screen can open it.
    init(_ graph: NoteGraph) {
        let names = ["Books", "Passages", "Concepts"]
        func kind(_ node: NoteGraph.Node) -> Int {
            switch node.kind {
            case .book: 0
            case .annotation: 1
            case .concept: 2
            }
        }
        var counts = [0, 0, 0]
        for node in graph.nodes { counts[kind(node)] += 1 }
        var position: [String: Int] = [:]
        for (i, node) in graph.nodes.enumerated() where position[node.id] == nil { position[node.id] = i }
        self.init(kinds: zip(names, counts).map { (name: $0, count: $1) },
                  nodes: graph.nodes.map { (id: $0.id, title: $0.label, kind: kind($0)) },
                  links: graph.edges.compactMap { edge in
                      guard let a = position[edge.from], let b = position[edge.to] else { return nil }
                      return (a, b)
                  })
    }
}

// MARK: Related books

public extension GraphData {
    /// Other books that share ideas with `bookID`, closest first: each concept the two
    /// both touch (a tag, or a phrase in their highlights) counts 2, each passage in one
    /// that echoes a passage in the other counts 1. Only meaningful for a graph made from
    /// `init(_ noteGraph:)`; anything else returns nothing.
    func relatedBooks(to bookID: String, limit: Int = 5) -> [(book: Int, score: Int)] {
        func kind(_ name: String) -> Int? { kinds.first { $0.name == name }?.id }
        guard let bookKind = kind("Books"), let passageKind = kind("Passages"), let conceptKind = kind("Concepts"),
              let start = index(of: bookID), nodes[start].kind == bookKind else { return [] }

        func book(of passage: Int) -> Int? { neighbours(of: passage).first { nodes[$0].kind == bookKind } }
        let passages = neighbours(of: start).filter { nodes[$0].kind == passageKind }
        var concepts = Set(neighbours(of: start).filter { nodes[$0].kind == conceptKind })
        for passage in passages { concepts.formUnion(neighbours(of: passage).filter { nodes[$0].kind == conceptKind }) }

        var score: [Int: Int] = [:]
        for concept in concepts {
            var books = Set<Int>()
            for other in neighbours(of: concept) {
                if nodes[other].kind == bookKind { books.insert(other) } else if let owner = book(of: other) { books.insert(owner) }
            }
            for owner in books where owner != start { score[owner, default: 0] += 2 }
        }
        for passage in passages {
            for echo in neighbours(of: passage) where nodes[echo].kind == passageKind {
                if let owner = book(of: echo), owner != start { score[owner, default: 0] += 1 }
            }
        }
        return score.sorted { ($0.value, nodes[$1.key].title) > ($1.value, nodes[$0.key].title) }
            .prefix(limit).map { (book: $0.key, score: $0.value) }
    }
}
