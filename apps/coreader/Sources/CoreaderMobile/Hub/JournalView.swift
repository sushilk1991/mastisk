import CoreaderKit
import CoreaderUI
import SwiftUI

/// The journal: one page per day, newest first, with the day's mood and how many lines it holds.
struct JournalView: View {
    let model: HubListModel<[HubJournalSummary]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    private var today: String { TodoDay.string(Date()) }

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { days in
                List {
                    // Today is always there to write in, even before Mastisk has a page for it.
                    let past = days.filter { $0.date != today }
                    Section {
                        NavigationLink(value: AppRoute.journalDay(today)) {
                            ListRow("Today", subtitle: summary(days.first { $0.date == today }), symbol: "square.and.pencil")
                        }
                        .accessibilityIdentifier("journal-today")
                    }
                    Section("Earlier") {
                        if past.isEmpty { Text("No earlier days yet.").foregroundStyle(palette.secondary) }
                        ForEach(past) { day in
                            NavigationLink(value: AppRoute.journalDay(day.date)) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(TodoDay.short(day.date, today: today)).font(Typo.ui(16, weight: .medium)).foregroundStyle(palette.ink)
                                        Text(summary(day)).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                                    }
                                    Spacer(minLength: 0)
                                    if let mood = day.mood { MoodDots(value: mood).accessibilityHidden(true) }
                                }
                                .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("journal-row")
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .accessibilityIdentifier("journal-list")
                .pageBackground(palette)
                .refreshable { await model.reload() }
            }
        }
        .task { await model.loadIfStale() }
    }

    private func summary(_ day: HubJournalSummary?) -> String {
        guard let day else { return "Nothing logged yet" }
        var parts = [day.logCount == 0 ? "Nothing logged" : day.logCount == 1 ? "1 line" : "\(day.logCount) lines"]
        if day.hasReflections { parts.append("reflection") }
        if let mood = day.mood { parts.append("mood \(mood) of 5") }
        return parts.joined(separator: " · ")
    }
}

/// Five dots, the first `value` filled.
struct MoodDots: View {
    let value: Int
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 3) {
            ForEach(1...5, id: \.self) { step in
                Circle().fill(step <= value ? palette.accent : palette.rule).frame(width: 7, height: 7)
            }
        }
    }
}

/// One day of the journal: mood and energy, the log, a field to add a line, reflections and
/// the day's to-dos.
struct JournalDayScreen: View {
    let day: String
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var entry: HubJournalDay?
    @State private var missing = false
    @State private var problem: String?

    private var today: String { TodoDay.string(Date()) }

    var body: some View {
        List {
            Section {
                ScaleRow(title: "Mood", low: "Low", high: "Great", value: entry?.mood) { set(mood: $0, energy: nil) }
                ScaleRow(title: "Energy", low: "Drained", high: "Charged", value: entry?.energy) { set(mood: nil, energy: $0) }
            }
            Section("Log") {
                let lines = logLines
                if lines.isEmpty {
                    Text(entry == nil && problem == nil && !missing ? "Loading…" : "Nothing logged yet.").foregroundStyle(palette.secondary)
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(Typo.ui(15)).foregroundStyle(palette.ink)
                }
                JournalLogField(day: day) { await load() }
            }
            if let reflections = entry?.sections["Reflections"], !reflections.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section("Reflections") {
                    ForEach(Array(MarkdownBlocks.parse(reflections).enumerated()), id: \.offset) { _, block in MarkdownBlockView(block: block) }
                }
            }
            if let tasks = entry?.tasks, !tasks.isEmpty {
                Section("To-dos") {
                    ForEach(tasks) { task in
                        Label(task.text, systemImage: task.checked ? "checkmark.circle.fill" : "circle")
                            .font(Typo.ui(15)).strikethrough(task.checked).foregroundStyle(task.checked ? palette.secondary : palette.ink)
                    }
                }
            }
            if let problem {
                Section { Text(problem).font(Typo.ui(13)).foregroundStyle(palette.danger) }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("journal-day")
        .pageBackground(palette)
        .navigationTitle(day == today ? "Today" : TodoDay.short(day, today: today))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    /// The log's lines without the list markers Mastisk writes them with.
    private var logLines: [String] {
        let text = entry?.sections["Log"] ?? ""
        return text.split(separator: "\n").map { line in
            var clean = line.trimmingCharacters(in: .whitespaces)
            if clean.hasPrefix("- ") || clean.hasPrefix("* ") { clean.removeFirst(2) }
            return clean
        }.filter { !$0.isEmpty }
    }

    private func load() async {
        guard let hub = app.hub else { return }
        if entry == nil, let cached = await hub.cachedJournalDay(day) { entry = cached.value }
        do {
            entry = try await hub.refreshJournalDay(day).value
            missing = false
            problem = nil
        } catch HubError.http(let status, _) where status == 404 {
            // Mastisk makes the page when the first line is added.
            missing = true
            problem = nil
        } catch {
            if entry == nil { problem = HubErrorText.message(for: error) }
        }
    }

    private func set(mood: Int?, energy: Int?) {
        Task {
            do {
                try await app.hub?.api.setJournalMood(day: day, mood: mood, energy: energy)
                await load()
            } catch {
                problem = HubErrorText.message(for: error)
            }
        }
    }
}

/// A 1 to 5 picker in a row, with the ends named.
private struct ScaleRow: View {
    let title: String
    let low: String
    let high: String
    let value: Int?
    let onPick: (Int) -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Typo.ui(15, weight: .medium)).foregroundStyle(palette.ink)
            HStack(spacing: 10) {
                ForEach(1...5, id: \.self) { step in
                    Button { onPick(step) } label: {
                        Text("\(step)")
                            .font(Typo.ui(16, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(value == step ? Color.white : palette.ink)
                            .background(value == step ? palette.accent : palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.rule))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title) \(step) of 5")
                    .accessibilityAddTraits(value == step ? .isSelected : [])
                }
            }
            HStack {
                Text(low); Spacer(); Text(high)
            }
            .font(Typo.ui(11)).foregroundStyle(palette.tertiary)
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("scale-\(title.lowercased())")
    }
}

/// A field that adds one line to a day's log. For today it goes through Capture, so it is
/// kept on the phone when Mastisk cannot be reached; another day needs the server.
struct JournalLogField: View {
    let day: String
    let onAdded: () async -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var text = ""
    @State private var busy = false
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField("Add a line to the log", text: $text)
                    .submitLabel(.done)
                    .onSubmit { Task { await add() } }
                    .accessibilityIdentifier("journal-log-field")
                Button { Task { await add() } } label: { Image(systemName: "plus.circle.fill").font(.title3).tapTarget() }
                    .buttonStyle(.borderless)
                    .disabled(CaptureText.cleaned(text) == nil || busy)
                    .accessibilityLabel("Add to log")
            }
            if let note { Text(note).font(Typo.ui(12)).foregroundStyle(palette.secondary) }
        }
    }

    private func add() async {
        guard let line = CaptureText.cleaned(text), let hub = app.hub, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if day == TodoDay.string(Date()) {
                switch try await hub.capture(line, as: .journal, due: nil) {
                case .filed: note = nil
                case .queued: note = "Saved on this phone. It will go to Mastisk when it can be reached."
                case .rejected(_, let message): note = "Mastisk refused it: \(message)"; return
                }
            } else {
                try await hub.api.appendJournalLog(day: day, text: line)
                note = nil
            }
            text = ""
            await onAdded()
        } catch {
            note = HubErrorText.message(for: error)
        }
    }
}
