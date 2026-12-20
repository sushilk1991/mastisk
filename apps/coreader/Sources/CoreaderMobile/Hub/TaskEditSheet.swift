import CoreaderKit
import CoreaderUI
import SwiftUI

/// Edit one to-do: words, day, priority, tags, someday and a reminder.
struct TaskEditSheet: View {
    let row: HubTaskRow
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var text = ""
    @State private var due: String?
    @State private var priority = ""
    @State private var tagsText = ""
    @State private var someday = false
    @State private var remind = false
    @State private var remindAt = Date()
    @State private var problem: String?
    @State private var saving = false

    private var task: HubTask { row.task }
    private var today: String { TodoDay.string(Date()) }
    private var canEdit: Bool { TodoAgenda.canChange(row) }
    /// The reminder set by hand; the one made from a due time is Mastisk's own.
    private var customReminder: HubReminder? { row.reminder?.kind == "custom" ? row.reminder : nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("To-do", text: $text, axis: .vertical).accessibilityIdentifier("edit-text")
                }
                Section("When") {
                    HStack {
                        Text("Date")
                        Spacer()
                        DueDateButton(due: $due)
                    }
                    if due == nil {
                        Toggle("Someday", isOn: $someday)
                            .accessibilityIdentifier("edit-someday")
                    }
                    Toggle("Remind me", isOn: $remind.animation()).accessibilityIdentifier("edit-remind")
                    if remind {
                        DatePicker("At", selection: $remindAt).accessibilityIdentifier("edit-remind-at")
                    }
                    if let own = row.reminder, own.kind == "task_due", let when = TodoDay.reminderText(own.fireAt) {
                        Text("Mastisk also reminds you \(when), from the due time.").font(Typo.ui(12)).foregroundStyle(palette.secondary)
                    }
                }
                Section("Details") {
                    Picker("Priority", selection: $priority) {
                        Text("None").tag("")
                        Text("Low").tag("low")
                        Text("Medium").tag("medium")
                        Text("High").tag("high")
                    }
                    .accessibilityIdentifier("edit-priority")
                    TextField("Tags, separated by commas", text: $tagsText)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("edit-tags")
                }
                if let problem { Section { Text(problem).foregroundStyle(palette.danger) } }
            }
            .scrollContentBackground(.hidden)
            .background(palette.page)
            .navigationTitle("Edit to-do")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await save() } } label: { if saving { ProgressView() } else { Text("Save") } }
                        .disabled(CaptureText.cleaned(text) == nil || saving || !canEdit)
                        .accessibilityIdentifier("edit-save")
                }
            }
            .onAppear(perform: load)
            .onChange(of: due) { _, new in if new != nil { someday = false } }
        }
        .presentationDetents([.large])
    }

    private func load() {
        text = task.text
        due = task.due.map(TodoDay.day(of:))
        priority = task.priority ?? ""
        tagsText = TodoAgenda.visibleTags(task).joined(separator: ", ")
        someday = TodoAgenda.isSomeday(row)
        if let own = customReminder, let date = ISO8601DateFormatter().date(from: own.fireAt) {
            remind = true
            remindAt = date
        } else {
            let day = due.flatMap { TodoDay.date($0) } ?? Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
            remindAt = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        }
    }

    private var editedTags: [String] {
        var tags = tagsText.split(whereSeparator: { $0 == "," || $0 == " " }).map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "#")) }.filter { !$0.isEmpty }
        if someday && due == nil { tags.append(TodoAgenda.somedayTag) }
        return tags
    }

    private func save() async {
        guard let hub = app.hub, let cleaned = CaptureText.cleaned(text) else { return }
        saving = true
        defer { saving = false }
        var patch = HubTaskPatch()
        if cleaned != task.text { patch.text = cleaned }
        let oldDay = task.due.map(TodoDay.day(of:))
        if due != oldDay {
            patch.due = due.map { .set(TodoWriter.due(day: $0, keepingTimeOf: task.due)) } ?? .clear
        }
        if priority != (task.priority ?? "") { patch.priority = priority.isEmpty ? .clear : .set(priority) }
        let newTags = editedTags
        // The system tags that are not edited here stay as they are.
        let kept = task.tags.filter { $0.lowercased() == "needs-triage" }
        if Set(newTags.map { $0.lowercased() }) != Set(task.tags.filter { $0.lowercased() != "needs-triage" }.map { $0.lowercased() }) {
            patch.tags = newTags + kept
        }
        do {
            if !patch.isEmpty, case .rejected(_, let message) = try await hub.patchTask(uid: task.uid, patch) { problem = "Mastisk refused it: \(message)"; return }
            let wasOn = customReminder != nil
            let oldAt = customReminder.flatMap { ISO8601DateFormatter().date(from: $0.fireAt) }
            if remind, !wasOn || oldAt.map({ abs($0.timeIntervalSince(remindAt)) > 30 }) ?? true {
                if case .rejected(_, let message) = try await hub.setTaskReminder(uid: task.uid, title: cleaned, fireAt: TodoDay.iso(remindAt)) {
                    problem = "Mastisk refused the reminder: \(message)"
                    return
                }
            } else if !remind && wasOn {
                _ = try await hub.setTaskReminder(uid: task.uid, title: cleaned, fireAt: nil)
            }
            await app.screens?.showCurrent()
            await app.refreshStatus()
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}
