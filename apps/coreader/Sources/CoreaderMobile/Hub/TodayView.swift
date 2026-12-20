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
                            StatTiles(figures.map { ("\($0.value)", $0.label) }, tileIdentifier: "today-stat")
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
                        ForEach(rows) { DigestThreadCell(row: $0) }
                    }
                    if !digest.queue.isEmpty {
                        Section("Queued by agents") {
                            ForEach(digest.queue, id: \.self) { Text(MarkdownBlocks.plainText($0)).font(Typo.ui(14)) }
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
        // A to-do in the Top 3 focus is not listed twice.
        let focused = Set(extras.focus.map(\.uid))
        let due = TodoAgenda(todos.state.value ?? [], today: today).today.filter { !focused.contains($0.task.uid) }
        if due.isEmpty {
            // Nothing to list: one muted row that still leads to the to-dos.
            Section {
                Button { app.show(.todos) } label: {
                    HStack {
                        Text(todos.state.value == nil ? "To-dos have not loaded yet." : "Nothing due today.").foregroundStyle(palette.secondary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.tertiary)
                    }
                    .frame(minHeight: 44)
                }
                .accessibilityIdentifier("today-all-todos")
            }
        } else {
            Section {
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
