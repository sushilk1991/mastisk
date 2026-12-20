import CoreaderKit
import CoreaderUI
import SwiftUI

/// What Mastisk's Today has besides the digest: the three tasks chosen for the day, what is
/// slipping, what wants another look and one old thought to revisit. Each list shows its
/// cache at once and is refreshed from the server; a failed refresh keeps what was shown.
@MainActor
@Observable
final class TodayExtras {
    private(set) var focus: [HubTask] = []
    private(set) var slipping: [HubSlipping] = []
    private(set) var review: [HubNeedsReview] = []
    private(set) var resurface: HubResurface?
    /// Today's calendar. Nil until Mastisk has answered; `panel` decides whether it shows.
    private(set) var calendar: HubCalendarToday?
    private(set) var problem: String?
    @ObservationIgnored private let hub: HubStore

    init(hub: HubStore) { self.hub = hub }

    var day: String { TodoDay.string(Date()) }

    func load() async {
        let day = day
        if let cached = await hub.cachedFocus(day: day) { focus = cached.value }
        if let cached = await hub.cachedSlipping() { slipping = cached.value }
        if let cached = await hub.cachedNeedsReview() { review = cached.value }
        if let cached = await hub.cachedCalendar(day: day) { calendar = cached.value }
        await reload()
    }

    func reload() async {
        let day = day
        if let fresh = try? await hub.refreshFocus(day: day) { focus = fresh.value }
        if let fresh = try? await hub.refreshSlipping() { slipping = fresh.value }
        if let fresh = try? await hub.refreshNeedsReview() { review = fresh.value }
        resurface = try? await hub.api.resurface(day: day)
        // A failed refresh keeps what was shown; an unconfigured calendar stays out of sight.
        if let fresh = try? await hub.refreshCalendar(day: day) { calendar = fresh.value }
    }

    func addFocus(_ uid: String) async {
        await write { try await self.hub.api.addFocus(day: self.day, taskUID: uid) }
        await reloadFocus()
    }

    func removeFocus(_ uid: String) async {
        await write { try await self.hub.api.removeFocus(day: self.day, taskUID: uid) }
        await reloadFocus()
    }

    /// Makes a new to-do and puts it in the day's focus.
    func addNewFocus(_ text: String) async {
        await write {
            let task = try await self.hub.api.createTask(HubTaskDraft(text: text), idempotencyKey: UUID().uuidString)
            try await self.hub.api.addFocus(day: self.day, taskUID: task.uid)
        }
        await reloadFocus()
    }

    func snooze(_ item: HubSlipping) async {
        await write { try await self.hub.api.snooze(item) }
        if let fresh = try? await hub.refreshSlipping() { slipping = fresh.value }
    }

    func setMuted(_ item: HubSlipping, _ muted: Bool) async {
        await write { try await self.hub.api.setMuted(item, muted) }
        if let fresh = try? await hub.refreshSlipping() { slipping = fresh.value }
    }

    func dismiss(_ item: HubNeedsReview) async {
        await write { try await self.hub.api.dismissNeedsReview(id: item.id) }
        review.removeAll { $0.id == item.id }
        _ = try? await hub.refreshNeedsReview()
    }

    private func reloadFocus() async {
        if let fresh = try? await hub.refreshFocus(day: day) { focus = fresh.value }
    }

    private func write(_ operation: () async throws -> some Any) async {
        do {
            _ = try await operation()
            problem = nil
        } catch {
            problem = HubErrorText.message(for: error)
        }
    }
}

/// The Today sections that come from `TodayExtras`. Each is a `List` section, so they sit
/// among the digest's own.
struct TodayExtrasSections: View {
    let extras: TodayExtras
    let todos: [HubTaskRow]
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @Binding var choosingFocus: Bool

    var body: some View {
        focusSection
        if let problem = extras.problem {
            Section { Text(problem).font(Typo.ui(13)).foregroundStyle(palette.danger) }
        }
    }

