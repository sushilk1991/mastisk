import CoreaderKit
import CoreaderUI
import SwiftUI

struct TodayView: View {
    let model: HubListModel<HubDigest>
    /// Today's to-dos come from the same list as the To-dos page.
    let todos: HubListModel<[HubTaskRow]>
    let extras: TodayExtras
    let routines: HubListModel<[HubRoutine]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @State private var choosingFocus = false
    @State private var guru = GuruGlance()
    @State private var routineProblem: String?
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
                    GuruTodaySection(glance: guru)
                    let sections = TodayExtrasSections(extras: extras, todos: todos.state.value ?? [], choosingFocus: $choosingFocus)
                    sections
                    sections.calendarSection
                    todaySection
                    routinesSection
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
            await routines.loadIfStale()
            await extras.load()
            await guru.load(app)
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

    /// Today's routines, to check off here. Nothing shows until there are some.
    @ViewBuilder private var routinesSection: some View {
        if let rows = routines.state.value, !rows.isEmpty {
            Section {
                ForEach(rows) { routine in RoutineRow(routine: routine, model: routines, problem: $routineProblem) }
                if let routineProblem { Text(routineProblem).font(Typo.ui(13)).foregroundStyle(palette.danger) }
                Button { app.show(.routines) } label: {
                    HStack { Text("All routines"); Spacer(); Image(systemName: "chevron.right").font(.caption) }.frame(minHeight: 44)
                }
                .accessibilityIdentifier("today-all-routines")
            } header: {
                HStack { Text("Routines"); Spacer(); Text("\(rows.filter(\.completedToday).count)/\(rows.count)").foregroundStyle(palette.tertiary) }
            }
            .accessibilityIdentifier("today-routines")
        }
    }

    private func refresh() async {
        await model.reload()
        await todos.reload()
        await routines.reload()
        await extras.reload()
        await guru.load(app)
        await app.refreshStatus()
        // So today's threads read offline.
        await app.hub?.prefetchDigestArticles()
    }
}
