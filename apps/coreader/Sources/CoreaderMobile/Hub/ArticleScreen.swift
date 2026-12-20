import CoreaderKit
import CoreaderUI
import SwiftUI

/// A Mastisk article: from the cache at once, refreshed from the server when it can be.
/// What it shows is for reading: the title, summary, text, related pages, pages that link
/// here and sources. Ids, commit hashes and file paths in the text are left out
/// (`HumanText`); the page on the server is unchanged. Edit, Write a thread and Delete are in the menu.
struct ArticleScreen: View {
    let route: ArticleRoute
    /// The page shown: the link's id, or the page found for its name when that id is not in the wiki.
    @State private var articleID: String
    @State private var notFound = false
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: HubSnapshot<HubArticle>?
    @State private var errorText: String?
    @State private var loading = true
    @State private var editing = false
    @State private var editBase: HubArticle?
    @State private var confirmingDelete = false
    @State private var deleting = false
    @State private var writingThread = false

    init(route: ArticleRoute) {
        self.route = route
        _articleID = State(initialValue: route.id)
    }

    /// While the page loads, a link that carried only an id shows it as words.
    private var title: String { snapshot?.value.title ?? HumanText.title(fromID: route.title) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(Typo.display(26, weight: .semibold)).foregroundStyle(palette.ink)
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
                    MarkdownView(markdown: HumanText.body(snapshot.value.bodyMarkdown)).padding(.top, 4)
                    linked(snapshot.value)
                } else if notFound {
                    // A link to a page that is not written yet is normal in a wiki: said once, quietly.
                    EmptyState(symbol: "doc.text.magnifyingglass", title: "Not in your wiki yet",
                               message: "A page links to this name, but nothing has been written for it.",
                               actionTitle: "Search for it") {
                        app.searchSeed = title
                        app.open(.section(.search))
                    }
                    .accessibilityIdentifier("article-not-found")
                } else if loading {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
                if let errorText { Text(errorText).font(Typo.ui(13)).foregroundStyle(palette.danger) }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(20)
        }
        .background(palette.page)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    app.ask(scope: .article(id: articleID, title: title))
                } label: { Label("Ask about this", systemImage: "sparkles") }
                    .accessibilityIdentifier("ask-about-article")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { editBase = snapshot?.value; editing = editBase != nil } label: { Label("Edit", systemImage: "pencil") }
                        .disabled(snapshot?.value.updatedAt == nil || snapshot?.isOffline == true)
                    Button { Task { await writeThread() } } label: { Label("Write a thread", systemImage: AppSection.threads.symbol) }
                        .disabled(snapshot == nil || writingThread)
                        .accessibilityIdentifier("write-thread")
                    Button(role: .destructive) { confirmingDelete = true } label: { Label("Delete", systemImage: "trash") }
                        .disabled(snapshot == nil)
                } label: { Label("More", systemImage: "ellipsis.circle") }
                    .accessibilityIdentifier("article-menu")
            }
        }
        .task { await load() }
        .sheet(isPresented: $editing) {
            // The article as it was when Edit was tapped: a refresh landing while the sheet is open
            // must not hand the old draft a newer base, or it would pass the server's conflict checks.
            if let article = editBase, let base = article.updatedAt {
                MarkdownEditorSheet(heading: "Edit article", showsTitle: true, title: article.title, body: article.bodyMarkdown,
                                    save: { title, body in try await save(title: title, body: body, base: base, baseBody: article.bodyMarkdown) },
                                    reload: { Task { await load() } })
                    .environment(\.palette, palette)
            }
        }
        .confirmationDialog("Delete this article?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete article", role: .destructive) { Task { await delete() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\"\(title)\" is removed from Mastisk, with its links. This cannot be undone.")
        }
    }

    private func byline(_ article: HubArticle) -> some View {
        HStack(spacing: 8) {
            Chip(article.kind)
            if let time = article.readingTime { Text(time).font(Typo.ui(12)).foregroundStyle(palette.tertiary) }
        }
    }

    /// Pages this one links to and pages that link to it, each a full-width row that opens
    /// the page, then sources, then a way into the graph at this page.
    @ViewBuilder private func linked(_ article: HubArticle) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            pageList("Related", id: "article-related-row", article.related.map { ($0.id, $0.label) })
            pageList("Linked from", id: "article-backlink-row", article.backlinks.map { ($0.id, $0.title) })
            let sources = article.sourceList.compactMap { source in (source.title ?? source.url).map { ($0, source.url.flatMap(URL.init(string:))) } }
            if !sources.isEmpty {
                Text("Sources").sectionLabel(palette).padding(.top, 8)
                ForEach(Array(sources.enumerated()), id: \.offset) { _, source in
                    if let url = source.1, WebReaderController.mayOpen(url) {
                        Button { app.follow(.web(url)) } label: { linkRow(source.0, symbol: "arrow.up.right") }
                            .buttonStyle(.plain)
                    } else {
                        Text(source.0).font(Typo.ui(15)).foregroundStyle(palette.secondary).frame(minHeight: 44, alignment: .leading)
                    }
                    Divider()
                }
            }
            Button {
                app.graphFocusID = article.id
                app.open(.section(.graph))
            } label: {
                Label("Show in graph", systemImage: AppSection.graph.symbol).frame(minHeight: 44)
            }
            .accessibilityIdentifier("show-in-graph")
        }
        .padding(.top, 8)
    }

    @ViewBuilder private func pageList(_ heading: String, id identifier: String, _ pages: [(id: String, title: String?)]) -> some View {
        if !pages.isEmpty {
            Text(heading).sectionLabel(palette).padding(.top, 8)
            ForEach(pages, id: \.id) { page in
                let name = page.title.flatMap { $0.isEmpty ? nil : $0 } ?? HumanText.title(fromID: page.id)
                NavigationLink(value: AppRoute.article(ArticleRoute(id: page.id, title: name))) { linkRow(name, symbol: "chevron.right") }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(identifier)
                Divider()
            }
        }
    }

    private func linkRow(_ text: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Text(text).font(Typo.ui(15)).foregroundStyle(palette.accent).underline().lineLimit(3).multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Image(systemName: symbol).font(.caption).foregroundStyle(palette.tertiary).accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    /// A draft thread about this page; it opens as soon as Mastisk has taken it, and shows the
    /// writing. Nothing is posted anywhere.
    private func writeThread() async {
        guard let hub = app.hub, let article = snapshot?.value else { return }
        writingThread = true
        defer { writingThread = false }
        let summary = MarkdownBlocks.plainText(article.summary ?? "")
        let theme = String("Write about \(article.title). \(summary)".prefix(500))
        do {
            app.open(.tweetThread(try await hub.api.createTweetThread(theme: theme)), fallback: .threads)
        } catch {
            errorText = HubErrorText.message(for: error)
        }
    }

    private func load() async {
        guard let hub = app.hub else { return }
        snapshot = await hub.cachedArticle(id: articleID)
        do {
            snapshot = try await hub.refreshArticle(id: articleID)
            errorText = nil
            notFound = false
        } catch {
            if case HubError.http(404, _) = error {
                if snapshot != nil {
                    errorText = "This page is no longer in your wiki."
                } else if let found = await pageNamed(by: hub), found != articleID {
                    articleID = found
                    await load()
                    return
                } else {
                    notFound = true
                }
            } else if snapshot == nil { errorText = HubErrorText.message(for: error) }
        }
        loading = false
    }

    /// A link's id can be a guess (`[[Page]]` is `page`). The page it names, if the wiki has it
    /// under another id: the article whose title is that name.
    private func pageNamed(by hub: HubStore) async -> String? {
        let name = HumanText.title(fromID: route.title)
        guard let hits = try? await hub.api.search(name, limit: 8) else { return nil }
        return HubRows.articleID(forLink: name, in: hits)
    }

    private func save(title: String, body: String, base: String, baseBody: String) async throws {
        guard let hub = app.hub else { throw EditFailure.failed("Mastisk has no address. Set it in Settings.") }
        do {
            let saved = try await hub.saveArticle(id: articleID, title: title, bodyMarkdown: body, baseUpdatedAt: base, baseBodyMarkdown: baseBody)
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
            try await hub.deleteArticle(id: articleID)
            Task { await app.screens?.reloadArticleLists() }
            dismiss()
        } catch {
            errorText = HubErrorText.message(for: error)
        }
    }
}
