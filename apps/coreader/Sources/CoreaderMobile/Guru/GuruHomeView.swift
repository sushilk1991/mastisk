import CoreaderKit
import CoreaderUI
import SwiftUI

/// Guru: today's lesson up top (start it, or have Guru write it), then each goal with where
/// it stands. Pull to refresh; a goal Guru is still planning refreshes itself.
struct GuruHomeView: View {
    let model: HubListModel<HubLearning>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var today: GuruToday?
    @State private var writer = LessonWriter()
    @State private var creating = false
    @State private var retrying: Set<Int> = []

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { learning in
                List {
                    Section {
                        TodayLessonCard(today: today, learning: learning, writer: writer, onNewGoal: { creating = true }, onWrite: write)
                            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    }
                    if learning.dueReviews > 0 || learning.streak > 0 {
                        Section {
                            StatTiles([("\(learning.streak)", "Day streak"), ("\(learning.dueReviews)", "Concepts due"),
                                       ("\(learning.goals.filter { $0.status == "active" }.count)", "Active goals")])
                            if learning.dueReviews > 0 {
                                Text("Concepts that are due come back as warm-up questions in your next lesson.")
                                    .font(Typo.ui(13)).foregroundStyle(palette.secondary)
                            }
                        }
                    }
                    Section {
                        NavigationLink(value: AppRoute.section(.review)) {
                            ListRow("Review highlights", subtitle: "Recall what you marked while reading", symbol: AppSection.review.symbol)
                        }
                        .accessibilityIdentifier("guru-review")
                    }
                    Section {
                        ForEach(learning.goals) { goal in
                            NavigationLink(value: AppRoute.learningGoal(goal.id)) { goalRow(goal) }
                                .accessibilityIdentifier("learning-goal")
                        }
                        if learning.goals.isEmpty {
                            Text("No goals yet.").foregroundStyle(palette.secondary)
                        }
                    } header: {
                        SectionHeader("Goals", actionTitle: "New") { creating = true }
                    }
                }
                .listStyle(.insetGrouped)
                .accessibilityIdentifier("learning-list")
                .pageBackground(palette)
                .refreshable { await reload() }
            }
        }
        .task { await model.loadIfStale(); await loadToday() }
        .task(id: model.state.value?.goals.contains { $0.isPlanning }) {
            // Guru plans a syllabus in the background; look again until it has.
            while model.state.value?.goals.contains(where: { $0.isPlanning }) == true {
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled { return }
                await model.reload()
            }
        }
        .onDisappear { writer.stop() }
        .sheet(isPresented: $creating) {
            NewGoalSheet { await reload() }.environment(\.palette, palette)
        }
    }

    private func goalRow(_ goal: HubLearningGoal) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(goal.topic).font(Typo.ui(16, weight: .semibold)).foregroundStyle(palette.ink).lines(2)
            if goal.isPlanning {
                Label("Guru is planning the syllabus…", systemImage: "hourglass").font(Typo.ui(13)).foregroundStyle(palette.secondary)
            } else if let error = goal.syllabusError {
                Text("Syllabus failed: \(error)").font(Typo.ui(13)).foregroundStyle(palette.danger).lines(2)
                Button(retrying.contains(goal.id) ? "Retrying…" : "Try again") { retry(goal) }
                    .font(Typo.ui(14, weight: .semibold)).buttonStyle(.borderless).disabled(retrying.contains(goal.id))
            } else {
                if goal.totalConcepts > 0 {
                    ProgressView(value: Double(goal.taughtConcepts), total: Double(goal.totalConcepts)).tint(palette.accent)
                        .accessibilityLabel("\(goal.taughtConcepts) of \(goal.totalConcepts) concepts taught")
                }
                Text(GuruText.goalDetail(goal)).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
            }
        }
        .padding(.vertical, 2)
    }

    private func write() {
        guard let api = app.hub?.api else { return }
        writer.start(api: api) { fresh in today = fresh; await model.reload() }
    }

    private func retry(_ goal: HubLearningGoal) {
        guard let api = app.hub?.api else { return }
        retrying.insert(goal.id)
        Task {
            try? await api.regenerateSyllabus(goalID: goal.id)
            retrying.remove(goal.id)
            await model.reload()
        }
    }

    private func loadToday() async { today = try? await app.hub?.api.guruToday() }

    private func reload() async {
        await model.reload()
        await loadToday()
    }
}

