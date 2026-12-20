import CoreaderKit
import CoreaderUI
import SwiftUI

/// What is being studied: the streak, reviews that are due, today's lesson and each goal's
/// progress through its syllabus. Lessons and review questions are done on the Mac or the web
/// for now; this is the place to see where each goal stands.
struct LearningView: View {
    let model: HubListModel<HubLearning>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .body) private var tileWidth: CGFloat = 92

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { learning in
                List {
                    Section {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 8, alignment: .top)], alignment: .leading, spacing: 8) {
                            StatTile(value: "\(learning.streak)", label: learning.streak == 1 ? "Day streak" : "Day streak")
                            StatTile(value: "\(learning.dueReviews)", label: "Reviews due")
                            StatTile(value: "\(learning.goals.filter { $0.status == "active" }.count)", label: "Active goals")
                        }
                        if let lesson = learning.lessonTitle {
                            Label("Today: \(lesson)", systemImage: "graduationcap").font(Typo.ui(15)).foregroundStyle(palette.ink)
                        }
                    }
                    Section("Goals") {
                        if learning.goals.isEmpty { Text("No learning goals yet. Start one in Mastisk on the Mac or the web.").foregroundStyle(palette.secondary) }
                        ForEach(learning.goals) { goal in
                            NavigationLink(value: AppRoute.learningGoal(goal.id)) { goalRow(goal) }
                                .accessibilityIdentifier("learning-goal")
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .accessibilityIdentifier("learning-list")
                .pageBackground(palette)
                .refreshable { await model.reload() }
            }
        }
        .task { await model.loadIfStale() }
    }

    private func goalRow(_ goal: HubLearningGoal) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(goal.topic).font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink).lines(2)
            if goal.totalConcepts > 0 {
                ProgressView(value: Double(goal.taughtConcepts), total: Double(goal.totalConcepts)).tint(palette.accent)
                    .accessibilityLabel("\(goal.taughtConcepts) of \(goal.totalConcepts) concepts taught")
            }
            Text(detail(goal)).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
        }
        .padding(.vertical, 2)
    }

    private func detail(_ goal: HubLearningGoal) -> String {
        var parts = [goal.status.capitalized]
        if goal.totalConcepts > 0 { parts.append("\(goal.taughtConcepts)/\(goal.totalConcepts) taught") }
        if goal.masteredConcepts > 0 { parts.append("\(goal.masteredConcepts) mastered") }
        if goal.dueReviews > 0 { parts.append("\(goal.dueReviews) due") }
        return parts.joined(separator: " · ")
    }
}

/// One goal and its syllabus, concept by concept.
struct LearningGoalView: View {
    let id: Int
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var detail: HubLearningGoalDetail?
    @State private var problem: String?

    var body: some View {
        List {
            if let detail {
                Section {
                    Text(detail.goal.topic).font(Typo.display(20)).foregroundStyle(palette.ink)
                    if let description = detail.description, !description.isEmpty {
                        Text(description).font(Typo.ui(14)).foregroundStyle(palette.secondary)
                    }
                    Text(summary(detail.goal)).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                }
                Section("Syllabus") {
                    if detail.syllabus.isEmpty { Text("The syllabus is still being written.").foregroundStyle(palette.secondary) }
                    ForEach(detail.syllabus) { concept in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: symbol(concept.status)).foregroundStyle(concept.status == "mastered" ? palette.accent : palette.secondary)
                                .frame(width: 24).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(concept.title).font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink)
                                if let definition = concept.definition, !definition.isEmpty {
                                    Text(definition).font(Typo.ui(13)).foregroundStyle(palette.secondary).lines(4)
                                }
                                Text(concept.status.capitalized).font(Typo.ui(11)).foregroundStyle(palette.tertiary)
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
        .task {
            do { detail = try await app.hub?.api.learningGoal(id: id) } catch { problem = HubErrorText.message(for: error) }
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
