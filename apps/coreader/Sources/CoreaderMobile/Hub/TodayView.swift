import CoreaderKit
import CoreaderUI
import SwiftUI

struct TodayView: View {
    let model: HubListModel<HubDigest>
    /// Today's to-dos come from the same list as the To-dos page.
    let todos: HubListModel<[HubTaskRow]>
    let extras: TodayExtras
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @State private var choosingFocus = false
    @Environment(\.palette) private var palette
    /// The stat tiles wrap onto as many rows as the width and text size need, so none is
    /// ever cut off at the edge.
    @ScaledMetric(relativeTo: .body) private var tileWidth: CGFloat = 92

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { digest in
                List {
                    Section {
                        if let date = digest.date { Text(date).font(Typo.display(20)).foregroundStyle(palette.ink) }
                        Button {
                            app.ask(scope: .digest(isoDate: digest.isoDate, label: digest.date))
                        } label: {
                            Label("Ask about this digest", systemImage: "sparkles").frame(minHeight: 44, alignment: .leading)
                        }
                        .accessibilityIdentifier("ask-about-digest")
                        let figures = HubRows.digestFigures(digest)
                        if !figures.isEmpty {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 8, alignment: .top)], alignment: .leading, spacing: 8) {
                                ForEach(figures, id: \.label) { counter in
                                    StatTile(value: "\(counter.value)", label: counter.label)
                                        .accessibilityIdentifier("today-stat")
                                }
                            }
                        }
                    }
                    let sections = TodayExtrasSections(extras: extras, todos: todos.state.value ?? [], choosingFocus: $choosingFocus)
                    sections
                    todaySection
                    sections.attentionSections
                    Section("Journal") {
                        JournalLogField(day: TodoDay.string(Date())) { await extras.reload() }
                        NavigationLink(value: AppRoute.journalDay(TodoDay.string(Date()))) {
                            ListRow("Today's journal", subtitle: "The log, mood and energy for today", symbol: AppSection.journal.symbol)
                        }
                        .accessibilityIdentifier("today-journal")
                    }
                    Section {
                        NavigationLink(value: AppRoute.digestHistory) {
                            ListRow("Earlier digests", subtitle: "Pick a day to see what surfaced", symbol: "calendar")
                        }
                        .accessibilityIdentifier("today-digest-history")
                        NavigationLink(value: AppRoute.section(.insights)) {
                            ListRow("Insights", subtitle: "Reading time, streak and how the wiki grows", symbol: AppSection.insights.symbol)
                        }
                        .accessibilityIdentifier("today-insights")
                    }
                    Section(HubRows.digestThreadsHeader(digest)) {
                        let rows = HubRows.digestThreads(digest)
                        if rows.isEmpty { Text("Nothing surfaced today.").foregroundStyle(palette.secondary) }
                        ForEach(rows) { row in
                            NavigationLink(value: AppRoute.article(ArticleRoute(id: row.id, title: row.title))) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(row.title).font(Typo.display(16, weight: .semibold)).foregroundStyle(palette.ink)
                                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                    if !row.preview.isEmpty { Text(row.preview).font(Typo.ui(14)).foregroundStyle(palette.secondary).lines(3) }
                                    if !row.detail.isEmpty { Text(row.detail).font(Typo.ui(12)).foregroundStyle(palette.tertiary).lines(1) }
                                }
                            }
                        }
                    }
                    if !digest.queue.isEmpty {
                        Section("Queued by agents") {
                            ForEach(digest.queue, id: \.self) { Text($0).font(Typo.ui(14)) }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .accessibilityIdentifier("today-list")
                .pageBackground(palette)
                .refreshable { await refresh() }
                .sheet(isPresented: $choosingFocus) {
                    FocusPicker(extras: extras, todos: todos.state.value ?? []).environment(\.palette, palette)
                }
            }
        }
        .task {
            await model.loadIfStale()
            await todos.loadIfStale()
            await extras.load()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { app.show(.search) } label: { Label("Search", systemImage: AppSection.search.symbol) }
                    .accessibilityIdentifier("today-search")
            }
        }
    }

    /// What is due today and what is overdue: the top of the To-dos page.
    @ViewBuilder private var todaySection: some View {
        let today = TodoDay.string(Date())
        let due = TodoAgenda(todos.state.value ?? [], today: today).today
        Section {
            if due.isEmpty {
                Text(todos.state.value == nil ? "To-dos have not loaded yet." : "Nothing due today.").foregroundStyle(palette.secondary)
                    .accessibilityIdentifier("today-todos-empty")
            }
            ForEach(due.prefix(5)) { row in
                TodoRowView(row: row, today: today, showsDay: true, onEdit: nil, onToggle: { Task { _ = await TodoWriter(app: app).toggle(row) } })
            }
            Button { app.show(.todos) } label: {
                HStack { Text(due.count > 5 ? "All to-dos (\(due.count - 5) more today)" : "All to-dos"); Spacer(); Image(systemName: "chevron.right").font(.caption) }
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("today-all-todos")
        } header: {
            Text("To-dos today").accessibilityIdentifier("today-todos-header")
        }
    }

    private func refresh() async {
        await model.reload()
        await todos.reload()
        await extras.reload()
        await app.refreshStatus()
        // So today's threads read offline.
        await app.hub?.prefetchDigestArticles()
    }
}

/// A Mastisk article: from the cache at once, refreshed from the server when it can be.
struct ArticleScreen: View {
    let route: ArticleRoute
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var snapshot: HubSnapshot<HubArticle>?
    @State private var errorText: String?
    @State private var loading = true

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
                    if let time = snapshot.value.readingTime { Text(time).font(Typo.ui(12)).foregroundStyle(palette.tertiary) }
                    ForEach(Array(MarkdownBlocks.parse(snapshot.value.bodyMarkdown).enumerated()), id: \.offset) { _, block in
                        MarkdownBlockView(block: block)
                    }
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
        }
        .task { await load() }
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
}

struct MarkdownBlockView: View {
    let block: MarkdownBlock
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    /// The text comes from web pages and from a model that read them, so a link in it is only
    /// followed when `LinkTarget` knows it (a book, an article, a web or mail address), never
    /// another app's scheme.
    var body: some View {
        content.environment(\.openURL, OpenURLAction { url in
            guard let target = LinkTarget.parse(url.absoluteString) else { return .discarded }
            app.follow(target)
            return .handled
        })
    }

    @ViewBuilder private var content: some View {
        switch block {
        case .heading(let level, let text):
            styled(text).font(Typo.display(level == 1 ? 22 : level == 2 ? 19 : 17, weight: .semibold)).foregroundStyle(palette.ink).padding(.top, 6)
        case .paragraph(let text):
            styled(text).font(Typo.serif(17)).foregroundStyle(palette.ink).lineSpacing(4)
        case .listItem(let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).font(Typo.serif(17)).foregroundStyle(palette.tertiary)
                styled(text).font(Typo.serif(17)).foregroundStyle(palette.ink).lineSpacing(4)
            }
        case .quote(let text):
            styled(text).font(Typo.serif(17, italic: true)).foregroundStyle(palette.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(palette.rule).frame(width: 3) }
        case .code(let text):
            Text(text).font(.system(.footnote, design: .monospaced)).padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
        case .rule:
            Divider()
        }
    }

    /// Inline Markdown (bold, italics, links) as the system renders it; text it cannot
    /// parse shows as it is.
    private func styled(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attributed = try? AttributedString(markdown: text, options: options) { return Text(attributed) }
        return Text(text)
    }
}