enum GuruText {
    static func goalDetail(_ goal: HubLearningGoal) -> String {
        var parts = [goal.status.capitalized]
        if goal.totalConcepts > 0 { parts.append("\(goal.taughtConcepts)/\(goal.totalConcepts) taught") }
        if goal.masteredConcepts > 0 { parts.append("\(goal.masteredConcepts) mastered") }
        if goal.dueReviews > 0 { parts.append("\(goal.dueReviews) due") }
        return parts.joined(separator: " · ")
    }

    /// "Topic · " unless the lesson is titled the same.
    static func topicPrefix(_ lesson: GuruLesson) -> String {
        guard let topic = lesson.goalTopic, topic.caseInsensitiveCompare(lesson.title) != .orderedSame else { return "" }
        return topic + " · "
    }

    /// Reading time at about 200 words a minute, at least a minute.
    static func minutes(_ lesson: GuruLesson) -> Int {
        let words = lesson.sections.reduce(0) { $0 + $1.body.split(whereSeparator: \.isWhitespace).count }
        return max(1, Int((Double(words) / 200).rounded()))
    }
}

/// Asks Guru for today's lesson and waits for it. Lessons are written by a model in a queue
/// that can take minutes, so this polls `today` and the job and gives up with a reason.
@MainActor
@Observable
final class LessonWriter {
    enum State: Equatable { case idle, writing, failed(String) }
    private(set) var state = State.idle
    private var task: Task<Void, Never>?

    func start(api: MastiskAPI, finished: @escaping @MainActor (GuruToday) async -> Void) {
        guard state != .writing else { return }
        state = .writing
        task = Task {
            var jobID: Int?
            do { jobID = try await api.generateLesson() } catch HubError.http(let status, _) where status == 409 {
                // Already written: just show it.
            } catch {
                state = .failed(HubErrorText.message(for: error))
                return
            }
            var jobEnded = 0
            for _ in 0..<225 {
                if let today = try? await api.guruToday(), today.lesson != nil {
                    state = .idle
                    Haptics.success()
                    await finished(today)
                    return
                }
                if let jobID, let job = try? await api.guruJob(id: jobID), job.isFinished {
                    if job.status == "failed" { state = .failed(job.error ?? "Guru could not write it."); return }
                    // The lesson commits just before the job is marked done; allow a couple of looks.
                    jobEnded += 1
                    if jobEnded > 2 { state = .failed("Guru has nothing new to teach right now. Start a goal for more lessons."); return }
                }
                try? await Task.sleep(for: .seconds(4))
                if Task.isCancelled { return }
            }
            state = .failed("Still writing. Pull to refresh in a few minutes.")
        }
    }

    func stop() {
        task?.cancel()
        if state == .writing { state = .idle }
    }
}

