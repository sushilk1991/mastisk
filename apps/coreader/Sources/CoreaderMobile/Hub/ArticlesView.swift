import CoreaderKit
import CoreaderUI
import SwiftUI

/// The wiki's pages, newest first, filtered by kind like the web sidebar (All, Concepts,
/// Entities, Sources, Synthesis) with the counts of the whole wiki. Each list is the newest
/// page of its kind; search reaches the rest.
struct ArticlesView: View {
    let screens: HubScreens
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var query = ""
    @State private var kind: String?
    @State private var remote: [HubSearchResult] = []
    @State private var pendingDelete: HubArticleSummary?
    @State private var problem: String?

    private static let kinds: [(kind: String?, title: String)] = [
        (nil, "All"), ("Concept", "Concepts"), ("Entity", "Entities"), ("Source", "Sources"), ("Synthesis", "Synthesis"),
    ]

    var body: some View {
        let model = screens.articleList(kind: kind)
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            kindChips
            HubListState(model: model) { articles in
                let shown = HubRows.filter(articles, query: query)
                List {
                    ForEach(shown) { article in
                        NavigationLink(value: AppRoute.article(ArticleRoute(id: article.id, title: article.title))) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(article.title).font(Typo.display(16, weight: .semibold)).foregroundStyle(palette.ink)
                                let summary = MarkdownBlocks.plainText(article.summary ?? "", limit: 220)
                                if !summary.isEmpty {
                                    Text(summary).font(Typo.ui(14)).foregroundStyle(palette.secondary).lines(2)
                                }
                                Text(HubRows.subtitle(of: article)).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                            }
                        }
                        .accessibilityIdentifier("article-row")
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Delete", role: .destructive) { pendingDelete = article }
                        }
                    }
                    if shown.isEmpty && remote.isEmpty {
                        Text(query.isEmpty ? "No articles yet." : "Nothing matches on this phone.").foregroundStyle(palette.secondary)
                    }
                    if let note = footnote(listed: articles.count) {
                        Text(note).font(Typo.ui(12)).foregroundStyle(palette.tertiary).accessibilityIdentifier("articles-footnote")
                    }
                    if !remote.isEmpty {
                        Section("On Mastisk") {
                            ForEach(remote) { result in
                                if result.kind == "article" {
                                    NavigationLink(value: AppRoute.article(ArticleRoute(id: result.targetID, title: result.title))) { remoteRow(result) }
                                } else {
                                    remoteRow(result)
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .accessibilityIdentifier("articles-list")
                .pageBackground(palette)
                .refreshable {
                    await screens.reloadArticleLists()
                    await app.refreshStatus()
                }
            }
            .id(kind ?? "all")
            if let problem { Text(problem).font(Typo.ui(13)).foregroundStyle(palette.danger).padding() }
        }
        .searchable(text: $query, prompt: "Search articles")
        .task(id: kind) { await model.loadIfStale() }
        .task { await screens.kindCounts.loadIfStale(maxAge: 600) }
        .task(id: query) { await searchServer() }
        .confirmationDialog("Delete this article?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { article in
            Button("Delete article", role: .destructive) { Task { await delete(article) } }
            Button("Cancel", role: .cancel) {}
        } message: { article in
            Text("\"\(article.title)\" is removed from Mastisk, with its links. This cannot be undone.")
        }
    }

    private var counts: [String: Int] {
        Dictionary((screens.kindCounts.state.value ?? []).map { ($0.kind, $0.count) }, uniquingKeysWith: { first, _ in first })
    }

    private var kindChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.kinds, id: \.title) { entry in
                    let count = entry.kind.map { counts[$0] } ?? (counts.isEmpty ? nil : counts.values.reduce(0, +))
                    Button { kind = entry.kind } label: {
                        Chip(count.map { "\(entry.title) \($0.formatted())" } ?? entry.title, isSelected: kind == entry.kind)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(count.map { "\(entry.title), \($0)" } ?? entry.title)
                    .accessibilityAddTraits(kind == entry.kind ? .isSelected : [])
                    .accessibilityIdentifier("kind-\(entry.title)")
                }
            }
            .padding(.horizontal, 16)
        }
        .background(palette.page)
    }

    /// The lists hold the newest page of the wiki, not all of it.
    private func footnote(listed: Int) -> String? {
        let total = kind.flatMap { counts[$0] } ?? (counts.isEmpty ? nil : counts.values.reduce(0, +))
        guard let total, total > listed, query.isEmpty else { return nil }
        return "Showing the newest \(listed.formatted()) of \(total.formatted()). Search finds the rest."
    }

    private func remoteRow(_ result: HubSearchResult) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(result.title).font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink)
            if let subtitle = result.subtitle { Text(MarkdownBlocks.plainText(subtitle, limit: 160)).font(Typo.ui(12)).foregroundStyle(palette.tertiary) }
        }
    }

    /// The server searches everything it holds; this only runs while it can be reached, and
    /// an offline search simply shows the local matches.
    private func searchServer() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2, let hub = app.hub else { remote = []; return }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        remote = (try? await hub.api.search(text)) ?? []
    }

    private func delete(_ article: HubArticleSummary) async {
        guard let hub = app.hub else { return }
        do {
            try await hub.deleteArticle(id: article.id)
            problem = nil
            remote.removeAll { $0.targetID == article.id }
            await screens.reloadArticleLists()
        } catch {
            problem = HubErrorText.message(for: error)
        }
    }
}