    /// Between the digest header and the to-dos.
    @ViewBuilder var focusSection: some View {
        Section {
            ForEach(Array(extras.focus.prefix(3).enumerated()), id: \.element.uid) { slot, task in
                focusRow(task, slot: slot + 1)
            }
            // One way to fill the free slots, not a row per empty slot.
            if extras.focus.count < 3 {
                Button { choosingFocus = true } label: {
                    Label(extras.focus.isEmpty ? "Choose up to three to-dos" : "Choose another to-do", systemImage: "plus.circle")
                        .foregroundStyle(palette.accent).frame(minHeight: 44, alignment: .leading)
                }
                .accessibilityIdentifier("focus-add")
            }
        } header: {
            HStack {
                Text("Top 3 focus")
                Spacer()
                Text("\(min(extras.focus.count, 3))/3").foregroundStyle(palette.tertiary)
            }
            .accessibilityIdentifier("focus-header")
        } footer: {
            if extras.focus.isEmpty { Text("The three things that deserve your attention today.") }
        }
    }

    /// Today's events. Not there at all until the calendar is connected: connecting is done in
    /// Mastisk on the Mac, and a box asking for it would give the phone nothing to do.
    @ViewBuilder var calendarSection: some View {
        switch extras.calendar?.panel ?? .hidden {
        case .hidden: EmptyView()
        case .disconnected(let message):
            Section("Calendar") {
                Label(message, systemImage: "calendar.badge.exclamationmark").font(Typo.ui(14)).foregroundStyle(palette.danger)
                    .accessibilityIdentifier("calendar-disconnected")
            }
        case .events(let events):
            Section("Calendar") {
                if events.isEmpty { Text("No events today.").foregroundStyle(palette.secondary).accessibilityIdentifier("calendar-empty") }
                ForEach(events) { event in calendarRow(event) }
            }
            .accessibilityIdentifier("calendar-section")
        }
    }

