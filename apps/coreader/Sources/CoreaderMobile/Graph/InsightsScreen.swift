import CoreaderKit
import CoreaderUI
import SwiftUI

/// Reading and wiki figures in one scroll: streak, time read, books finished, highlights, the
/// wiki's growth and its biggest clusters. Reading figures come from the library mirror
/// (`reading-log.json`, the shelf, the notes), wiki figures from Mastisk; either half is
/// simply left out when its source has nothing.
struct InsightsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var insights: ReadingInsights?
    @State private var growth: HubGrowth?
    @State private var readingRange = Range.weeks
    @State private var growthSeries = Growth.pages

    enum Range: String, CaseIterable, Identifiable { case days = "30 days", weeks = "12 weeks"; var id: String { rawValue } }
    enum Growth: String, CaseIterable, Identifiable { case pages = "Pages", notes = "Notes"; var id: String { rawValue } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let insights {
                    tiles(insights)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 16, alignment: .top)], spacing: 16) {
                        readingCard(insights)
                        highlightsCard(insights)
                        wikiGrowthCard
                        clustersCard
                        connectedCard
                        ideasCard
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                }
            }
            .padding(16)
        }
        .background(palette.page)
        .navigationTitle("Insights")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: app.libraryTick) { await loadReading() }
        .task { await loadWiki() }
        .refreshable { await loadReading(); await loadWiki(force: true) }
    }

    // MARK: Tiles

    /// Two rows of two: four tiles side by side are too narrow on a phone. `StatTiles` keeps each row one height.
    private func tiles(_ insights: ReadingInsights) -> some View {
        VStack(spacing: 8) {
            StatTiles([("\(insights.streak)", "day streak"),
                       (ReadingInsights.duration(minutes: insights.minutesThisWeek), "read this week")])
            StatTiles([("\(insights.booksFinishedThisYear)", "finished this year"),
                       (insights.highlightsTotal.formatted(), "highlights and notes")])
        }
        .accessibilityIdentifier("insights-tiles")
    }

    // MARK: Reading

    private func readingCard(_ insights: ReadingInsights) -> some View {
        let points = readingRange == .days ? insights.dailyMinutes : insights.weeklyMinutes
        let hasData = points.contains { $0.value > 0 }
        return card("Reading time", detail: readingDetail(insights)) {
            Picker("Range", selection: $readingRange) { ForEach(Range.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            if hasData {
                SeriesChart(points.map { .init(date: $0.date, value: $0.value) }, unit: "minutes",
                            granularity: readingRange == .days ? .day : .weekOfYear, height: 150)
                Text("Longest streak \(insights.longestStreak) \(insights.longestStreak == 1 ? "day" : "days")")
                    .font(Typo.ui(12)).foregroundStyle(palette.tertiary)
            } else {
                empty("Read for five minutes to start a streak.")
            }
        }
    }

    /// The line under the title describes the range the chart shows.
    private func readingDetail(_ insights: ReadingInsights) -> String {
        switch readingRange {
        case .days:
            return "\(ReadingInsights.duration(minutes: insights.minutesLast30Days)) over \(insights.activeDays) of the last 30 days"
        case .weeks:
            let minutes = Int(insights.weeklyMinutes.reduce(0) { $0 + $1.value })
            return "\(ReadingInsights.duration(minutes: minutes)) over the last \(insights.weeklyMinutes.count) weeks"
        }
    }

    private func highlightsCard(_ insights: ReadingInsights) -> some View {
        card("Highlights per week", detail: highlightsDetail(insights)) {
            if insights.weeklyHighlights.contains(where: { $0.value > 0 }) {
                SeriesChart(insights.weeklyHighlights.map { .init(date: $0.date, value: $0.value) }, unit: "highlights",
                            granularity: .weekOfYear, height: 150)
            } else {
                empty("Highlights and notes you make show up here.")
            }
        }
    }

    private func highlightsDetail(_ insights: ReadingInsights) -> String {
        let total = Int(insights.weeklyHighlights.reduce(0) { $0 + $1.value })
        return "\(total.formatted()) in the last \(insights.weeklyHighlights.count) weeks"
    }

    // MARK: Wiki

    private var wikiGrowthCard: some View {
        card("Wiki growth", detail: growthDetail) {
            if let growth, growth.weeks.contains(where: { $0.articles + $0.notes > 0 }) {
                Picker("Series", selection: $growthSeries) { ForEach(Growth.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                SeriesChart(growth.weeks.compactMap { week -> SeriesChart.Point? in
                    guard let date = Self.day(week.week) else { return nil }
                    return .init(date: date, value: Double(growthSeries == .pages ? week.articles : week.notes))
                }, unit: growthSeries == .pages ? "new pages" : "notes", granularity: .weekOfYear, height: 150)
            } else if app.hub == nil {
                empty("Connect to Mastisk to see how the wiki grows.")
            } else {
                empty(growth == nil ? "Loading…" : "Nothing new in the last twelve weeks.")
            }
        }
    }

    private var growthDetail: String? {
        guard let last = growth?.weeks.last else { return nil }
        return "This week: \(last.articles.formatted()) new pages, \(last.notes.formatted()) notes"
    }

    private var wiki: GraphData? { app.graphStore.wiki.data }

    @ViewBuilder private var clustersCard: some View {
        if let wiki {
            card("Clusters", detail: "\(wiki.nodes.count.formatted()) pages, \(wiki.edgeCount.formatted()) links") {
                RankedBars(wiki.kinds.sorted { $0.count > $1.count }.map {
                    .init(label: $0.name, value: $0.count, tint: GraphStyle.color(forKind: $0.name))
                })
            }
        }
    }

    @ViewBuilder private var connectedCard: some View {
        if let wiki {
            let top = wiki.nodes.indices.sorted { (wiki.nodes[$0].degree, wiki.nodes[$1].title) > (wiki.nodes[$1].degree, wiki.nodes[$0].title) }.prefix(5)
            card("Most connected pages", detail: nil) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(top), id: \.self) { index in
                        NavigationLink(value: AppRoute.article(ArticleRoute(id: wiki.nodes[index].id, title: wiki.nodes[index].title))) {
                            HStack {
                                Text(wiki.nodes[index].title).font(Typo.ui(14)).foregroundStyle(palette.ink).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer(minLength: 8)
                                Text("\(wiki.nodes[index].degree)").font(Typo.ui(14).monospacedDigit()).foregroundStyle(palette.secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.tertiary).accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue("\(wiki.nodes[index].degree) links")
                        Divider()
                    }
                }
            }
        }
    }

    @ViewBuilder private var ideasCard: some View {
        if let books = app.graphStore.books.data, let conceptKind = books.kinds.first(where: { $0.name == "Concepts" })?.id {
            let top = books.nodes.filter { $0.kind == conceptKind && $0.degree > 1 }.sorted { ($0.degree, $1.title) > ($1.degree, $0.title) }.prefix(6)
            if !top.isEmpty {
                card("Ideas across your books", detail: "Mentions in your highlights and tags") {
                    RankedBars(top.map { .init(label: $0.title.capitalized, value: $0.degree, tint: GraphStyle.color(forKind: "Concepts")) })
                }
            }
        }
    }

    // MARK: Pieces

    private func card<Content: View>(_ title: String, detail: String?, @ViewBuilder content: () -> Content) -> some View {
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(Typo.display(17, weight: .semibold)).foregroundStyle(palette.ink).accessibilityAddTraits(.isHeader)
                if let detail { Text(detail).font(Typo.ui(13)).foregroundStyle(palette.secondary) }
                content()
            }
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(Typo.ui(14)).foregroundStyle(palette.secondary).frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
    }

    /// "2026-12-14" as that day in the reader's calendar, so a week's bar lands in the week
    /// the server meant whatever the time zone.
    private static func day(_ text: String) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    // MARK: Loading

    private func loadReading() async {
        guard let library = app.library, let writer = app.writer else { insights = .make(log: ReadingLog(), books: [], highlightDates: []); return }
        let books = app.books.map(\.book)
        let made = await Task.detached(priority: .userInitiated) { () -> ReadingInsights in
            let log = ReadingLogStore(libraryRoot: library.root).load()
            let dates = ((try? await writer.allNotes()) ?? []).map(\.annotation.createdAt)
            return ReadingInsights.make(log: log, books: books, highlightDates: dates)
        }.value
        insights = made
        // The ideas card reads the local graph; building it is the slow part, so it comes last.
        await app.graphStore.loadBooks(writer, tick: app.libraryTick)
    }

    private func loadWiki(force: Bool = false) async {
        guard let hub = app.hub else { return }
        growth = await hub.cachedGrowth()?.value
        async let graph: Void = app.graphStore.loadWiki(hub, maxAge: force ? 0 : 300)
        if let fresh = try? await hub.refreshGrowth() { growth = fresh.value }
        await graph
    }
}
