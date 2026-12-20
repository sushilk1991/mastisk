import CoreaderKit
import CoreaderUI
import SwiftUI

/// The days that have a digest, a month at a time, newest first.
struct DigestHistoryView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var month = Calendar.current.dateComponents([.year, .month], from: Date())
    @State private var days: [String]?
    @State private var problem: String?

    private var today: String { TodoDay.string(Date()) }
    private var monthDate: Date { Calendar.current.date(from: month) ?? Date() }
    private var isCurrentMonth: Bool { month == Calendar.current.dateComponents([.year, .month], from: Date()) }

    var body: some View {
        List {
            Section {
                HStack {
                    Button { move(-1) } label: { Image(systemName: "chevron.left").tapTarget() }
                        .accessibilityLabel("Previous month")
                    Spacer()
                    Text(monthDate.formatted(.dateTime.month(.wide).year())).font(Typo.display(18, weight: .semibold)).foregroundStyle(palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { move(1) } label: { Image(systemName: "chevron.right").tapTarget() }
                        .disabled(isCurrentMonth)
                        .accessibilityLabel("Next month")
                }
                .buttonStyle(.borderless)
            }
            Section {
                if let days {
                    if days.isEmpty { Text("No digests this month.").foregroundStyle(palette.secondary) }
                    ForEach(days.sorted(by: >), id: \.self) { day in
                        NavigationLink(value: AppRoute.digestDay(day)) {
                            ListRow(TodoDay.title(day, today: today) == TodoDay.short(day, today: today) ? TodoDay.short(day, today: today) : "\(TodoDay.title(day, today: today)), \(TodoDay.short(day, today: today))", symbol: "newspaper")
                        }
                        .accessibilityIdentifier("digest-day-row")
                    }
                } else if let problem {
                    Text(problem).font(Typo.ui(14)).foregroundStyle(palette.danger)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("digest-history")
        .pageBackground(palette)
        .navigationTitle("Earlier digests")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: month) { await load() }
    }

    private func move(_ by: Int) {
        guard let moved = Calendar.current.date(byAdding: .month, value: by, to: monthDate) else { return }
        days = nil
        month = Calendar.current.dateComponents([.year, .month], from: moved)
    }

    private func load() async {
        guard let hub = app.hub, let year = month.year, let number = month.month else { return }
        if let cached = await hub.cachedDigestDays(year: year, month: number) { days = cached.value }
        do {
            days = try await hub.refreshDigestDays(year: year, month: number).value
            problem = nil
        } catch {
            if days == nil { problem = HubErrorText.message(for: error) }
        }
    }
}

/// The digest of one earlier day, with a way to step to the day before and after.
struct DigestDayView: View {
    @State var day: String
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var digest: HubDigest?
    @State private var problem: String?
    @ScaledMetric(relativeTo: .body) private var tileWidth: CGFloat = 92

    init(day: String) { _day = State(initialValue: day) }

    var body: some View {
        List {
            if let digest {
                Section {
                    Text(digest.date ?? day).font(Typo.display(20)).foregroundStyle(palette.ink)
                    Button {
                        app.ask(scope: .digest(isoDate: digest.isoDate, label: digest.date))
                    } label: {
                        Label("Ask about this digest", systemImage: "sparkles").frame(minHeight: 44, alignment: .leading)
                    }
                    let figures = HubRows.digestFigures(digest)
                    if !figures.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 8, alignment: .top)], alignment: .leading, spacing: 8) {
                            ForEach(figures, id: \.label) { StatTile(value: "\($0.value)", label: $0.label) }
                        }
                    }
                    HStack {
                        Button { step(digest.prevDate) } label: { Label("Earlier", systemImage: "chevron.left") }
                            .disabled(digest.prevDate == nil)
                        Spacer()
                        Button { step(digest.nextDate) } label: { Label("Later", systemImage: "chevron.right").labelStyle(TrailingIconLabel()) }
                            .disabled(digest.nextDate == nil)
                    }
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                }
                Section(HubRows.digestThreadsHeader(digest)) {
                    let rows = HubRows.digestThreads(digest)
                    if rows.isEmpty { Text("Nothing surfaced that day.").foregroundStyle(palette.secondary) }
                    ForEach(rows) { row in
                        NavigationLink(value: AppRoute.article(ArticleRoute(id: row.id, title: row.title))) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.title).font(Typo.display(16, weight: .semibold)).foregroundStyle(palette.ink).lines(2)
                                if !row.preview.isEmpty { Text(row.preview).font(Typo.ui(14)).foregroundStyle(palette.secondary).lines(3) }
                                if !row.detail.isEmpty { Text(row.detail).font(Typo.ui(12)).foregroundStyle(palette.tertiary).lines(1) }
                            }
                        }
                    }
                }
            } else if let problem {
                Section { Text(problem).font(Typo.ui(14)).foregroundStyle(palette.danger) }
            } else {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("digest-day")
        .pageBackground(palette)
        .navigationTitle(TodoDay.short(day, today: TodoDay.string(Date())))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: day) { await load() }
    }

    private func step(_ next: String?) {
        guard let next else { return }
        digest = nil
        day = next
    }

    private func load() async {
        guard let hub = app.hub else { return }
        if let cached = await hub.cachedDigest(date: day) { digest = cached.value }
        do {
            digest = try await hub.refreshDigest(date: day).value
            problem = nil
        } catch {
            if digest == nil { problem = HubErrorText.message(for: error) }
        }
    }
}

/// A label with its icon after the text, for a "next" button.
private struct TrailingIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) { configuration.title; configuration.icon }
    }
}