struct HubNotesView: View {
    let model: HubListModel<[HubNoteRow]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var problem: String?
    @State private var pendingDelete: HubNote?

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus, showsPending: false), openSync: openSync)
            HubListState(model: model) { rows in
                let groups = HubRows.noteGroups(rows)
                List {
                    if !groups.queued.isEmpty {
                        Section {
                            ForEach(groups.queued) { noteRow($0) }
                        } header: {
                            Text("Waiting to send (saved on this phone)").accessibilityIdentifier("notes-queued-header")
                        }
                    }
                    Section {
                        ForEach(groups.downloaded) { noteRow($0) }
                        if let empty = HubRows.emptyListText(noun: "notes", downloaded: groups.downloaded.count, hasFetched: model.state.fetchedAt != nil,
                                                             hint: "Capture one with the plus button.") {
                            Text(empty).foregroundStyle(palette.secondary).accessibilityIdentifier("notes-empty")
                        }
                    } header: {
                        if !groups.queued.isEmpty { Text("From Mastisk") }
                    }
                }
                .accessibilityIdentifier("hub-notes-list")
                .listStyle(.plain)
                .pageBackground(palette)
                .refreshable {
                    await model.reload()
                    await app.refreshStatus()
                }
            }
            if let problem {
                Text(problem).font(Typo.ui(13)).foregroundStyle(palette.danger).padding()
            }
        }
        .task { await model.loadIfStale() }
        .confirmationDialog("Delete this note?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { note in
            Button("Delete note", role: .destructive) { Task { await delete(note) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The note is removed from Mastisk.")
        }
    }

    @ViewBuilder private func noteRow(_ row: HubNoteRow) -> some View {
        let label = VStack(alignment: .leading, spacing: 3) {
            Text(HubRows.title(of: row)).font(Typo.ui(16)).foregroundStyle(palette.ink)
            // Plain text, no icon: an icon here indented the line and the separator
            // away from the title. A pending note already says "Waiting to send".
            Text(HubRows.subtitle(of: row, now: Date()))
                .font(Typo.ui(12)).foregroundStyle(palette.tertiary)
        }
        // A note opens as a page on the stack, so Back returns to the list, and a link in it does too.
        Group {
            if let note = row.note { NavigationLink(value: AppRoute.note(note.id)) { label } } else { label }
        }
        .accessibilityIdentifier("hub-note-row")
        // No full swipe: deleting takes the swipe and then a tap on Delete.
        .swipeActions(allowsFullSwipe: false) {
            if let note = row.note {
                Button("Delete", role: .destructive) { pendingDelete = note }
            }
        }
    }

    private func delete(_ note: HubNote) async {
        guard let hub = app.hub else { return }
        do {
            let outcome = try await hub.deleteNote(id: note.id)
            if case .rejected = outcome { problem = CaptureText.message(for: outcome).text } else { problem = nil }
        } catch {
            problem = error.localizedDescription
        }
        await model.showCurrent()
        await app.refreshStatus()
    }
}

/// A note from Mastisk as a page: its text (with links that open pages), tags and the pages it
/// is linked to. From the list on the phone until the full text arrives.
struct HubNoteScreen: View {
    let id: Int
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var loaded: HubNote?
    @State private var failed = false
    @State private var editing: NoteEdit?
    @State private var confirmingDelete = false
    @State private var problem: String?

