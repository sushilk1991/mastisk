import CoreaderKit
import CoreaderUI
import SwiftUI

/// To-dos by date, the way Things lays them out: the Inbox of what Mastisk was unsure about,
/// Today (overdue first), Upcoming by day, Anytime, Someday and the Logbook.
struct TasksView: View {
    let model: HubListModel<[HubTaskRow]>
    let inbox: HubListModel<[HubInboxRow]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var newTask = ""
    @State private var newDue: String?
    @State private var problem: String?
    @State private var editing: HubTaskRow?
    @State private var showsLogbook = false
    @State private var showsAllInbox = false
    @FocusState private var typing: Bool

    private var today: String { TodoDay.string(Date()) }
    private var writer: TodoWriter { TodoWriter(app: app) }

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus, showsPending: false), openSync: openSync)
            quickAdd
            HubListState(model: model) { rows in
                let agenda = TodoAgenda(rows, today: today)
                let inboxRows = inbox.state.value ?? []
                List {
                    if !inboxRows.isEmpty { inboxSection(inboxRows) }
                    if !agenda.queued.isEmpty {
                        Section {
                            ForEach(agenda.queued) { row in TodoRowView(row: row, today: today, showsDay: true, onEdit: nil, onToggle: {}) }
                        } header: {
                            Text("Waiting to send (saved on this phone)").accessibilityIdentifier("tasks-queued-header")
                        }
                    }
                    if !agenda.today.isEmpty { section("Today", agenda.today, showsDay: true, id: "today") }
                    ForEach(agenda.upcoming) { group in section(group.title, group.rows, showsDay: false, id: "day-\(group.day)") }
                    if !agenda.anytime.isEmpty { section("Anytime", agenda.anytime, showsDay: false, id: "anytime") }
                    if !agenda.someday.isEmpty { section("Someday", agenda.someday, showsDay: false, id: "someday") }
                    if let empty = emptyText(agenda, inbox: inboxRows) {
                        Section { Text(empty).foregroundStyle(palette.secondary).accessibilityIdentifier("tasks-empty") }
                    }
                    if !agenda.done.isEmpty { logbook(agenda.done) }
                }
                .listStyle(.insetGrouped)
                .accessibilityIdentifier("tasks-list")
                .pageBackground(palette)
                .refreshable { await reload() }
            }
            if let problem { Text(problem).font(Typo.ui(13)).foregroundStyle(palette.danger).padding() }
        }
        .task {
            await model.loadIfStale()
            await inbox.loadIfStale()
        }
        .sheet(item: $editing) { row in TaskEditSheet(row: row).environment(\.palette, palette) }
    }

    // MARK: Quick add

    private var quickAdd: some View {
        let parsed = QuickDate.parse(newTask, today: today)
        let day = newDue ?? parsed?.day
        return Card(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField("New to-do", text: $newTask, prompt: Text("New to-do, try “call Sam tomorrow”").foregroundStyle(palette.secondary))
                        .focused($typing)
                        .submitLabel(.done)
                        .onSubmit { Task { await add(parsed) } }
                        .accessibilityIdentifier("new-task-field")
                    DueDateButton(due: $newDue, placeholder: "Date")
                    Button { Task { await add(parsed) } } label: { Image(systemName: "plus.circle.fill").font(.title3).tapTarget() }
                        .disabled(CaptureText.cleaned(newTask) == nil)
                        .accessibilityLabel("Add to-do")
                        .accessibilityIdentifier("add-task-button")
                }
                if let day, CaptureText.cleaned(newTask) != nil {
                    Text(newDue == nil ? "Reads “\(parsed?.phrase ?? "")” as \(TodoDay.title(day, today: today))" : "Due \(TodoDay.title(day, today: today))")
                        .font(Typo.ui(12)).foregroundStyle(palette.secondary).accessibilityIdentifier("new-task-date")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func add(_ parsed: QuickDate?) async {
        guard let text = CaptureText.cleaned(newTask) else { return }
        let draft = HubTaskDraft(text: parsed?.title ?? text, due: newDue ?? parsed?.day)
        newTask = ""
        newDue = nil
        problem = await writer.run { try await $0.addTask(draft) }
    }

    // MARK: Sections

    private func section(_ title: String, _ rows: [HubTaskRow], showsDay: Bool, id: String) -> some View {
        Section {
            ForEach(rows) { row in
                TodoRowView(row: row, today: today, showsDay: showsDay, onEdit: { editing = row }, onToggle: { Task { problem = await writer.toggle(row) } })
                    .modifier(TodoSwipes(row: row, writer: writer, problem: $problem, edit: { editing = row }))
            }
        } header: {
            Text(title).accessibilityIdentifier("tasks-header-\(id)")
        }
    }

    private func logbook(_ rows: [HubTaskRow]) -> some View {
        Section {
            if showsLogbook {
                ForEach(rows.prefix(50)) { row in
                    TodoRowView(row: row, today: today, showsDay: true, onEdit: { editing = row }, onToggle: { Task { problem = await writer.toggle(row) } })
                }
            }
        } header: {
            Button { withAnimation { showsLogbook.toggle() } } label: {
                HStack {
                    Text("Logbook · \(rows.count) done")
                    Image(systemName: showsLogbook ? "chevron.down" : "chevron.right").accessibilityHidden(true)
                }
                .frame(minHeight: 44)
            }
            .accessibilityValue(showsLogbook ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("tasks-logbook")
        }
    }

    /// The Inbox shows its first few lines, so the days are never pushed off the screen by it.
    private static let inboxShown = 2

    private func inboxSection(_ all: [HubInboxRow]) -> some View {
        let rows = showsAllInbox ? all : Array(all.prefix(Self.inboxShown))
        return Section {
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 8) {
                    Text(row.text).font(Typo.ui(16)).foregroundStyle(palette.ink).lines(3)
                    if row.isPending {
                        Label("Waiting to send. Mastisk decides what it is once it arrives.", systemImage: "clock")
                            .font(Typo.ui(12)).foregroundStyle(palette.secondary)
                    } else if let item = row.item {
                        Text(Self.guess(item)).font(Typo.ui(12)).foregroundStyle(palette.secondary)
                        HStack(spacing: 8) {
                            ForEach(HubCaptureKind.allCases) { kind in
                                Button(kind.title) { Task { problem = await file(item, as: kind) } }
                                    .buttonStyle(.bordered).controlSize(.small).frame(minHeight: 44)
                                    .accessibilityLabel("File as \(kind.title)")
                                    .accessibilityIdentifier("inbox-\(kind.rawValue)")
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("inbox-row")
            }
            if all.count > Self.inboxShown {
                Button(showsAllInbox ? "Show fewer" : "Show \(all.count - Self.inboxShown) more") { withAnimation { showsAllInbox.toggle() } }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("inbox-more")
            }
        } header: {
            Text("Inbox · Mastisk was not sure, one tap files each").accessibilityIdentifier("tasks-header-inbox")
        }
    }

    static func guess(_ item: HubTriageItem) -> String {
        switch item.kind {
        case "task": "Filed as a to-do, not sure."
        case "journal": "Added to the journal, not sure."
        case "project_update": "Logged on a project, not sure."
        case "content": "Saved as a content idea, not sure."
        default: ["note", "inbox"].contains(item.detectedType) ? "Kept as a note. What is it?"
                                                              : "Kept as a note. Looked like \(item.detectedType.replacingOccurrences(of: "_", with: " "))."
        }
    }

    private func file(_ item: HubTriageItem, as kind: HubCaptureKind) async -> String? {
        let message = await writer.run { try await $0.reclassify(itemID: item.id, to: HubTriageTarget(rawValue: kind.rawValue) ?? .dismiss) }
        await inbox.showCurrent()
        return message
    }

    private func emptyText(_ agenda: TodoAgenda, inbox: [HubInboxRow]) -> String? {
        let downloaded = agenda.today.count + agenda.upcoming.reduce(0) { $0 + $1.rows.count } + agenda.anytime.count + agenda.someday.count + agenda.done.count
        if let text = HubRows.emptyListText(noun: "to-dos", downloaded: downloaded, hasFetched: model.state.fetchedAt != nil,
                                            hint: "Add one above.") { return text }
        return agenda.isEmptyOfOpen && inbox.isEmpty ? "Nothing open. Enjoy it." : nil
    }

    private func reload() async {
        await model.reload()
        await inbox.reload()
        await app.refreshStatus()
    }
}

// MARK: Row, swipes, writes

/// One to-do: check, words, and the small print (day, time, priority, tags, reminder).
struct TodoRowView: View {
    let row: HubTaskRow
    let today: String
    let showsDay: Bool
    /// nil: it cannot be changed yet (not in Mastisk).
    let onEdit: (() -> Void)?
    let onToggle: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onToggle) {
                Image(systemName: row.task.checked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(row.task.checked ? palette.accent : palette.secondary)
                    .tapTarget()
            }
            .buttonStyle(.plain)
            .disabled(!TodoAgenda.canChange(row))
            .accessibilityLabel(row.task.text)
            .accessibilityValue(row.task.checked ? "Done" : "Not done")
            .accessibilityHint(TodoAgenda.canChange(row) ? "Double tap to \(row.task.checked ? "reopen" : "mark done")" : "Waiting to send; it can be changed once it is in Mastisk")
            .accessibilityAddTraits(.isToggle)
            .accessibilityIdentifier("task-check")
            VStack(alignment: .leading, spacing: 2) {
                Text(row.task.text)
                    .font(Typo.ui(16))
                    .strikethrough(row.task.checked)
                    .foregroundStyle(row.task.checked ? palette.secondary : palette.ink)
                    .accessibilityHidden(true)
                let detail = TodoAgenda.detail(of: row, today: today, showsDay: showsDay)
                if !detail.isEmpty {
                    Text(detail).font(Typo.ui(12))
                        .foregroundStyle(TodoAgenda.isOverdue(row.task, today: today) ? palette.danger : palette.tertiary)
                        .accessibilityIdentifier("task-detail")
                }
            }
            Spacer(minLength: 0)
            if row.reminder != nil { Image(systemName: "bell.fill").font(.caption).foregroundStyle(palette.tertiary).accessibilityHidden(true) }
            if row.isPending && TodoAgenda.canChange(row) {
                Image(systemName: "clock").font(.caption).foregroundStyle(palette.tertiary).accessibilityLabel("Waiting to send")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onEdit?() }
        .accessibilityAction(named: "Edit") { onEdit?() }
    }
}

/// Swipe right to finish, left to move it to tomorrow, park it, or pick another day.
private struct TodoSwipes: ViewModifier {
    let row: HubTaskRow
    let writer: TodoWriter
    @Binding var problem: String?
    let edit: () -> Void

    func body(content: Content) -> some View {
        let today = TodoDay.string(Date())
        let someday = TodoAgenda.isSomeday(row)
        content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if TodoAgenda.canChange(row) {
                    Button { Task { problem = await writer.toggle(row) } } label: {
                        Label(row.task.checked ? "Reopen" : "Done", systemImage: row.task.checked ? "arrow.uturn.backward" : "checkmark")
                    }
                    .tint(.green)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if TodoAgenda.canChange(row) {
                    Button { Task { problem = await writer.setDay(row, TodoDay.adding(1, to: today)) } } label: { Label("Tomorrow", systemImage: "sunrise") }
                        .tint(.orange)
                    Button { Task { problem = await writer.setSomeday(row, !someday) } } label: {
                        Label(someday ? "Anytime" : "Someday", systemImage: someday ? "tray" : "moon.zzz")
                    }
                    .tint(.gray)
                    Button(action: edit) { Label("Date…", systemImage: "calendar") }.tint(.blue)
                }
            }
            .contextMenu {
                if TodoAgenda.canChange(row) {
                    Button { Task { problem = await writer.setDay(row, today) } } label: { Label("Today", systemImage: "sun.max") }
                    Button { Task { problem = await writer.setDay(row, TodoDay.adding(1, to: today)) } } label: { Label("Tomorrow", systemImage: "sunrise") }
                    Button { Task { problem = await writer.setDay(row, nil) } } label: { Label("No date", systemImage: "xmark.circle") }
                    Button { Task { problem = await writer.setSomeday(row, !someday) } } label: { Label(someday ? "Anytime" : "Someday", systemImage: "moon.zzz") }
                    Button(action: edit) { Label("Edit", systemImage: "pencil") }
                }
            }
    }
}

/// Writes to Mastisk (or the queue) and redraws; returns what to tell the person on a refusal.
@MainActor
struct TodoWriter {
    let app: AppModel

    func run(_ write: (HubStore) async throws -> HubWriteOutcome) async -> String? {
        guard let hub = app.hub else { return nil }
        var message: String?
        do {
            let outcome = try await write(hub)
            if case .rejected = outcome { message = CaptureText.message(for: outcome).text }
        } catch {
            message = error.localizedDescription
        }
        await app.screens?.showCurrent()
        await app.refreshStatus()
        return message
    }

    func toggle(_ row: HubTaskRow) async -> String? {
        await run { try await $0.setTaskChecked(uid: row.task.uid, !row.task.checked) }
    }

    /// Moves it to `day`, keeping a time of day it had; nil removes the date.
    func setDay(_ row: HubTaskRow, _ day: String?) async -> String? {
        let patch = HubTaskPatch(due: day.map { .set(Self.due(day: $0, keepingTimeOf: row.task.due)) } ?? .clear)
        return await run { try await $0.patchTask(uid: row.task.uid, patch) }
    }

    func setSomeday(_ row: HubTaskRow, _ parked: Bool) async -> String? {
        var tags = row.task.tags.filter { $0.lowercased() != TodoAgenda.somedayTag }
        if parked { tags.append(TodoAgenda.somedayTag) }
        let patch = HubTaskPatch(tags: tags, due: parked ? .clear : nil)
        return await run { try await $0.patchTask(uid: row.task.uid, patch) }
    }

    static func due(day: String, keepingTimeOf old: String?) -> String {
        guard let old, let time = TodoDay.time(of: old) else { return day }
        return "\(day)T\(time):00"
    }
}
