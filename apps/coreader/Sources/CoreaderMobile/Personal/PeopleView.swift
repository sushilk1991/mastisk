import CoreaderKit
import CoreaderUI
import SwiftUI

/// The people you keep track of: who is due a follow-up, whose birthday is near, and when you
/// last talked.
struct PeopleView: View {
    let model: HubListModel<[HubPerson]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var search = ""

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { people in
                if people.isEmpty {
                    EmptyState(symbol: AppSection.people.symbol, title: "No people yet",
                               message: "People you add in Mastisk show here with their facts and the times you talked.")
                } else {
                    list(people)
                }
            }
        }
        .task { await model.loadIfStale() }
    }

    private func list(_ people: [HubPerson]) -> some View {
        let shown = people.filter { person in
            search.isEmpty || person.name.localizedCaseInsensitiveContains(search)
                || person.facts.contains { $0.key.localizedCaseInsensitiveContains(search) || $0.value.localizedCaseInsensitiveContains(search) }
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let due = people.filter { $0.isFollowUpDue() }.count
        return List {
            if search.isEmpty {
                Section {
                    StatTiles([("\(people.count)", "People"), ("\(due)", "Follow-ups due"), ("\(people.filter(\.birthdaySoon).count)", "Birthdays soon")])
                }
            }
            Section {
                if shown.isEmpty { Text("No one matches.").foregroundStyle(palette.secondary) }
                ForEach(shown) { person in
                    NavigationLink(value: AppRoute.person(person.slug)) { row(person) }
                        .accessibilityIdentifier("person-row")
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("people-list")
        .pageBackground(palette)
        .searchable(text: $search, prompt: "Search people and facts")
        .refreshable { await model.reload() }
    }

    private func row(_ person: HubPerson) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name).font(Typo.ui(16, weight: .medium)).foregroundStyle(palette.ink).lines(2)
                Text(PeopleText.subtitle(person)).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
            }
            Spacer(minLength: 8)
            if person.isFollowUpDue() { Chip("Follow up", symbol: "bell.fill") }
            else if person.birthdaySoon { Chip("Birthday", symbol: "gift") }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

enum PeopleText {
    static func subtitle(_ person: HubPerson) -> String {
        if let last = PersonalFormat.day(person.lastInteractionAt) { return "Last talked \(last)" }
        return "No interactions yet"
    }
}

/// One person: dates, facts, notes and every interaction, newest first, with a field to log
/// a new one.
struct PersonDetailView: View {
    let slug: String
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var text = ""
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        HubRecordPage(make: { hub in
            HubListModel(cached: { await hub.cachedPerson(slug) }, refresh: { try await hub.refreshPerson(slug) })
        }) { detail, model in
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                    Text(detail.person.name).font(Typo.display(22)).foregroundStyle(palette.ink)
                    if let birthday = PersonalFormat.day(detail.person.birthday) {
                        Label("Birthday \(birthday)", systemImage: "gift").font(Typo.ui(14)).foregroundStyle(palette.secondary)
                    }
                    if let anniversary = PersonalFormat.day(detail.person.anniversary) {
                        Label("Anniversary \(anniversary)", systemImage: "heart").font(Typo.ui(14)).foregroundStyle(palette.secondary)
                    }
                    if let follow = PersonalFormat.day(detail.person.followUpAt) {
                        Label("Follow up \(follow)", systemImage: "bell").font(Typo.ui(14))
                            .foregroundStyle(detail.person.isFollowUpDue() ? palette.danger : palette.secondary)
                    }
                    }
                }
                if !detail.person.facts.isEmpty {
                    Section("Facts") {
                        ForEach(detail.person.facts, id: \.key) { fact in
                            LabeledContent(fact.key.capitalized) { Text(fact.value).foregroundStyle(palette.ink) }.font(Typo.ui(15))
                        }
                    }
                }
                if !detail.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section("Notes") { MarkdownView(markdown: detail.body) }
                }
                Section("Interactions") {
                    HStack {
                        TextField("Log an interaction", text: $text, axis: .vertical)
                            .submitLabel(.done)
                            .onSubmit { Task { await add(model) } }
                            .accessibilityIdentifier("interaction-field")
                        Button { Task { await add(model) } } label: { Image(systemName: "plus.circle.fill").font(.title3).tapTarget() }
                            .buttonStyle(.borderless)
                            .disabled(CaptureText.cleaned(text) == nil || busy)
                            .accessibilityLabel("Add interaction")
                            .accessibilityIdentifier("interaction-add")
                    }
                    if let problem { Text(problem).font(Typo.ui(12)).foregroundStyle(palette.danger) }
                    if detail.interactions.isEmpty { Text("Nothing logged yet.").foregroundStyle(palette.secondary) }
                    ForEach(detail.interactions.reversed()) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.text).font(Typo.ui(15)).foregroundStyle(palette.ink)
                            Text(PersonalFormat.day(item.ts) ?? item.ts).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("person-detail")
            .pageBackground(palette)
            .refreshable { await model.reload() }
        }
        .background(palette.page)
        .navigationTitle("Person")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func add(_ model: HubListModel<HubPersonDetail>) async {
        guard let line = CaptureText.cleaned(text), let hub = app.hub, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await hub.api.addInteraction(person: slug, text: line)
            text = ""
            problem = nil
            await model.reload()
            await app.screens?.people.reload()
        } catch {
            problem = HubErrorText.message(for: error)
        }
    }
}