    /// The file as it was when the editor opened, so a save can tell if it changed since.
    private struct NoteEdit: Identifiable {
        let id = UUID()
        let path: String
        let file: NoteFile
        let sha256: String
    }

    private var current: HubNote? { loaded ?? app.screens?.notes.state.value?.compactMap(\.note).first { $0.id == id } }
    private var text: String { current.flatMap { $0.body ?? $0.summary ?? $0.slug } ?? "" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let current {
                    MarkdownView(markdown: HumanText.body(text))
                    if loaded == nil, failed {
                        Text("The full text needs Mastisk. This is the summary saved on the phone.")
                            .font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                    }
                    if !current.tags.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) { ForEach(current.tags, id: \.self) { Chip("#\($0)") } }
                        }
                    }
                    relatedPages(current)
                } else if failed {
                    Text("This note needs Mastisk.").font(Typo.ui(14)).foregroundStyle(palette.secondary)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
                if let problem { Text(problem).font(Typo.ui(13)).foregroundStyle(palette.danger) }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(20)
        }
        .background(palette.page)
        .navigationTitle("Note")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    let label = MarkdownBlocks.plainText(text, limit: 80)
                    app.ask(scope: .note(id: id, label: label.isEmpty ? "Note \(id)" : label))
                } label: { Label("Ask about this", systemImage: "sparkles") }
                    .accessibilityIdentifier("ask-about-note")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { Task { await openEditor() } } label: { Label("Edit", systemImage: "pencil") }
                        .disabled(current?.path == nil)
                    Button(role: .destructive) { confirmingDelete = true } label: { Label("Delete", systemImage: "trash") }
                } label: { Label("More", systemImage: "ellipsis.circle") }
                    .accessibilityIdentifier("note-menu")
            }
        }
        .task { await load() }
        .sheet(item: $editing) { edit in
            MarkdownEditorSheet(heading: "Edit note", showsTitle: false, title: "", body: edit.file.body,
                                save: { _, body in try await save(edit, body: body) },
                                reload: { Task { await load() } })
                .environment(\.palette, palette)
        }
        .confirmationDialog("Delete this note?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete note", role: .destructive) { Task { await delete() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The note is removed from Mastisk.")
        }
    }

    /// The wiki pages Mastisk linked this note to, each a row that opens the page.
    @ViewBuilder private func relatedPages(_ note: HubNote) -> some View {
        if !note.relatedArticles.isEmpty {
            Text("Linked pages").sectionLabel(palette).padding(.top, 8)
            ForEach(note.relatedArticles, id: \.articleID) { link in
                let name = link.title.flatMap { $0.isEmpty ? nil : $0 } ?? HumanText.title(fromID: link.articleID)
                NavigationLink(value: AppRoute.article(ArticleRoute(id: link.articleID, title: name))) {
                    HStack(spacing: 8) {
                        Text(name).font(Typo.ui(15)).foregroundStyle(palette.accent).underline().lineLimit(3).multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.tertiary).accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("note-linked-page")
                Divider()
            }
        }
    }

    private func load() async {
        guard let hub = app.hub else { failed = true; return }
        do { loaded = try await hub.api.note(id: id); failed = false } catch { failed = true }
    }

    /// Edits go to the note's file, read now: the front matter stays as it is and the
    /// fingerprint of what was read is what a save is checked against.
    private func openEditor() async {
        guard let hub = app.hub, let path = current?.path else { return }
        do {
            let file = try await hub.api.vaultFile(path: path)
            editing = NoteEdit(path: path, file: NoteFile(file.content), sha256: file.sha256)
            problem = nil
        } catch {
            problem = HubErrorText.message(for: error)
        }
    }

    private func save(_ edit: NoteEdit, body: String) async throws {
        guard let hub = app.hub else { throw EditFailure.failed("Mastisk has no address. Set it in Settings.") }
        do {
            try await hub.api.saveVaultFile(path: edit.path, content: edit.file.joined(withBody: body), baseSHA256: edit.sha256)
        } catch {
            throw EditFailure(error)
        }
        await load()
        Task { await app.screens?.notes.reload() }
    }

    private func delete() async {
        guard let hub = app.hub else { return }
        do {
            let outcome = try await hub.deleteNote(id: id)
            if case .rejected = outcome { problem = CaptureText.message(for: outcome).text; return }
            Task { await app.screens?.notes.reload() }
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}
