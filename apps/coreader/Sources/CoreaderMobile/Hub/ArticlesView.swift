import CoreaderKit
import CoreaderUI
import SwiftUI

struct ArticlesView: View {
    let model: HubListModel<[HubArticleSummary]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var query = ""
    @State private var remote: [HubSearchResult] = []

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { articles in
                let shown = HubRows.filter(articles, query: query)
                List {
                    ForEach(shown) { article in
                        NavigationLink(value: AppRoute.article(ArticleRoute(id: article.id, title: article.title))) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(article.title).font(Typo.display(16, weight: .semibold)).foregroundStyle(palette.ink)
                                if let summary = article.summary, !summary.isEmpty {
                                    Text(summary).font(Typo.ui(14)).foregroundStyle(palette.secondary).lines(2)
                                }
                                Text(HubRows.subtitle(of: article)).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                            }
                        }
                        .accessibilityIdentifier("article-row")
                    }
                    if shown.isEmpty && remote.isEmpty {
                        Text(query.isEmpty ? "No articles yet." : "Nothing matches on this phone.").foregroundStyle(palette.secondary)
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
                    await model.reload()
                    await app.refreshStatus()
                }
            }
        }
        .searchable(text: $query, prompt: "Search articles")
        .task { await model.loadIfStale() }
        .task(id: query) { await searchServer() }
    }

    private func remoteRow(_ result: HubSearchResult) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(result.title).font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink)
            if let subtitle = result.subtitle { Text(subtitle).font(Typo.ui(12)).foregroundStyle(palette.tertiary) }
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
}

struct HubNotesView: View {
    let model: HubListModel<[HubNoteRow]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var problem: String?
    @State private var detail: HubNote?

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
        .sheet(item: $detail) { note in
            HubNoteDetail(note: note).environment(\.palette, palette)
                .presentationDetents([.medium, .large])
        }
    }

    private func noteRow(_ row: HubNoteRow) -> some View {
        Button { detail = row.note } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(HubRows.title(of: row)).font(Typo.ui(16)).foregroundStyle(palette.ink)
                Label(HubRows.subtitle(of: row, now: Date()), systemImage: row.isPending ? "clock" : "note.text")
                    .font(Typo.ui(12)).foregroundStyle(palette.tertiary)
            }
        }
        .accessibilityIdentifier("hub-note-row")
        // No full swipe: deleting takes the swipe and then a tap on Delete.
        .swipeActions(allowsFullSwipe: false) {
            if let note = row.note {
                Button("Delete", role: .destructive) { Task { await delete(note) } }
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

private struct HubNoteDetail: View {
    let note: HubNote
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var body_: String?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(body_ ?? note.summary ?? note.slug ?? "")
                        .font(Typo.serif(17)).foregroundStyle(palette.ink).textSelection(.enabled)
                    if body_ == nil, failed {
                        Text("The full text needs Mastisk. This is the summary saved on the phone.")
                            .font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                    }
                    if !note.tags.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) { ForEach(note.tags, id: \.self) { Chip("#\($0)") } }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .navigationTitle("Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        let label = (body_ ?? note.summary ?? note.slug ?? "Note \(note.id)").split(separator: "\n").first.map { String($0.prefix(80)) } ?? "Note"
                        dismiss()
                        app.ask(scope: .note(id: note.id, label: label))
                    } label: { Label("Ask about this", systemImage: "sparkles") }
                        .accessibilityIdentifier("ask-about-note")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            .task {
                guard let hub = app.hub else { return }
                do { body_ = try await hub.api.note(id: note.id).body } catch { failed = true }
            }
        }
    }
}
