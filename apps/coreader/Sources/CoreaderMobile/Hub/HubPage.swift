import CoreaderKit
import CoreaderUI
import SwiftUI

enum HubSheet: String, Identifiable {
    case capture, sync
    var id: String { rawValue }
}

/// Where a story opens from: a digest thread or an article row.
struct ArticleRoute: Hashable {
    var id: String
    var title: String
}

/// The frame every Mastisk-backed section shares: its title, the Sync and Capture buttons, and
/// the setup notice while there is no address. `content` gets the loaded screens and the
/// action that opens the Sync sheet.
struct HubPage<Content: View>: View {
    let section: AppSection
    @ViewBuilder let content: (HubScreens, @escaping () -> Void) -> Content
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    init(_ section: AppSection, @ViewBuilder content: @escaping (HubScreens, @escaping () -> Void) -> Content) {
        self.section = section
        self.content = content
    }

    var body: some View {
        Group {
            if let screens = app.screens {
                content(screens, { app.hubSheet = .sync })
            } else {
                HubSetupView()
            }
        }
        .background(palette.page)
        .navigationTitle(section.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if app.screens != nil {
                // Screens reload themselves (pull to refresh, on open): there is no refresh
                // button. This one only appears when something needs a look: offline or refused.
                if let problem = syncProblem {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { app.hubSheet = .sync } label: {
                            Label("Sync", systemImage: problem.symbol)
                        }
                        .accessibilityValue(problem.words)
                        .accessibilityIdentifier("sync-button")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { app.hubSheet = .capture } label: { Label("Capture", systemImage: "plus") }
                        .accessibilityIdentifier("capture-button")
                }
            }
        }
    }

    /// Why the Sync button shows (nil: nothing to look at). Waiting changes alone do not
    /// count: the strip above each screen already says so.
    private var syncProblem: (symbol: String, words: String)? {
        guard let status = app.hubStatus else { return nil }
        if status.failedCount > 0 { return ("exclamationmark.triangle", "\(status.failedCount) refused") }
        if status.isReachable == false { return ("wifi.slash", "offline") }
        return nil
    }
}

/// Shown instead of the Mastisk screens while there is no address to use.
private struct HubSetupView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        EmptyState(symbol: "network.slash", title: "Mastisk is not set up",
                   message: app.hubProblem ?? app.hubAddress.note ?? "Type the address of your Mastisk in Settings.",
                   actionTitle: "Open Settings") { app.section = .settings }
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

/// A label with its small icon after the text, for a "next" or a menu button.
struct TrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title; configuration.icon.font(.system(size: 10, weight: .bold)) }
    }
}

/// Where a value will be: a spinner, or why it did not arrive.
struct LoadingOrProblem: View {
    let problem: String?
    @Environment(\.palette) private var palette
    init(_ problem: String?) { self.problem = problem }

    var body: some View {
        if let problem {
            Text(problem).font(Typo.ui(14)).foregroundStyle(palette.danger)
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }
}

/// The empty, loading and failed states every list shares.
struct HubListState<Value: Sendable & Equatable, Content: View>: View {
    let model: HubListModel<Value>
    @ViewBuilder var content: (Value) -> Content

    var body: some View {
        switch model.state.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let reason):
            EmptyState(symbol: "exclamationmark.triangle", title: "Could not load", message: reason, tone: .problem,
                       actionTitle: "Try again") { Task { await model.reload() } }
        case .content:
            if let value = model.state.value { content(value) }
        }
    }
}
