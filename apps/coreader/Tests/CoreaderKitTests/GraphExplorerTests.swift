import Foundation
import Testing
@testable import CoreaderKit

/// Six pages in a star around "hub", plus a stray, in the compact form Mastisk sends.
private let compact = """
{"v":1,"kinds":[{"kind":"Concept","color":"x","count":2},{"kind":"Source","color":"y","count":4}],
 "nodes":[["hub","The Hub Page",0,20,5],["a","Apple Éclair",1,11,1],["b","Banana",1,11,2],["c","Cherry",1,11,1],
          ["d","Date",0,11,1],["e","Elderberry",-1,11,0]],
 "edges":[[0,1,0.5],[1,0,0.5],[0,2,0.5],[2,3,0.5],[0,4,0.5],[0,0,1],[0,99,1]],"stats":{"pages":6,"connections":7}}
"""

@Suite struct GraphExplorerTests {
    @Test func compactPayloadBecomesAGraphWithCleanLinks() throws {
        let graph = try GraphData(compactJSON: Data(compact.utf8))
        #expect(graph.nodes.count == 6)
        // a->hub and hub->a are one link; a self link and an out-of-range one are dropped.
        #expect(graph.edgeCount == 4)
        #expect(Set(graph.neighbours(of: 0)) == [1, 2, 4])
        #expect(graph.nodes[0].degree == 3 && graph.nodes[5].degree == 0)
        // Kind -1 is not in the list the server sent: it lands under "Other".
        #expect(graph.kinds.map(\.name) == ["Concept", "Source", "Other"])
        #expect(graph.nodes[5].kind == 2)
        #expect(graph.index(of: "banana") == nil && graph.index(of: "b") == 2)
    }

    @Test func searchIgnoresCaseAndAccentsAndPutsPrefixMatchesFirst() throws {
        let graph = try GraphData(compactJSON: Data(compact.utf8))
        #expect(graph.search("eclair").map { graph.nodes[$0].id } == ["a"])
        #expect(graph.search("PAGE").map { graph.nodes[$0].id } == ["hub"])
        #expect(graph.search("a").map { graph.nodes[$0].id } == ["a", "hub", "b", "d"])
        #expect(graph.search("  ").isEmpty && graph.search("zzz").isEmpty)
    }

    @Test func everyPageAndLinkGoesToTheMap() throws {
        let graph = try GraphData(compactJSON: Data(compact.utf8))
        #expect(graph.edgePairs() == [0, 1, 0, 2, 0, 4, 2, 3])
        let scene = GraphMapScene(graph, positions: GraphMap.layout(graph, iterations: 40))
        #expect(scene.count == 6 && scene.edges.count == 8)
        #expect(scene.labelOrder.first == 0, "the hub is labelled first")
        #expect(scene.paintOrder.last == 0 && Set(scene.paintOrder) == Set((0..<6).map(UInt32.init)), "hubs are painted last, over the rest")
        #expect(scene.positions.allSatisfy { $0.isFinite })
    }

    @Test func aLargeWikiLaysOutEveryPageApartByKindAndIsStable() {
        // 6,000 pages in two kinds, each a ring with chords: every page keeps a position, the
        // two kinds end up in different places, and the same graph gives the same picture.
        let n = 6_000
        let nodes = (0..<n).map { (id: "p\($0)", title: "Page \($0)", kind: $0 % 2) }
        let links = (0..<n).flatMap { [($0, ($0 + 2) % n), ($0, ($0 * 7 + 4) % n)] }
        let graph = GraphData(kinds: [("Concept", n / 2), ("Source", n / 2)], nodes: nodes, links: links)
        let first = GraphMap.layout(graph, iterations: 60), second = GraphMap.layout(graph, iterations: 60)
        #expect(first.count == n * 2 && first == second)
        func centre(_ kind: Int) -> (Float, Float) {
            let ids = (0..<n).filter { $0 % 2 == kind }
            return (ids.map { first[$0 * 2] }.reduce(0, +) / Float(ids.count), ids.map { first[$0 * 2 + 1] }.reduce(0, +) / Float(ids.count))
        }
        let a = centre(0), b = centre(1)
        #expect(hypot(a.0 - b.0, a.1 - b.1) > 0.15, "the two kinds are separate clouds")
        #expect(GraphMap.fingerprint(graph) == GraphMap.fingerprint(graph))
    }

    @Test func savedLayoutsAreFoundByFingerprintAndOlderOnesGoAway() throws {
        let temp = TempDirectory()
        let cache = GraphMapCache(folder: temp.url)
        let positions: [Float] = [0.1, 0.2, 0.3, 0.4]
        #expect(cache.load("wiki", fingerprint: "aa", count: 2) == nil)
        cache.save(positions, "wiki", fingerprint: "aa")
        #expect(cache.load("wiki", fingerprint: "aa", count: 2) == positions)
        #expect(cache.load("wiki", fingerprint: "aa", count: 3) == nil, "a different page count is a different graph")
        cache.save(positions, "wiki", fingerprint: "bb")
        #expect(cache.load("wiki", fingerprint: "aa", count: 2) == nil && cache.load("wiki", fingerprint: "bb", count: 2) == positions)
    }

