import CoreaderKit
import CoreaderUI
import SwiftUI

/// A Mastisk article: from the cache at once, refreshed from the server when it can be.
/// Edit (title and Markdown body) and Delete are in the menu.
struct ArticleScreen: View {
    let route: ArticleRoute
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: HubSnapshot<HubArticle>?
    @State private var errorText: String?
    @State private var loading = true
    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var deleting = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(snapshot?.value.title ?? route.title).font(Typo.display(26, weight: .semibold)).foregroundStyle(palette.ink)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("article-title")
                if let snapshot {
                    if snapshot.isOffline, let fetched = snapshot.fetchedAt {
                        Label("Offline. Saved \(HubAge.text(since: fetched, now: Date())).", systemImage: "wifi.slash")
                            .font(Typo.ui(12)).foregroundStyle(palette.secondary)
                    }
                    byline(snapshot.value)
                    let summary = MarkdownBlocks.plainText(snapshot.value.summary ?? "")
                    if !summary.isEmpty {
                        Text(summary).font(Typo.serif(18, italic: true)).foregroundStyle(palette.secondary).lineSpacing(4)
                            .accessibilityIdentifier("article-summary")
                    }
                    MarkdownView(markdown: snapshot.value.bodyMarkdown).padding(.top, 4)
                    linked(snapshot.value)
                    ForEach(Array(snapshot.value.sourceList.enumerated()), id: \.offset) { _, source in
                        if let title = source.title ?? source.url {
                            if let link = source.url.flatMap(URL.init(string:)), WebReaderController.mayOpen(link) {
                                Link(title, destination: link).font(Typo.ui(13))
                            } else {
                                Text(title).font(Typo.ui(13)).foregroundStyle(palette.secondary)
                            }
                        }
                    }
                } else if loading {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
                if let errorText { Text(errorText).font(Typo.ui(13)).foregroundStyle(palette.danger) }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(20)
        }
        .background(palette.page)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    app.ask(scope: .article(id: route.id, title: snapshot?.value.title ?? route.title))
                } label: { Label("Ask about this", systemImage: "sparkles") }
                    .accessibilityIdentifier("ask-about-article")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { editing = true } label: { Label("Edit", systemImage: "pencil") }
                        .disabled(snapshot?.value.updatedAt == nil || snapshot?.isOffline == true)
                    Button(role: .destructive) { confirmingDelete = true } label: { Label("Delete", systemImage: "trash") }
                        .disabled(snapshot == nil)
                } label: { Label("More", systemImage: "ellipsis.circle") }
                    .accessibilityIdentifier("article-menu")
            }
        }
        .task { await load() }
        .sheet(isPresented: $editing) {
            if let article = snapshot?.value, let base = article.updatedAt {
                MarkdownEditorSheet(heading: "Edit article", showsTitle: true, title: article.title, body: article.bodyMarkdown,
                                    save: { title, body in try await save(title: title, body: body, base: base) },
                                    reload: { Task { await load() } })
                    .environment(\.palette, palette)
            }
        }
        .confirmationDialog("Delete this article?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete article", role: .destructive) { Task { await delete() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\"\(snapshot?.value.title ?? route.title)\" is removed from Mastisk, with its links. This cannot be undone.")
        }
    }

    private func byline(_ article: HubArticle) -> some View {
        HStack(spacing: 8) {
            Chip(article.kind)
            if let time = article.readingTime { Text(time).font(Typo.ui(12)).foregroundStyle(palette.tertiary) }
        }
    }

    /// The pages this one links to (Mastisk's `related`), and a way into the graph at this page.
    @ViewBuilder private func linked(_ article: HubArticle) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !article.related.isEmpty {
                Text("Linked").sectionLabel(palette)
                ForEach(article.related, id: \.id) { page in
                    NavigationLink(value: AppRoute.article(ArticleRoute(id: page.id, title: page.label ?? page.id))) {
                        HStack {
                            Text(page.label ?? page.id).font(Typo.ui(15)).foregroundStyle(palette.ink).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.tertiary).accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
            }
            Button {
                app.graphFocusID = article.id
                app.show(.graph)
            } label: {
                Label("Show in graph", systemImage: AppSection.graph.symbol).frame(minHeight: 44)
            }
            .accessibilityIdentifier("show-in-graph")
        }
        .padding(.top, 8)
    }

    private func load() async {
        guard let hub = app.hub else { return }
        snapshot = await hub.cachedArticle(id: route.id)
        do {
            snapshot = try await hub.refreshArticle(id: route.id)
            errorText = nil
        } catch {
            if snapshot == nil { errorText = HubErrorText.message(for: error) }
        }
        loading = false
    }

    private func save(title: String, body: String, base: String) async throws {
        guard let hub = app.hub else { throw EditFailure.failed("Mastisk has no address. Set it in Settings.") }
        do {
            let saved = try await hub.saveArticle(id: route.id, title: title, bodyMarkdown: body, baseUpdatedAt: base)
            snapshot = HubSnapshot(value: saved, fetchedAt: Date(), isOffline: false)
        } catch {
            throw EditFailure(error)
        }
        Task { await app.screens?.reloadArticleLists() }
    }

    private func delete() async {
        guard let hub = app.hub, !deleting else { return }
        deleting = true
        defer { deleting = false }
        do {
            try await hub.deleteArticle(id: route.id)
            Task { await app.screens?.reloadArticleLists() }
            dismiss()
        } catch {
            errorText = HubErrorText.message(for: error)
        }
    }
}
