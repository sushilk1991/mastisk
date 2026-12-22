import CoreaderKit
import CoreaderUI
import SwiftUI

/// The iPad's To-dos: a field that reads dates ("call Sam tomorrow"), then what is due by day,
/// what has no date, and the logbook. A change made offline shows a clock until Mastisk has it.
struct HubTasks: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    private var text: String {
        get { app.hub.taskDraft }
        nonmutating set { app.hub.taskDraft = newValue }
    }
    @State private var project = ""
    @State private var due = Date()
    @State private var hasDue = false
    @State private var showsDone = false
    @FocusState private var focused: Bool

    private var today: String { TodoDay.string(Date()) }
    private var parsed: QuickDate? { QuickDate.parse(text, today: today) }

    var body: some View {
        let hub = app.hub
        let agenda = TodoAgenda(hub.tasks?.value ?? [], today: today)
        Page {
            VStack(alignment: .leading, spacing: 24) {
                adder
                if !agenda.queued.isEmpty { group("Waiting to send (saved on this Mac)", agenda.queued, showsDay: true) }
                if !agenda.today.isEmpty { group("Today", agenda.today, showsDay: true) }
                ForEach(agenda.upcoming) { group($0.title, $0.rows, showsDay: false) }
                if !agenda.anytime.isEmpty { group("Anytime", agenda.anytime, showsDay: false) }
                if !agenda.someday.isEmpty { group("Someday", agenda.someday, showsDay: false) }
                if agenda.queued.isEmpty, agenda.today.isEmpty, agenda.upcoming.isEmpty, agenda.anytime.isEmpty, agenda.someday.isEmpty {
                    CardSection {
                        Text(hub.tasks == nil && (hub.isSyncing || !hub.hasLooked) ? "Loading…" : "Nothing open. Add one above, or capture a thought in Notes and let Mastisk file it.")
                            .font(Typo.ui(13.5)).foregroundStyle(palette.secondary)
                    }
                }
                if !agenda.done.isEmpty { logbook(agenda.done) }
            }
        }
    }

    private func group(_ title: String, _ rows: [HubTaskRow], showsDay: Bool) -> some View {
        CardSection(title, detail: "\(rows.count)") { ForEach(rows) { TodoRow(row: $0, today: today, showsDay: showsDay) } }
    }

    @ViewBuilder private func logbook(_ rows: [HubTaskRow]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeOut(duration: 0.15)) { showsDone.toggle() } } label: {
                HStack(spacing: 6) {
                    Text("Logbook · \(rows.count) done").font(Typo.ui(13, weight: .semibold))
                    Image(systemName: showsDone ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)).accessibilityHidden(true)
                }
                .foregroundStyle(palette.secondary).padding(.horizontal, 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsDone ? "Shown" : "Hidden")
            if showsDone { CardSection { ForEach(rows.prefix(50)) { TodoRow(row: $0, today: today, showsDay: true) } } }
        }
    }

    // MARK: Adding

    private var adder: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                TextField("", text: Bindable(app.hub).taskDraft, prompt: Text("New to-do, try “call Sam tomorrow”").foregroundStyle(palette.tertiary))
                    .textFieldStyle(.plain).font(Typo.ui(14)).foregroundStyle(palette.ink)
                    .focused($focused).onSubmit(add).accessibilityLabel("New to-do")
                TextField("", text: $project, prompt: Text("Project").foregroundStyle(palette.tertiary))
                    .textFieldStyle(.plain).font(Typo.ui(13)).foregroundStyle(palette.ink).frame(width: 90).onSubmit(add)
                    .accessibilityLabel("Project")
                    .help("An existing Mastisk project. Mastisk refuses a to-do for one it does not know.")
                if hasDue {
                    DatePicker("Due date", selection: $due, displayedComponents: .date).labelsHidden().datePickerStyle(.compact).controlSize(.small)
                        .accessibilityLabel("Due date")
                    Button { hasDue = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(palette.tertiary) }
                        .buttonStyle(.plain).help("Remove the due date").accessibilityLabel("Remove due date")
                } else {
                    Button { hasDue = true } label: { Label("Date", systemImage: "calendar").font(Typo.ui(12.5)).foregroundStyle(palette.secondary) }
                        .buttonStyle(.plain).help("Give this to-do a due date").accessibilityLabel("Add due date")
                }
                CapsuleButton(title: "Add", action: add).disabled(!canAdd).help("Add this to-do (Return)")
            }
            .frame(height: 30)
            if !hasDue, let parsed {
                Text("Reads “\(parsed.phrase)” as \(TodoDay.title(parsed.day, today: today))").font(Typo.ui(12)).foregroundStyle(palette.secondary)
            }
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 8)
        .raisedCard(palette)
        .overlay { if focused { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.accent.opacity(0.5), lineWidth: 1) } }
        .onChange(of: app.hub.inputFocusRequests) { focused = true }
    }

    private var canAdd: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && app.hub.baseURL != nil }

    private func add() {
        guard canAdd else { return }
        let read = hasDue ? nil : parsed
        let title = read?.title ?? text, place = project
        let day = hasDue ? due : read.flatMap { TodoDay.date($0.day) }
        Task {
            if await app.hub.addTask(title, project: place, due: day) { text = ""; project = ""; hasDue = false }
        }
    }
}

struct TodoRow: View {
    let row: HubTaskRow
    let today: String
    let showsDay: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        let task = row.task, canChange = TodoAgenda.canChange(row)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button { Task { await app.hub.setChecked(row, !task.checked) } } label: {
                Image(systemName: task.checked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17)).foregroundStyle(task.checked ? palette.accent : palette.secondary)
                    .frame(width: 24, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!canChange)
            .accessibilityLabel(task.checked ? "Mark not done: \(task.text)" : "Mark done: \(task.text)")
            .accessibilityValue(task.checked ? "Done" : "Open")
            .help(canChange ? (task.checked ? "Mark not done" : "Mark done") : "It can be changed once Mastisk has it")
            VStack(alignment: .leading, spacing: 2) {
                Text(task.text).font(Typo.ui(14)).foregroundStyle(task.checked ? palette.secondary : palette.ink)
                    .strikethrough(task.checked).fixedSize(horizontal: false, vertical: true)
                let detail = TodoAgenda.detail(of: row, today: today, showsDay: showsDay)
                if !detail.isEmpty {
                    Text(detail).font(Typo.ui(12)).foregroundStyle(TodoAgenda.isOverdue(task, today: today) ? palette.danger : palette.tertiary)
                }
            }
            Spacer(minLength: 0)
            if row.reminder != nil { Image(systemName: "bell.fill").font(.system(size: 11)).foregroundStyle(palette.tertiary).accessibilityLabel("Has a reminder") }
            if row.isPending { Image(systemName: "clock").font(.system(size: 11)).foregroundStyle(palette.accent).accessibilityLabel("Waiting to send").help("Waiting to send") }
        }
    }
}