    private func calendarRow(_ event: HubCalendarEvent) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(event.startDate.map { $0.formatted(date: .omitted, time: .shortened) } ?? "All day")
                .font(Typo.ui(13, weight: .medium).monospacedDigit()).foregroundStyle(palette.accent)
                .frame(width: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.summary).font(Typo.ui(16)).foregroundStyle(palette.ink).lines(2)
                if let location = event.location, !location.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "mappin").accessibilityHidden(true)
                        Text(location).lines(1)
                    }
                    .font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                }
                if let prep = event.prep, !prep.isEmpty {
                    Text(prep).font(Typo.ui(13)).foregroundStyle(palette.secondary).lines(3)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("calendar-row")
    }

    @ViewBuilder var attentionSections: some View {
        if !extras.slipping.isEmpty {
            Section {
                ForEach(extras.slipping.prefix(5)) { item in slippingRow(item) }
            } header: {
                HStack { Text("Slipping"); Spacer(); Text("\(extras.slipping.count)").foregroundStyle(palette.tertiary) }
            } footer: {
                Text("Open things that have gone quiet.")
            }
            .accessibilityIdentifier("slipping-section")
        }
        if !extras.review.isEmpty {
            Section("Needs another look") {
                ForEach(extras.review) { item in reviewRow(item) }
            }
        }
        if let item = extras.resurface {
            Section("A thought to revisit") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(Typo.display(16, weight: .semibold)).foregroundStyle(palette.ink)
                    if let excerpt = item.excerpt, !excerpt.isEmpty {
                        Text(excerpt).font(Typo.ui(14)).foregroundStyle(palette.secondary).lines(4)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("resurface-card")
            }
        }
    }

    private func focusRow(_ task: HubTask, slot: Int) -> some View {
        HStack(spacing: 4) {
            Button {
                Task {
                    _ = await TodoWriter(app: app).run { try await $0.setTaskChecked(uid: task.uid, !task.checked) }
                    await extras.reload()
                }
            } label: {
                Image(systemName: task.checked ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(task.checked ? palette.accent : palette.secondary).tapTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.text)
            .accessibilityValue(task.checked ? "Done" : "Not done")
            .accessibilityHint("Focus \(slot). Double tap to change")
            VStack(alignment: .leading, spacing: 2) {
                Text(task.text).font(Typo.ui(16)).strikethrough(task.checked)
                    .foregroundStyle(task.checked ? palette.secondary : palette.ink).accessibilityHidden(true)
                if let due = task.due {
                    Text(TodoDay.title(TodoDay.day(of: due), today: extras.day)).font(Typo.ui(12))
                        .foregroundStyle(TodoDay.day(of: due) < extras.day && !task.checked ? palette.danger : palette.tertiary)
                }
            }
            Spacer(minLength: 0)
            Button { Task { await extras.removeFocus(task.uid) } } label: {
                Image(systemName: "star.fill").foregroundStyle(palette.accent).tapTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove from focus")
        }
        .accessibilityIdentifier("focus-row")
    }

    private func slippingRow(_ item: HubSlipping) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(Typo.ui(15)).foregroundStyle(palette.ink).lines(2)
                Text(slippingDetail(item)).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
            }
            Spacer(minLength: 0)
            Menu {
                Button { Task { await extras.snooze(item) } } label: { Label("Snooze for a week", systemImage: "moon.zzz") }
                Button { Task { await extras.setMuted(item, !item.isMuted) } } label: {
                    Label(item.isMuted ? "Unmute" : "Mute", systemImage: item.isMuted ? "bell" : "bell.slash")
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(palette.secondary).tapTarget()
            }
            .accessibilityLabel("Actions for \(item.title)")
        }
        .accessibilityIdentifier("slipping-row")
    }

    private func slippingDetail(_ item: HubSlipping) -> String {
        var parts: [String] = []
        if let since = item.staleSince { parts.append("Quiet since \(TodoDay.title(TodoDay.day(of: since), today: extras.day))") }
        if let domain = item.domain { parts.append(domain) }
        if item.isMuted { parts.append("muted") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func reviewRow(_ item: HubNeedsReview) -> some View {
        let content = VStack(alignment: .leading, spacing: 3) {
            Text(item.title).font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink).lines(2)
            if let excerpt = item.excerpt, !excerpt.isEmpty { Text(excerpt).font(Typo.ui(13)).foregroundStyle(palette.secondary).lines(2) }
            if let reason = item.reason { Text(reason).font(Typo.ui(12)).foregroundStyle(palette.tertiary) }
        }
        HStack {
            if let id = Self.articleID(item.link) {
                NavigationLink(value: AppRoute.article(ArticleRoute(id: id, title: item.title))) { content }
            } else {
                content
            }
            Button { Task { await extras.dismiss(item) } } label: { Image(systemName: "checkmark").tapTarget() }
                .buttonStyle(.borderless)
                .accessibilityLabel("Mark reviewed")
        }
    }

    /// `/a/<id>` is how Mastisk links a wiki page.
    private static func articleID(_ link: String?) -> String? {
        guard let link, link.hasPrefix("/a/") else { return nil }
        return String(link.dropFirst(3)).removingPercentEncoding
    }
}

/// Picks the day's focus: an open to-do, or a new one typed here.
struct FocusPicker: View {
    let extras: TodayExtras
    let todos: [HubTaskRow]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var text = ""
    @State private var busy = false

    private var candidates: [HubTaskRow] {
        let chosen = Set(extras.focus.map(\.uid))
        return todos.filter { !$0.task.checked && !chosen.contains($0.task.uid) && !$0.isPending }.prefix(40).map { $0 }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("A new to-do") {
                    HStack {
                        TextField("What matters today?", text: $text)
                            .submitLabel(.done)
                            .onSubmit(addNew)
                            .accessibilityIdentifier("focus-new-field")
                        Button("Add", action: addNew).disabled(CaptureText.cleaned(text) == nil || busy)
                    }
                }
                if !candidates.isEmpty {
                    Section("Open to-dos") {
                        ForEach(candidates) { row in
                            Button {
                                busy = true
                                Task { await extras.addFocus(row.task.uid); dismiss() }
                            } label: {
                                Text(row.task.text).foregroundStyle(palette.ink).frame(minHeight: 44, alignment: .leading)
                            }
                            .disabled(busy)
                        }
                    }
                }
            }
            .navigationTitle("Today's focus")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func addNew() {
        guard let cleaned = CaptureText.cleaned(text), !busy else { return }
        busy = true
        Task { await extras.addNewFocus(cleaned); dismiss() }
    }
}
