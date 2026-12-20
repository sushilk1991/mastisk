import CoreaderKit
import CoreaderUI
import SwiftUI

/// Search across everything Mastisk holds: wiki pages, notes, reading notes from books,
/// journal days, to-dos, blog drafts and more. The server searches; this shows the hits
/// grouped by kind and opens each in the place it belongs.
struct SearchView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var query = ""
    @State private var results: [HubSearchResult] = []
    @State private var phase = Phase.idle
    @State private var opened: HubSearchResult?
    @State private var recent = SearchHistory.load()

    private enum Phase: Equatable { case idle, searching, done, failed(String) }

    var body: some View {
        List {
            switch phase {
            case .idle:
                if recent.isEmpty {
                    Section { EmptyState(symbol: "magnifyingglass", title: "Search everything",
                                         message: "Pages, notes, reading notes, journal days and to-dos, in one place.")
                        .listRowBackground(Color.clear) }
                } else {
                    Section("Recent") {
                        ForEach(recent, id: \.self) { term in
                            Button { query = term } label: { Label(term, systemImage: "clock.arrow.circlepath").foregroundStyle(palette.ink).frame(minHeight: 44, alignment: .leading) }
                        }
                        Button("Clear recent searches", role: .destructive) { SearchHistory.clear(); recent = [] }
                    }
                }
            case .searching where results.isEmpty:
                Section { ProgressView().frame(maxWidth: .infinity) }
            case .failed(let message):
                Section { Text(message).font(Typo.ui(14)).foregroundStyle(palette.danger) }
            default:
                if results.isEmpty {
                    Section { Text("Nothing matches “\(query)”.").foregroundStyle(palette.secondary).accessibilityIdentifier("search-empty") }
                }
                ForEach(groups, id: \.kind) { group in
                    Section(Self.title(of: group.kind)) {
                        ForEach(group.rows) { row($0) }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("search-list")
        .pageBackground(palette)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Mastisk")
        .autocorrectionDisabled()
        .onSubmit(of: .search) { remember() }
        .onAppear {
            if let seed = app.searchSeed { query = seed; app.searchSeed = nil }
        }
        .task(id: query) { await search() }
        .sheet(item: $opened) { result in SearchDetailSheet(result: result).environment(\.palette, palette) }
    }

    private var groups: [(kind: String, rows: [HubSearchResult])] {
        var order: [String] = []
        var byKind: [String: [HubSearchResult]] = [:]
        for result in results {
            if byKind[result.kind] == nil { order.append(result.kind) }
            byKind[result.kind, default: []].append(result)
        }
        return order.map { ($0, byKind[$0] ?? []) }
    }

    private func row(_ result: HubSearchResult) -> some View {
        Button { open(result) } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: Self.symbol(of: result.kind)).foregroundStyle(palette.accent).frame(width: 24).padding(.top, 2).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(result.title).font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink).lines(2).multilineTextAlignment(.leading)
                    if let subtitle = result.subtitle { Text(subtitle).font(Typo.ui(12)).foregroundStyle(palette.tertiary) }
                    let snippet = Self.snippet(result.snippet, palette: palette)
                    if !snippet.characters.isEmpty { Text(snippet).font(Typo.ui(13)).foregroundStyle(palette.secondary).lines(3).multilineTextAlignment(.leading) }
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("search-result")
    }

    private func open(_ result: HubSearchResult) {
        remember()
        switch result.kind {
        case "article":
            app.show(.articles, pushing: [.article(ArticleRoute(id: result.targetID, title: result.title))])
        case "journal":
            app.show(.journal, pushing: [.journalDay(result.targetID)])
        case "task":
            app.show(.todos)
        case "project": app.show(.projects, pushing: [.project(result.targetID)])
        case "person": app.show(.people, pushing: [.person(result.targetID)])
        case "inventory": app.show(.inventory, pushing: [.inventoryItem(result.targetID)])
        case "content": app.show(.content, pushing: [.contentItem(result.targetID)])
        case "quote": app.show(.quotes, pushing: [.quote(result.targetID)])
        case "routine": app.show(.routines)
        case "coreader":
            if let link = result.linkTarget, let target = LinkTarget.parse(link) { app.follow(target) }
        default:
            opened = result
        }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else { results = []; phase = .idle; recent = SearchHistory.load(); return }
        phase = .searching
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled, let hub = app.hub else { return }
        do {
            let found = try await hub.api.search(text, limit: 40)
            guard !Task.isCancelled else { return }
            results = found
            phase = .done
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(HubErrorText.message(for: error))
        }
    }

    private func remember() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count >= 2 { SearchHistory.add(text) }
    }

    static func title(of kind: String) -> String {
        switch kind {
        case "article": "Wiki pages"
        case "note": "Notes"
        case "coreader": "Reading notes"
        case "journal": "Journal"
        case "task": "To-dos"
        case "blog": "Blog posts"
        case "project": "Projects"
        case "routine": "Routines"
        case "person": "People"
        case "book": "Books"
        case "quote": "Quotes"
        case "inventory": "Inventory"
        case "content": "Content"
        default: kind.capitalized
        }
    }

    static func symbol(of kind: String) -> String {
        switch kind {
        case "article": "doc.text"
        case "note": "note.text"
        case "coreader": "highlighter"
        case "journal": "book.closed"
        case "task": "checklist"
        case "blog": "square.and.pencil"
        case "project": "square.stack.3d.up"
        case "routine": "repeat"
        case "person": "person"
        case "book": "books.vertical"
        case "quote": "quote.opening"
        case "inventory": "shippingbox"
        case "content": "newspaper"
        default: "magnifyingglass"
        }
    }

    /// The server marks matches with STX and ETX; here they are bold.
    static func snippet(_ marked: String?, palette: Palette) -> AttributedString {
        var out = AttributedString()
        for run in HubText.runs(marked: marked) {
            var piece = AttributedString(run.text)
            if run.isMatch {
                piece.font = Typo.ui(13, weight: .bold)
                piece.foregroundColor = palette.ink
            }
            out += piece
        }
        return out
    }
}