/// "Today's lesson": open it, or have Guru write it, or say what Guru needs first.
struct TodayLessonCard: View {
    let today: GuruToday?
    let learning: HubLearning
    let writer: LessonWriter
    let onNewGoal: () -> Void
    let onWrite: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Today's lesson").sectionLabel(palette)
            if let lesson = today?.lesson {
                Text(lesson.title).font(Typo.display(22, weight: .semibold)).foregroundStyle(palette.ink).fixedSize(horizontal: false, vertical: true)
                Text("\(GuruText.topicPrefix(lesson))Day \(lesson.dayNumber) · \(GuruText.minutes(lesson)) min read")
                    .font(Typo.ui(13)).foregroundStyle(palette.secondary).lines(2)
                Button(lesson.isCompleted ? "Read again" : "Start lesson") { app.show(.learning, pushing: [.lesson(lesson.id)]) }
                .buttonStyle(PrimaryButtonStyle(fill: palette.accentFill))
                .accessibilityIdentifier("guru-start-lesson")
            } else if learning.goals.isEmpty {
                Text("Tell Guru what you want to learn.").font(Typo.display(22, weight: .semibold)).foregroundStyle(palette.ink)
                Text("It plans a syllabus, then writes a short lesson each day with a quick check at the end.").font(Typo.ui(14)).foregroundStyle(palette.secondary)
                Button("Start a goal", action: onNewGoal).buttonStyle(PrimaryButtonStyle(fill: palette.accentFill))
                    .accessibilityIdentifier("guru-first-goal")
            } else if learning.goals.allSatisfy({ $0.isPlanning || $0.syllabusError != nil }) {
                Text("Guru is planning your syllabus.").font(Typo.display(20, weight: .semibold)).foregroundStyle(palette.ink)
                Text("Lessons start once it has.").font(Typo.ui(14)).foregroundStyle(palette.secondary)
            } else if learning.dueReviews == 0, learning.goals.allSatisfy({ $0.totalConcepts > 0 && $0.taughtConcepts >= $0.totalConcepts }) {
                Text("You have taught everything.").font(Typo.display(22, weight: .semibold)).foregroundStyle(palette.ink)
                Text("Every concept in your goals has a lesson. Start a new goal for more.").font(Typo.ui(14)).foregroundStyle(palette.secondary)
                Button("Start a goal", action: onNewGoal).buttonStyle(PrimaryButtonStyle(fill: palette.accentFill))
            } else {
                Text("No lesson yet today.").font(Typo.display(22, weight: .semibold)).foregroundStyle(palette.ink)
                switch writer.state {
                case .writing:
                    HStack(spacing: 10) { ProgressView(); Text("Guru is writing. This can take a few minutes.").font(Typo.ui(14)).foregroundStyle(palette.secondary) }
                        .accessibilityElement(children: .combine)
                case .failed(let reason):
                    Text(reason).font(Typo.ui(14)).foregroundStyle(palette.danger)
                    Button("Try again", action: onWrite).buttonStyle(PrimaryButtonStyle(fill: palette.accentFill))
                case .idle:
                    Button("Write today's lesson", action: onWrite).buttonStyle(PrimaryButtonStyle(fill: palette.accentFill))
                        .accessibilityIdentifier("guru-write-lesson")
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.rule, lineWidth: 1))
        .padding(.vertical, 4)
    }
}

/// One sheet to tell Guru what to learn: the topic, how far along you are, and by when.
struct NewGoalSheet: View {
    let created: () async -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var topic = ""
    @State private var level: GuruLevel = .beginner
    @State private var days: Int?
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    private static let timelines: [(String, Int?)] = [("No deadline", nil), ("1 week", 7), ("1 month", 30)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("What do you want to learn?").sectionLabel(palette)
                        TextField("e.g. How transformers work", text: $topic, axis: .vertical)
                            .lineLimit(2...5).font(Typo.serif(19)).focused($focused)
                            .padding(14).background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .accessibilityIdentifier("guru-topic")
                    }
                    pills("Where are you now?", GuruLevel.allCases.map { ($0.rawValue, $0 == level) }) { level = GuruLevel.allCases[$0] }
                    pills("By when?", Self.timelines.map { ($0.0, $0.1 == days) }) { days = Self.timelines[$0].1 }
                    if let problem { Text(problem).font(Typo.ui(14)).foregroundStyle(palette.danger) }
                    Button(busy ? "Planning…" : "Build syllabus") { Task { await create() } }
                        .buttonStyle(PrimaryButtonStyle(fill: palette.accentFill))
                        .disabled(busy || topic.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
                        .accessibilityIdentifier("guru-build")
                    Text("Guru plans the concepts in the background; it takes a minute or two.").font(Typo.ui(13)).foregroundStyle(palette.tertiary)
                }
                .padding(20)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background(palette.page)
            .navigationTitle("New goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear { focused = true }
        }
        .presentationDetents([.large])
    }

    private func pills(_ title: String, _ items: [(String, Bool)], pick: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).sectionLabel(palette)
            HStack(spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    Button { Haptics.tick(); pick(index) } label: {
                        Text(item.0).font(Typo.ui(14, weight: .medium)).lines(1).minimumScaleFactor(0.8)
                            .padding(.horizontal, 12).frame(minHeight: 44).frame(maxWidth: .infinity)
                            .foregroundStyle(item.1 ? Color.white : palette.ink)
                            .background(item.1 ? palette.accentFill : palette.surface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(item.1 ? .isSelected : [])
                }
            }
        }
    }

    private func create() async {
        guard let api = app.hub?.api else { problem = "Mastisk is not set up."; return }
        busy = true
        defer { busy = false }
        do {
            _ = try await api.createGoal(topic: topic.trimmingCharacters(in: .whitespacesAndNewlines), level: level, days: days)
            Haptics.success()
            await created()
            dismiss()
        } catch {
            problem = HubErrorText.message(for: error)
        }
    }
}

