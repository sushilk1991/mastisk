import CoreaderKit
import CoreaderUI
import SwiftUI

/// Projects, areas and retainers, with how many to-dos each has open.
struct ProjectsView: View {
    let model: HubListModel<[HubProject]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { projects in
                if projects.isEmpty {
                    EmptyState(symbol: AppSection.projects.symbol, title: "No projects yet",
                               message: "Projects you start in Mastisk show here with their milestones, to-dos and time.")
                } else {
                    List {
                        ForEach(Self.groups, id: \.title) { group in
                            let rows = projects.filter { group.statuses.contains($0.status) }
                            if !rows.isEmpty {
                                Section(group.title) {
                                    ForEach(rows) { project in
                                        NavigationLink(value: AppRoute.project(project.slug)) { row(project) }
                                            .accessibilityIdentifier("project-row")
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .accessibilityIdentifier("projects-list")
                    .pageBackground(palette)
                    .refreshable { await model.reload() }
                }
            }
        }
        .task { await model.loadIfStale() }
    }

    private static let groups: [(title: String, statuses: Set<String>)] = [
        ("Active", ["active"]), ("Someday and paused", ["someday", "paused"]), ("Done", ["done"]),
    ]

    private func row(_ project: HubProject) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name).font(Typo.ui(16, weight: .medium)).foregroundStyle(palette.ink).lines(2)
                Text(ProjectText.subtitle(project)).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
            }
            Spacer(minLength: 8)
            if project.openTaskCount > 0 {
                Text("\(project.openTaskCount)").font(Typo.ui(13, weight: .medium).monospacedDigit()).foregroundStyle(palette.secondary)
                    .accessibilityLabel("\(project.openTaskCount) open to-dos")
            }
        }
        .frame(minHeight: 44)
    }
}

enum ProjectText {
    static func subtitle(_ project: HubProject) -> String {
        var parts = [project.type.capitalized]
        if let domain = project.domain, !domain.isEmpty { parts.append(domain) }
        if let due = PersonalFormat.day(project.due) { parts.append("due \(due)") }
        return parts.joined(separator: " · ")
    }
}

/// One project: its milestones (tap to tick), its open to-dos (tap the circle to finish one)
/// and the time logged.
struct ProjectDetailView: View {
    let slug: String
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var problem: String?

    var body: some View {
        HubRecordPage(make: { hub in
            HubListModel(cached: { await hub.cachedProject(slug) }, refresh: { try await hub.refreshProject(slug) })
        }) { detail, model in
            List {
                headerSection(detail)
                ProblemSection(text: problem)
                milestoneSection(detail, model)
                todoSection
                timeSection(detail)
            }
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("project-detail")
            .pageBackground(palette)
            .refreshable {
                await model.reload()
                await app.screens?.tasks.reload()
            }
        }
        .background(palette.page)
        .navigationTitle("Project")
        .navigationBarTitleDisplayMode(.inline)
        .task { await app.screens?.tasks.loadIfStale() }
    }

    private func headerSection(_ detail: HubProjectDetail) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(detail.project.name).font(Typo.display(22)).foregroundStyle(palette.ink)
                Text(ProjectText.subtitle(detail.project) + (detail.project.status == "active" ? "" : " · \(detail.project.status.capitalized)"))
                    .font(Typo.ui(13)).foregroundStyle(palette.secondary)
            }
            .accessibilityElement(children: .combine)
            StatTiles([
                (detail.milestones.isEmpty ? "None" : "\(detail.milestonesDone) of \(detail.milestones.count)", "Milestones"),
                ("\(openTasks.count)", "Open to-dos"),
                (PersonalFormat.hours(detail.totalHours), "Logged"),
            ])
        }
    }

    private func milestoneSection(_ detail: HubProjectDetail, _ model: HubListModel<HubProjectDetail>) -> some View {
        Section("Milestones") {
            if detail.milestones.isEmpty { Text("No milestones yet.").foregroundStyle(palette.secondary) }
            if !detail.milestones.isEmpty {
                ProgressView(value: Double(detail.milestonesDone), total: Double(detail.milestones.count)).tint(palette.accent)
                    .accessibilityLabel("\(detail.milestonesDone) of \(detail.milestones.count) milestones done")
            }
            ForEach(detail.milestones) { milestone in
                Button { tick(milestone, in: model) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: milestone.done ? "checkmark.circle.fill" : "circle").font(.title3)
                            .foregroundStyle(milestone.done ? palette.accent : palette.secondary).accessibilityHidden(true)
                        Text(milestone.text).font(Typo.ui(16)).strikethrough(milestone.done)
                            .foregroundStyle(milestone.done ? palette.secondary : palette.ink).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityValue(milestone.done ? "Done" : "Not done")
                .accessibilityAddTraits(.isToggle)
                .accessibilityIdentifier("milestone-row")
            }
        }
    }

    /// The To-dos list's own rows for this project, so a check here is a check there.
    private var projectTodos: [HubTaskRow] { (app.screens?.tasks.state.value ?? []).filter { $0.task.project == slug } }
    private var openTasks: [HubTaskRow] { projectTodos.filter { !$0.task.checked } }

    private var todoSection: some View {
        Section("To-dos") {
            let today = TodoDay.string(Date())
            if openTasks.isEmpty { Text("Nothing open.").foregroundStyle(palette.secondary).accessibilityIdentifier("project-todos-empty") }
            ForEach(openTasks) { row in
                TodoRowView(row: row, today: today, showsDay: true, onEdit: nil) {
                    Task { problem = await TodoWriter(app: app).toggle(row) }
                }
            }
            let done = projectTodos.filter(\.task.checked)
            if !done.isEmpty {
                DisclosureGroup("\(done.count) done") {
                    ForEach(done) { row in
                        TodoRowView(row: row, today: today, showsDay: false, onEdit: nil) {
                            Task { problem = await TodoWriter(app: app).toggle(row) }
                        }
                    }
                }
                .font(Typo.ui(14)).foregroundStyle(palette.secondary)
            }
        }
    }

    private func timeSection(_ detail: HubProjectDetail) -> some View {
        Section {
            if detail.timeEntries.isEmpty { Text("No time logged.").foregroundStyle(palette.secondary) }
            ForEach(detail.timeEntries.prefix(8)) { entry in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.text).font(Typo.ui(15)).foregroundStyle(palette.ink)
                        Text(PersonalFormat.day(entry.date) ?? entry.date).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                    }
                    Spacer(minLength: 8)
                    Text(PersonalFormat.hours(entry.hours)).font(Typo.ui(14).monospacedDigit()).foregroundStyle(palette.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Time")
        } footer: {
            if detail.last30DaysHours > 0 { Text("\(PersonalFormat.hours(detail.last30DaysHours)) in the last 30 days.") }
        }
    }

    private func tick(_ milestone: HubProjectDetail.Milestone, in model: HubListModel<HubProjectDetail>) {
        Task {
            do {
                try await app.hub?.api.setMilestone(project: slug, position: milestone.position, done: !milestone.done, expectedText: milestone.text)
                problem = nil
                await model.reload()
            } catch {
                problem = HubErrorText.message(for: error)
            }
        }
    }
}