/// The last few searches, kept on the phone.
enum SearchHistory {
    private static let key = "mastisk.recentSearches"
    static func load() -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func add(_ term: String) {
        var terms = load().filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        terms.insert(term, at: 0)
        UserDefaults.standard.set(Array(terms.prefix(8)), forKey: key)
    }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

/// A hit that has no screen of its own on the phone: a note shows its text, anything else
/// the snippet the search found.
private struct SearchDetailSheet: View {
    let result: HubSearchResult
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var note: HubNote?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let subtitle = result.subtitle { Text(subtitle).font(Typo.ui(12)).foregroundStyle(palette.tertiary) }
                    if result.kind == "note" {
                        if let note {
                            ForEach(Array(MarkdownBlocks.parse(note.body ?? note.summary ?? "").enumerated()), id: \.offset) { _, block in MarkdownBlockView(block: block) }
                            ForEach(note.relatedArticles, id: \.articleID) { link in
                                Button {
                                    dismiss()
                                    app.show(.articles, pushing: [.article(ArticleRoute(id: link.articleID, title: link.title ?? link.articleID))])
                                } label: { Label(link.title ?? link.articleID, systemImage: "doc.text").frame(minHeight: 44, alignment: .leading) }
                            }
                        } else if let problem {
                            Text(problem).font(Typo.ui(14)).foregroundStyle(palette.danger)
                        } else {
                            ProgressView().frame(maxWidth: .infinity)
                        }
                    } else {
                        Text(SearchView.snippet(result.snippet, palette: palette)).font(Typo.serif(17)).foregroundStyle(palette.ink)
                        Text("This is stored in Mastisk. The phone shows the match; open it on the Mac or in the web app for the rest.")
                            .font(Typo.ui(13)).foregroundStyle(palette.secondary)
                    }
                }
                .padding(20)
            }
            .background(palette.page)
            .navigationTitle(result.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                if result.kind == "note", let id = Int(result.targetID) {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            dismiss()
                            app.ask(scope: .note(id: id, label: result.title))
                        } label: { Label("Ask about this", systemImage: "sparkles") }
                    }
                }
            }
            .task {
                guard result.kind == "note", let id = Int(result.targetID) else { return }
                do { note = try await app.hub?.api.note(id: id) } catch { problem = HubErrorText.message(for: error) }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