/// One goal: where it stands, its lessons so far, and its syllabus.
struct LearningGoalView: View {
    let id: Int
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var detail: HubLearningGoalDetail?
    @State private var problem: String?
    @State private var retrying = false

    var body: some View {
        List {
            if let detail {
                Section {
                    Text(detail.goal.topic).font(Typo.display(22, weight: .semibold)).foregroundStyle(palette.ink)
                    if let description = detail.description, !description.isEmpty {
                        Text(description).font(Typo.ui(14)).foregroundStyle(palette.secondary)
                    }
                    if detail.goal.totalConcepts > 0 {
                        ProgressView(value: Double(detail.goal.taughtConcepts), total: Double(detail.goal.totalConcepts)).tint(palette.accent)
                            .accessibilityLabel("\(detail.goal.taughtConcepts) of \(detail.goal.totalConcepts) concepts taught")
                    }
                    Text(summary(detail.goal)).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                    if detail.goal.isPlanning {
                        Label("Guru is planning the syllabus…", systemImage: "hourglass").font(Typo.ui(14)).foregroundStyle(palette.secondary)
                    } else if let error = detail.goal.syllabusError {
                        Text("Syllabus failed: \(error)").font(Typo.ui(14)).foregroundStyle(palette.danger)
                        Button(retrying ? "Retrying…" : "Try again") { retry() }.disabled(retrying)
                    }
                }
                if !detail.lessons.isEmpty {
                    Section("Lessons") {
                        ForEach(detail.lessons) { lesson in
                            NavigationLink(value: AppRoute.lesson(lesson.id)) {
                                ListRow(lesson.title, subtitle: "Day \(lesson.dayNumber) · \(lesson.lessonDate)",
                                        symbol: lesson.isCompleted ? "checkmark.circle.fill" : "circle")
                            }
                            .accessibilityIdentifier("goal-lesson")
                        }
                    }
                }
                Section("Syllabus") {
                    if detail.syllabus.isEmpty { Text(detail.goal.isPlanning ? "Coming soon." : "No concepts yet.").foregroundStyle(palette.secondary) }
                    ForEach(detail.syllabus) { concept in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: symbol(concept.status)).foregroundStyle(concept.status == "mastered" ? palette.accent : palette.secondary)
                                .frame(width: 24).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(concept.title).font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink)
                                if let definition = concept.definition, !definition.isEmpty {
                                    Text(definition).font(Typo.ui(13)).foregroundStyle(palette.secondary).lines(4)
                                }
                                Text(concept.status == "pending" ? "Upcoming" : concept.status.capitalized).font(Typo.ui(11)).foregroundStyle(palette.tertiary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } else if let problem {
                Section { Text(problem).font(Typo.ui(14)).foregroundStyle(palette.danger) }
            } else {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("learning-goal-detail")
        .pageBackground(palette)
        .navigationTitle("Goal")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .task(id: detail?.goal.isPlanning) {
            while detail?.goal.isPlanning == true {
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled { return }
                await load()
            }
        }
    }

    private func load() async {
        do { detail = try await app.hub?.api.learningGoal(id: id); problem = nil } catch { if detail == nil { problem = HubErrorText.message(for: error) } }
    }

    private func retry() {
        guard let api = app.hub?.api else { return }
        retrying = true
        Task {
            try? await api.regenerateSyllabus(goalID: id)
            retrying = false
            await load()
        }
    }

    private func summary(_ goal: HubLearningGoal) -> String {
        var parts = [goal.status.capitalized]
        if let level = goal.level { parts.append(level) }
        if let target = goal.targetDate { parts.append("target \(TodoDay.short(TodoDay.day(of: target), today: TodoDay.string(Date())))") }
        return parts.joined(separator: " · ")
    }

    private func symbol(_ status: String) -> String {
        switch status {
        case "mastered": "checkmark.seal.fill"
        case "taught": "checkmark.circle"
        default: "circle.dashed"
        }
    }
}
