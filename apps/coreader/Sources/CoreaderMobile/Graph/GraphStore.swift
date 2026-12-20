import CoreaderKit
import Foundation
import Observation

/// The two graphs the phone can show, loaded once and kept: the wiki (Mastisk's
/// `/api/graph/compact`, cached on disk for offline) and the local books and notes. The
/// Graph screen, the Insights screen and a book's Related list all read from here, so
/// opening any of them second is instant.
@MainActor
@Observable
final class GraphStore {
    struct Loaded {
        var data: GraphData?
        var fetchedAt: Date?
        var isOffline = false
        var isLoading = false
        var problem: String?
        /// Bumped whenever `data` was replaced, so a screen can start its map over.
        var generation = 0
    }

    private(set) var wiki = Loaded()
    private(set) var books = Loaded()
    @ObservationIgnored private var wikiBody: Data?
    @ObservationIgnored private var booksTick: Int?

    /// Shows the saved wiki at once, then asks Mastisk when what is held is older than
    /// `maxAge`. Decoding a wiki of tens of thousands of pages takes a moment, so it runs off
    /// the main actor and an unchanged answer is not decoded again.
    func loadWiki(_ hub: HubStore, maxAge: TimeInterval = 120) async {
        guard !wiki.isLoading else { return }
        wiki.isLoading = true
        defer { wiki.isLoading = false }
        if wiki.data == nil, let saved = await hub.cachedGraphData() {
            await adoptWiki(saved)
        }
        if let fetched = wiki.fetchedAt, wiki.data != nil, !wiki.isOffline, Date().timeIntervalSince(fetched) < maxAge { return }
        do {
            await adoptWiki(try await hub.refreshGraphData())
            wiki.problem = nil
        } catch {
            if wiki.data == nil { wiki.problem = HubErrorText.message(for: error) }
        }
    }

    private func adoptWiki(_ snapshot: HubSnapshot<Data>) async {
        await adoptWiki(body: snapshot.value, fetchedAt: snapshot.fetchedAt, isOffline: snapshot.isOffline)
    }

    private func adoptWiki(body: Data, fetchedAt: Date?, isOffline: Bool) async {
        wiki.isOffline = isOffline
        wiki.fetchedAt = fetchedAt
        guard body != wikiBody || wiki.data == nil else { return }
        let decoded = try? await Task.detached(priority: .userInitiated) { try GraphData(compactJSON: body) }.value
        if let decoded {
            wikiBody = body
            wiki.data = decoded
            wiki.generation += 1
        } else if wiki.data == nil {
            wiki.problem = "Mastisk sent a graph this app cannot read."
        }
    }

    /// Builds the graph of the local books and notes. `tick` is `AppModel.libraryTick`;
    /// the same tick is not built twice. The first build reads every book's notes and
    /// compares the passages, so it runs at utility priority. With `refresh: false` a graph
    /// that exists is left as it is, however old.
    func loadBooks(_ writer: LibraryWriter, tick: Int, refresh: Bool = true) async {
        guard !books.isLoading, books.data == nil || (refresh && booksTick != tick) else { return }
        books.isLoading = true
        defer { books.isLoading = false }
        let built = try? await Task.detached(priority: .utility) { () -> GraphData in
            let notes = try await writer.allNotes().filter { $0.annotation.kind != .image }
            var byBook: [String: (BookEntry, [Annotation])] = [:]
            for note in notes { byBook[note.entry.id, default: (note.entry, [])].1.append(note.annotation) }
            let books = try await writer.books()
            let inputs = books.map { GraphInput(book: $0.book, annotations: byBook[$0.id]?.1 ?? []) }
            return GraphData(GraphBuilder().build(from: inputs))
        }.value
        if let built {
            books.data = built
            books.generation += 1
            booksTick = tick
            books.problem = nil
        } else if books.data == nil {
            books.problem = "Could not read your notes."
        }
    }
}
