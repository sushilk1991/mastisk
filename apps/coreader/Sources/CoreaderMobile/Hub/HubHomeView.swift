import CoreaderKit
import SwiftUI

enum HubSection: String, CaseIterable, Identifiable {
    case today, articles, notes, tasks, ask
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum HubSheet: String, Identifiable {
    case capture, sync
    var id: String { rawValue }
}

/// Where a story opens from: a digest thread or an article row.
struct ArticleRoute: Hashable {
    var id: String
    var title: String
}

struct HubHomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        @Bindable var app = app
        NavigationStack(path: $app.hubPath) {
            Group {
                if let screens = app.screens {
                    VStack(spacing: 0) {
                        Picker("Section", selection: $app.hubSection) {
                            ForEach(HubSection.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("hub-section")
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        sectionView(screens)
                    }
                } else {
                    HubSetupView()
                }
            }
            .background(palette.page)
            .navigationTitle("Mastisk")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: ArticleRoute.self) { ArticleScreen(route: $0) }
            .toolbar {
                if app.screens != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { app.hubSheet = .sync } label: {
                            Label("Sync", systemImage: syncIcon)
                        }
                        .accessibilityValue(syncValue)
                        .accessibilityIdentifier("sync-button")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { app.hubSheet = .capture } label: { Label("Capture", systemImage: "plus") }
                            .accessibilityIdentifier("capture-button")
                    }
                }
            }
            .sheet(item: $app.hubSheet) { sheet in
                switch sheet {
                case .capture: CaptureView().environment(\.palette, palette)
                case .sync: SyncView().environment(\.palette, palette)
                }
            }
        }
    }

    @ViewBuilder
    private func sectionView(_ screens: HubScreens) -> some View {
        let openSync = { app.hubSheet = .sync }
        switch app.hubSection {
        case .today: TodayView(model: screens.digest, openSync: openSync)
        case .articles: ArticlesView(model: screens.articles, openSync: openSync)
        case .notes: HubNotesView(model: screens.notes, openSync: openSync)
        case .tasks: TasksView(model: screens.tasks, openSync: openSync)
        case .ask: AskView(openSync: openSync)
        }
    }

    /// What VoiceOver adds to "Sync": the state the icon shows.
    private var syncValue: String {
        guard let status = app.hubStatus else { return "" }
        var parts: [String] = []
        if status.failedCount > 0 { parts.append("\(status.failedCount) refused") }
        if status.pendingCount > 0 { parts.append("\(status.pendingCount) waiting to send") }
        if status.isReachable == false { parts.append("offline") }
        return parts.joined(separator: ", ")
    }

    private var syncIcon: String {
        let status = app.hubStatus
        if (status?.failedCount ?? 0) > 0 { return "exclamationmark.arrow.triangle.2.circlepath" }
        return (status?.pendingCount ?? 0) > 0 ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.triangle.2.circlepath"
    }
}

/// Shown instead of the Mastisk screens while there is no address to use.
private struct HubSetupView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "network.slash").font(.system(size: 40, weight: .light)).foregroundStyle(palette.tertiary)
                .accessibilityHidden(true)
            Text("Mastisk is not set up").font(Typo.display(22)).foregroundStyle(palette.ink)
            Text(app.hubProblem ?? app.hubAddress.note ?? "Your Mac writes Mastisk's address into the Coreader folder. Choose that folder, or type the address in Settings.")
                .font(Typo.ui(15)).foregroundStyle(palette.secondary).multilineTextAlignment(.center)
            Button("Open Settings") { app.tab = .settings }.buttonStyle(.borderedProminent)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The strips above a screen: offline with the data's age, queued and refused changes.
struct HubBannerStack: View {
    let banners: [HubBanner]
    let openSync: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Array(banners.enumerated()), id: \.offset) { _, banner in
                Button(action: openSync) {
                    HStack(spacing: 8) {
                        Image(systemName: icon(banner)).accessibilityHidden(true)
                        Text(banner.text(now: Date())).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .font(Typo.ui(13))
                    .foregroundStyle(banner.needsAttention ? palette.danger : palette.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(banner.needsAttention ? palette.danger.opacity(0.12) : palette.surface, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Sync")
                .accessibilityIdentifier("hub-banner")
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, banners.isEmpty ? 0 : 6)
    }

    private func icon(_ banner: HubBanner) -> String {
        switch banner {
        case .offline: "wifi.slash"
        case .pending: "clock"
        case .failed, .queueRecovered: "exclamationmark.triangle"
        }
    }
}

/// The empty, loading and failed states every list shares.
struct HubListState<Value: Sendable & Equatable, Content: View>: View {
    let model: HubListModel<Value>
    @ViewBuilder var content: (Value) -> Content
    @Environment(\.palette) private var palette

    var body: some View {
        switch model.state.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let reason):
            VStack(spacing: 12) {
                Text(reason).font(Typo.ui(15)).foregroundStyle(palette.secondary).multilineTextAlignment(.center)
                Button("Try again") { Task { await model.reload() } }.buttonStyle(.bordered)
                    .accessibilityIdentifier("hub-retry")
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .content:
            if let value = model.state.value { content(value) }
        }
    }
}
