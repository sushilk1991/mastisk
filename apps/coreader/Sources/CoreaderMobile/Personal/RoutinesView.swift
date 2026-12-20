import CoreaderKit
import CoreaderUI
import SwiftUI

/// Daily routines by time of day, with their streaks. Tap the circle to check one off today
/// (tap again to take it back).
struct RoutinesView: View {
    let model: HubListModel<[HubRoutine]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { routines in
                if routines.isEmpty {
                    EmptyState(symbol: AppSection.routines.symbol, title: "No routines yet",
                               message: "Routines you set up in Mastisk show here, with their streaks, so you can check them off.")
                } else {
                    List {
                        Section {
                            StatTiles([
                                ("\(routines.filter(\.completedToday).count) of \(routines.count)", "Done today"),
                                ("\(routines.map(\.streak.current).max() ?? 0)", "Best streak"),
                            ])
                        }
                        ProblemSection(text: problem)
                        ForEach(HubRoutine.timesOfDay, id: \.self) { time in
                            let group = routines.filter { $0.timeOfDay == time }
                            if !group.isEmpty {
                                Section(time.capitalized) {
                                    ForEach(group) { routine in
                                        RoutineRow(routine: routine, model: model, problem: $problem, showsStreakDetail: true)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .accessibilityIdentifier("routines-list")
                    .pageBackground(palette)
                    .refreshable { await model.reload() }
                }
            }
        }
        .task { await model.loadIfStale() }
    }
}

/// One routine: the check, its name and how long the run is. Used here and on Today.
struct RoutineRow: View {
    let routine: HubRoutine
    let model: HubListModel<[HubRoutine]>
    @Binding var problem: String?
    var showsStreakDetail = false
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var busy = false

    var body: some View {
        HStack(spacing: 4) {
            Button { toggle() } label: {
                Image(systemName: routine.completedToday ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(routine.completedToday ? palette.accent : palette.secondary)
                    .tapTarget()
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityLabel(routine.name)
            .accessibilityValue(routine.completedToday ? "Done today" : "Not done today")
            .accessibilityHint("Double tap to \(routine.completedToday ? "take it back" : "mark it done")")
            .accessibilityAddTraits(.isToggle)
            .accessibilityIdentifier("routine-check")
            VStack(alignment: .leading, spacing: 2) {
                Text(routine.name).font(Typo.ui(16)).foregroundStyle(routine.completedToday ? palette.secondary : palette.ink)
                    .strikethrough(routine.completedToday).accessibilityHidden(true)
                Text(detail).font(Typo.ui(12)).foregroundStyle(palette.tertiary).accessibilityIdentifier("routine-detail")
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
    }

    private var detail: String {
        let streak = routine.streak
        var parts = [streak.current == 1 ? "1 day streak" : "\(streak.current) day streak"]
        if showsStreakDetail {
            if streak.longest > streak.current { parts.append("best \(streak.longest)") }
            if let done = streak.daysDone, let target = streak.targetDays { parts.append("\(done) of \(target) days") }
            else { parts.append("\(Int((streak.rate30d * 100).rounded()))% of 30 days") }
        }
        return parts.joined(separator: " · ")
    }

    private func toggle() {
        guard let hub = app.hub else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await hub.api.toggleRoutine(slug: routine.slug)
                problem = nil
                await model.reload()
            } catch {
                problem = HubErrorText.message(for: error)
            }
        }
    }
}