    @Test func theLocalLibraryGraphReusesTheSameShape() {
        let local = NoteGraph(
            nodes: [.init(id: "b1", kind: .book, label: "Book", bookID: "b1", weight: 2),
                    .init(id: "n1", kind: .annotation, label: "A passage", bookID: "b1"),
                    .init(id: "concept:x", kind: .concept, label: "x", weight: 1)],
            edges: [.init(from: "n1", to: "b1", kind: .inBook), .init(from: "n1", to: "concept:x", kind: .mentions)])
        let graph = GraphData(local)
        #expect(graph.kinds.map(\.name) == ["Books", "Passages", "Concepts"] && graph.kinds.map(\.count) == [1, 1, 1])
        #expect(graph.edgeCount == 2 && Set(graph.neighbours(of: 1)) == [0, 2])
    }

    @Test func relatedBooksShareConceptsOrEchoPassages() {
        func book(_ id: String) -> NoteGraph.Node { .init(id: id, kind: .book, label: id, bookID: id) }
        func passage(_ id: String, _ owner: String) -> NoteGraph.Node { .init(id: id, kind: .annotation, label: id, bookID: owner) }
        let local = NoteGraph(
            nodes: [book("a"), book("b"), book("c"), book("d"), passage("a1", "a"), passage("b1", "b"), passage("c1", "c"), passage("d1", "d"),
                    .init(id: "concept:habit", kind: .concept, label: "habit")],
            edges: [.init(from: "a1", to: "a", kind: .inBook), .init(from: "b1", to: "b", kind: .inBook),
                    .init(from: "c1", to: "c", kind: .inBook), .init(from: "d1", to: "d", kind: .inBook),
                    .init(from: "a1", to: "concept:habit", kind: .mentions), .init(from: "b1", to: "concept:habit", kind: .mentions),
                    .init(from: "a1", to: "c1", kind: .similar, strength: 0.7)])
        let graph = GraphData(local)
        let related = graph.relatedBooks(to: "a").map { (graph.nodes[$0.book].id, $0.score) }
        #expect(related.map(\.0) == ["b", "c"] && related.map(\.1) == [2, 1], "d shares nothing")
        #expect(graph.relatedBooks(to: "d").isEmpty && graph.relatedBooks(to: "nope").isEmpty && graph.relatedBooks(to: "a1").isEmpty)
    }

    @Test func layoutByIndexMatchesLayoutByID() {
        let local = NoteGraph(nodes: (0..<5).map { .init(id: "n\($0)", kind: .annotation, label: "n") },
                              edges: [.init(from: "n0", to: "n1", kind: .similar, strength: 0.8), .init(from: "n1", to: "n2", kind: .mentions)])
        let byID = GraphLayout.layout(local)
        let byIndex = GraphLayout.layout(count: 5, links: [.init(a: 0, b: 1, pull: 0.4 + 0.6 * 0.8), .init(a: 1, b: 2)])
        for i in 0..<5 { #expect(byID["n\(i)"]!.x == byIndex[i].x && byID["n\(i)"]!.y == byIndex[i].y) }
    }

    @Test func graphAndGrowthAreCachedAndServedOffline() async throws {
        let temp = TempDirectory()
        let server = FakeMastisk()
        server.mutate {
            $0.canned["GET /api/graph/compact"] = .json(compact)
            $0.canned["GET /api/stats/growth"] = .json(#"{"weeks":[{"week":"2026-12-07","articles":3,"notes":1,"by_kind":{"Source":3}},{"week":"2026-12-14","articles":0,"notes":0,"by_kind":{}}]}"#)
        }
        let store = HubStore(api: MastiskAPI(transport: server), cache: HubCache(directory: temp.url.appendingPathComponent("c")),
                             outbox: try HubOutbox(fileURL: temp.url.appendingPathComponent("o.json")))
        let noGraph = await store.cachedGraphData(), noGrowth = await store.cachedGrowth()
        #expect(noGraph == nil && noGrowth == nil)
        let fresh = try await store.refreshGraphData()
        #expect(try GraphData(compactJSON: fresh.value).nodes.count == 6 && !fresh.isOffline)
        let growth = try await store.refreshGrowth()
        #expect(growth.value.weeks.map(\.articles) == [3, 0] && growth.value.weeks[0].byKind == ["Source": 3])

        server.setOffline(true)
        let offline = try await store.refreshGraphData()
        #expect(offline.isOffline && offline.value == fresh.value)
        #expect(try await store.refreshGrowth().isOffline)
    }
}
