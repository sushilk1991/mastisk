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

    /// 3,000 pages in three kinds: a few hubs, each with many spokes, and chords between them.
    private func wiki() -> GraphData {
        let n = 3_000
        let nodes = (0..<n).map { (id: "p\($0)", title: "Page \($0)", kind: $0 % 3) }
        var links: [(Int, Int)] = []
        for i in 10..<n { links.append((i, i % 10)); links.append((i, (i * 7 + 3) % n)) }
        return GraphData(kinds: [("Concept", 1000), ("Source", 1000), ("Entity", 1000)], nodes: nodes, links: links)
    }

    @Test func aPhoneOpensOnAFewDozenHubsNotTheWholeWiki() {
        let explorer = GraphExplorer(wiki())
        explorer.showHubs(count: 56)
        #expect(explorer.members.count == 56 && Set(explorer.members).count == 56)
        #expect(explorer.members.prefix(6).allSatisfy { explorer.data.nodes[$0].degree >= 100 }, "the best linked pages lead")
        #expect(explorer.links.count > 50, "the set is tied together, not a scatter")
        #expect(explorer.x.allSatisfy(\.isFinite) && explorer.y.allSatisfy(\.isFinite))
        // It was warmed up before the first frame, then finishes live and comes to rest.
        #expect(!explorer.isSettled)
        for _ in 0..<600 { explorer.tick() }
        #expect(explorer.isSettled)
        let box = explorer.bounds()!
        #expect(box.maxX - box.minX < 1_500 && box.maxY - box.minY < 1_500, "kept in a screenful, not flung apart")
        for i in 0..<explorer.members.count { for j in (i + 1)..<explorer.members.count {
            let apart = hypot(explorer.x[i] - explorer.x[j], explorer.y[i] - explorer.y[j])
            #expect(apart > 0.85 * (explorer.radius[i] + explorer.radius[j]), "pages do not sit on top of each other")
        } }
    }

    @Test func growingKeepsWhatIsThereAndTheCapHolds() {
        let explorer = GraphExplorer(wiki())
        explorer.showHubs(count: 40)
        let before = Dictionary(uniqueKeysWithValues: explorer.members.enumerated().map { ($1, (explorer.x[$0], explorer.y[$0])) })
        explorer.grow(by: 60)
        #expect(explorer.members.count == 100 && before.keys.allSatisfy(explorer.contains))
        // The first steps after growing do not throw the old pages across the screen.
        let moved = before.map { node, at in hypot(explorer.x[explorer.index(of: node)!] - at.0, explorer.y[explorer.index(of: node)!] - at.1) }.max()!
        #expect(moved < 250)
        explorer.grow(by: 5_000)
        #expect(explorer.members.count == GraphExplorer.limit)
    }

    @Test func revealingAtTheLimitMakesRoomAndExpandingAfterwardsDoesNotCrash() {
        let explorer = GraphExplorer(wiki())
        explorer.grow(by: 5_000)
        explorer.showHubs(count: GraphExplorer.limit)
        #expect(explorer.members.count == GraphExplorer.limit)
        let hidden = explorer.data.nodes.indices.first { !explorer.contains($0) }!
        explorer.reveal(hidden)
        #expect(explorer.contains(hidden) && explorer.members.count <= GraphExplorer.limit)
        #expect(explorer.expand(hidden) == 0, "full: nothing more fits, and it must not trap")
        #expect(explorer.members.count <= GraphExplorer.limit)
    }

    @Test func tappingAPageCanExpandItAndSearchCanReachOneThatIsNotShown() {
        let explorer = GraphExplorer(wiki())
        explorer.showHubs(count: 20)
        let outside = explorer.data.nodes.indices.first { !explorer.contains($0) && explorer.data.nodes[$0].degree > 1 }!
        explorer.reveal(outside)
        #expect(explorer.contains(outside))
        let hub = explorer.members[0], before = explorer.members.count
        let added = explorer.expand(hub, by: 10)
        #expect(added == 10 && explorer.members.count == before + 10)
        explorer.showAround(outside, count: 30)
        #expect(explorer.members.count == 30 && explorer.contains(outside))
    }

    @Test func hidingAKindRemovesItAndShowingItAgainBringsSomeBack() {
        let explorer = GraphExplorer(wiki())
        explorer.showHubs(count: 60)
        explorer.setKinds([0, 1])
        #expect(explorer.members.allSatisfy { explorer.data.nodes[$0].kind != 2 })
        explorer.showHubs(count: 60)
        #expect(explorer.members.count == 60 && explorer.members.allSatisfy { explorer.data.nodes[$0].kind != 2 })
        explorer.setKinds([0, 1, 2])
        #expect(explorer.members.contains { explorer.data.nodes[$0].kind == 2 })
    }

    @Test func aDraggedPageFollowsTheFingerAndTheOthersMoveAround() {
        let explorer = GraphExplorer(wiki())
        explorer.showHubs(count: 30)
        for _ in 0..<600 { explorer.tick() }
        let target = (x: Float(300), y: Float(-200))
        let hub = 0, neighbour = Int(explorer.links.first { $0.a == 0 }!.b)
        let was = (explorer.x[neighbour], explorer.y[neighbour])
        explorer.drag(hub, to: target)
        for _ in 0..<30 { explorer.tick(); explorer.drag(hub, to: target) }
        #expect(explorer.x[hub] == 300 && explorer.y[hub] == -200)
        #expect(hypot(explorer.x[neighbour] - was.0, explorer.y[neighbour] - was.1) > 20, "its neighbours follow")
        explorer.release()
        for _ in 0..<800 { explorer.tick() }
        #expect(explorer.isSettled)
    }

    @Test func randomPickAndRecentWork() {
        let explorer = GraphExplorer(wiki())
        explorer.showRecent(count: 30)
        #expect(explorer.members.count == 30 && explorer.members[0] >= 0)
        explorer.surprise(count: 25)
        #expect(explorer.members.count == 25)
        #expect(GraphExplorer(GraphData(kinds: [], nodes: [], links: [])).members.isEmpty)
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
