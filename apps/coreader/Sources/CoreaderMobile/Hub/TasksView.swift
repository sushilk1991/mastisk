import CoreaderKit
import CoreaderUI
import SwiftUI

struct TasksView: View {
    let model: HubListModel<[HubTaskRow]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var newTask = ""
    @State private var problem: String?
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus, showsPending: false), openSync: openSync)
            Card(padding: 12) {
                HStack {
                    TextField("Add a task", text: $newTask, prompt: Text("Add a task").foregroundStyle(palette.secondary))
                        .focused($typing)
                        .submitLabel(.done)
                        .onSubmit { Task { await add() } }
                        .accessibilityIdentifier("new-task-field")
                    Button { Task { await add() } } label: { Image(systemName: "plus.circle.fill").font(.title3).tapTarget() }
                        .disabled(CaptureText.cleaned(newTask) == nil)
                        .accessibilityLabel("Add task")
                        .accessibilityIdentifier("add-task-button")
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            HubListState(model: model) { rows in
                let sections = TaskSections(rows, today: TaskSections.day(Date()))
                let today = TaskSections.day(Date())
                List {
                    // Changes made on this phone come first and say so: they are not part of
                    // what Mastisk has sent, and are never mistaken for missing from it.
                    if !sections.queued.isEmpty {
                        Section {
                            ForEach(sections.queued) { taskRow($0, today: today) }
                        } header: {
                            Text("Waiting to send (saved on this phone)").accessibilityIdentifier("tasks-queued-header")
                        }
                    }
                    Section {
                        ForEach(sections.open) { row in taskRow(row, today: today) }
                        if let empty = emptyText(sections) {
                            Text(empty).foregroundStyle(palette.secondary).accessibilityIdentifier("tasks-empty")
                        }
                    } header: {
                        if !sections.queued.isEmpty { Text("From Mastisk") }
                    }
                    if !sections.done.isEmpty {
                        Section("Done") { ForEach(sections.done) { taskRow($0, today: today) } }
                    }
                }
                .accessibilityIdentifier("tasks-list")
                .listStyle(.plain)
                .pageBackground(palette)
                .refreshable {
                    await model.reload()
                    await app.refreshStatus()
                }
            }
            if let problem { Text(problem).font(Typo.ui(13)).foregroundStyle(palette.danger).padding() }
        }
        .task { await model.loadIfStale() }
    }

    private func emptyText(_ sections: TaskSections) -> String? {
        let downloaded = sections.open.count + sections.done.count
        if let text = HubRows.emptyListText(noun: "tasks", downloaded: downloaded, hasFetched: model.state.fetchedAt != nil,
                                            hint: "Add one above.") { return text }
        return sections.open.isEmpty ? "Nothing open." : nil
    }

    private func taskRow(_ row: HubTaskRow, today: String) -> some View {
        HStack(spacing: 4) {
            Button { Task { await toggle(row) } } label: {
                Image(systemName: row.task.checked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(row.task.checked ? palette.accent : palette.secondary)
                    .tapTarget()
            }
            .buttonStyle(.plain)
            .disabled(!TaskSections.canToggle(row))
            .accessibilityLabel(row.task.text)
            .accessibilityValue(row.task.checked ? "Done" : "Not done")
            .accessibilityHint(TaskSections.canToggle(row) ? "Double tap to \(row.task.checked ? "reopen" : "mark done")" : "Waiting to send; it can be changed once it is in Mastisk")
            .accessibilityAddTraits(.isToggle)
            .accessibilityIdentifier("task-check")
            VStack(alignment: .leading, spacing: 2) {
                Text(row.task.text)
                    .font(Typo.ui(16))
                    .strikethrough(row.task.checked)
                    .foregroundStyle(row.task.checked ? palette.secondary : palette.ink)
                    .accessibilityHidden(true)
                let detail = TaskSections.detail(of: row, today: today)
                if !detail.isEmpty {
                    Text(detail).font(Typo.ui(12))
                        .foregroundStyle(TaskSections.isOverdue(row.task, today: today) ? palette.danger : palette.tertiary)
                }
            }
        }
    }

    private func toggle(_ row: HubTaskRow) async {
        guard let hub = app.hub else { return }
        await report { try await hub.setTaskChecked(uid: row.task.uid, !row.task.checked) }
    }

    private func add() async {
        guard let hub = app.hub, let text = CaptureText.cleaned(newTask) else { return }
        newTask = ""
        await report { try await hub.addTask(HubTaskDraft(text: text)) }
    }

    /// Runs a write, shows a refusal, and redraws from the store (which already has the
    /// change, pending or done).
    private func report(_ write: () async throws -> HubWriteOutcome) async {
        do {
            let outcome = try await write()
            if case .rejected = outcome { problem = CaptureText.message(for: outcome).text } else { problem = nil }
        } catch {
            problem = error.localizedDescription
        }
        await model.showCurrent()
        await app.refreshStatus()
    }
}
