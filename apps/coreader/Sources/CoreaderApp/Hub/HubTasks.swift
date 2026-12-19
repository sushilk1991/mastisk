import CoreaderKit
import CoreaderUI
import SwiftUI

/// Open tasks with check and uncheck, and a row to add one with an optional due date and
/// project. A change made offline shows as waiting until Mastisk has it.
struct HubTasks: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var text = ""
    @State private var project = ""
    @State private var due = Date()
    @State private var hasDue = false
    @State private var showsDone = false
    @FocusState private var focused: Bool

    var body: some View {
        let hub = app.hub
        let rows = hub.tasks?.value ?? []
        let open = rows.filter { !$0.task.checked }
        let done = rows.filter { $0.task.checked }
        HubPage {
            VStack(alignment: .leading, spacing: 0) {
                Text("Add a task").sectionLabel(palette).padding(.bottom, 10)
                adder.padding(.bottom, 36)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Open").sectionLabel(palette)
                    Text("\(open.count)").font(Typo.ui(11).monospacedDigit()).foregroundStyle(palette.tertiary)
                    Spacer()
                    HubStamp(fetchedAt: hub.tasks?.fetchedAt, isOffline: hub.tasks?.isOffline ?? false)
                }
                .padding(.bottom, 4)
                Rectangle().fill(palette.rule).frame(height: 0.5)
                if open.isEmpty {
                    Text(hub.tasks == nil && (hub.isSyncing || !hub.hasLooked) ? "Loading…" : "Nothing open. Add one above, or capture a thought and let Mastisk file it.")
                        .font(Typo.ui(13)).foregroundStyle(palette.secondary).padding(.vertical, 18)
                }
                ForEach(open) { TaskRow(row: $0) }
                if !done.isEmpty {
                    Button { withAnimation(.easeOut(duration: 0.15)) { showsDone.toggle() } } label: {
                        HStack(spacing: 6) {
                            Image(systemName: showsDone ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold))
                            Text("Done").sectionLabel(palette)
                            Text("\(done.count)").font(Typo.ui(11).monospacedDigit()).foregroundStyle(palette.tertiary)
                            if !showsDone, done.contains(where: \.isPending) {
                                Label("Waiting to send", systemImage: "clock").font(Typo.ui(11.5, weight: .medium)).foregroundStyle(palette.accent)
                            }
                        }
                        .foregroundStyle(palette.tertiary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).padding(.top, 28).padding(.bottom, 4)
                    .accessibilityLabel("Done tasks, \(done.count)")
                    .accessibilityValue(showsDone ? "Shown" : "Hidden")
                    .help(showsDone ? "Hide finished tasks" : "Show finished tasks")
                    if showsDone { ForEach(done) { TaskRow(row: $0) } }
                }
            }
        }
    }

    private var adder: some View {
        HStack(spacing: 10) {
            TextField("", text: $text, prompt: Text("What needs doing?").foregroundStyle(palette.tertiary))
                .textFieldStyle(.plain).font(Typo.ui(14)).foregroundStyle(palette.ink)
                .focused($focused).onSubmit(add).accessibilityLabel("New task")
            Rectangle().fill(palette.rule).frame(width: 0.5, height: 18)
            TextField("", text: $project, prompt: Text("Project").foregroundStyle(palette.tertiary))
                .textFieldStyle(.plain).font(Typo.ui(13)).foregroundStyle(palette.ink).frame(width: 96).onSubmit(add)
                .accessibilityLabel("Project")
                .help("An existing Mastisk project. Mastisk refuses a task for one it does not know.")
            Rectangle().fill(palette.rule).frame(width: 0.5, height: 18)
            if hasDue {
                DatePicker("Due date", selection: $due, displayedComponents: .date).labelsHidden().datePickerStyle(.compact).controlSize(.small)
                    .accessibilityLabel("Due date")
                Button { hasDue = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(palette.tertiary) }
                    .buttonStyle(.plain).help("Remove the due date").accessibilityLabel("Remove due date")
            } else {
                Button { hasDue = true } label: {
                    Label("Due", systemImage: "calendar").font(Typo.ui(12.5)).foregroundStyle(palette.secondary)
                }
                .buttonStyle(.plain)
                .help("Give this task a due date")
                .accessibilityLabel("Add due date")
            }
            Button(action: add) {
                Text("Add").font(Typo.ui(13, weight: .medium)).foregroundStyle(palette.page)
                    .padding(.horizontal, 16).frame(height: 28).background(palette.ink, in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Add this task (Return)")
            .accessibilityLabel("Add task")
            .disabled(!canAdd).opacity(canAdd ? 1 : 0.4)
        }
        .onChange(of: app.hub.inputFocusRequests) { focused = true }
        .padding(.horizontal, 14).frame(height: 46)
        .background(palette.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(focused ? palette.accent.opacity(0.5) : palette.rule, lineWidth: focused ? 1 : 0.5))
    }

    private var canAdd: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && app.hub.baseURL != nil }

    private func add() {
        guard canAdd else { return }
        let (title, place, day) = (text, project, hasDue ? due : nil)
        Task {
            if await app.hub.addTask(title, project: place, due: day) { text = ""; project = ""; hasDue = false }
        }
    }
}

private struct TaskRow: View {
    let row: HubTaskRow
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        let task = row.task
        let waitingForServer = task.uid.hasPrefix("pending-")
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Button { Task { await app.hub.setChecked(row, !task.checked) } } label: {
                Image(systemName: task.checked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17)).foregroundStyle(task.checked ? palette.accent : palette.tertiary)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(waitingForServer)
            .accessibilityLabel(task.checked ? "Mark not done: \(task.text)" : "Mark done: \(task.text)")
            .accessibilityValue(task.checked ? "Done" : "Open")
            .help(task.checked ? "Mark not done" : "Mark done")
            VStack(alignment: .leading, spacing: 4) {
                Text(task.text).font(Typo.ui(14)).foregroundStyle(task.checked ? palette.tertiary : palette.ink)
                    .strikethrough(task.checked, color: palette.tertiary).fixedSize(horizontal: false, vertical: true)
                    .opacity(row.isPending ? 0.8 : 1)
                HStack(spacing: 8) {
                    if row.isPending {
                        Label("Waiting to send", systemImage: "clock").foregroundStyle(palette.accent).font(Typo.ui(11.5, weight: .medium))
                    }
                    if let due = task.due, !due.isEmpty {
                        Label(due, systemImage: "calendar").foregroundStyle(isOverdue(due) && !task.checked ? palette.danger : palette.secondary)
                    }
                    if let project = task.project, !project.isEmpty { Text(project).foregroundStyle(palette.secondary) }
                    if let priority = task.priority, !priority.isEmpty { Text(priority).foregroundStyle(palette.tertiary) }
                    ForEach(task.tags.prefix(3), id: \.self) { Text("#\($0)").foregroundStyle(palette.tertiary) }
                }
                .font(Typo.ui(11.5))
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.rule.opacity(0.7)).frame(height: 0.5) }
    }

    private func isOverdue(_ day: String) -> Bool { day < HubModel.day(Date()) }
}
