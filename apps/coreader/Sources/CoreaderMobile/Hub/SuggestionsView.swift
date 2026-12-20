import CoreaderKit
import CoreaderUI
import SwiftUI

/// Concepts the wiki mentions but has no page for. Create the page, or dismiss the idea.
struct SuggestionsView: View {
    let model: HubListModel<[HubWikiSuggestion]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var problem: String?
    @State private var busy: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { items in
                List {
                    if let problem {
                        Section { Text(problem).font(Typo.ui(13)).foregroundStyle(palette.danger) }
                    }
                    Section {
                        if items.isEmpty { Text("Nothing waiting. Suggestions appear as pages mention new concepts.").foregroundStyle(palette.secondary) }
                        ForEach(items) { item in row(item) }
                    } header: {
                        if !items.isEmpty { Text("\(items.count) waiting") }
                    } footer: {
                        if !items.isEmpty { Text("Creating a page starts it as a stub that Mastisk fills in.") }
                    }
                }
                .listStyle(.insetGrouped)
                .accessibilityIdentifier("suggestions-list")
                .pageBackground(palette)
                .refreshable { await model.reload() }
            }
        }
        .task { await model.loadIfStale() }
    }

    private func row(_ item: HubWikiSuggestion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.title).font(Typo.display(16, weight: .semibold)).foregroundStyle(palette.ink).lines(2)
                Spacer(minLength: 8)
                if let kind = item.kind { Chip(kind) }
            }
            Text(mentions(item)).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
            // Tinted, not filled: fifty filled buttons down the list read as a wall of red.
            HStack(spacing: 12) {
                Button { decide(item, .promote) } label: { Text("Create page") }
                    .buttonStyle(.bordered)
                    .tint(palette.accent)
                Button { decide(item, .dismiss) } label: { Text("Dismiss") }
                    .buttonStyle(.bordered)
                    .tint(palette.secondary)
            }
            .controlSize(.regular)
            .disabled(busy.contains(item.slug))
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("suggestion-row")
    }

    private func mentions(_ item: HubWikiSuggestion) -> String {
        let pages = item.referrers.count
        let seen = item.occurrences > 1 ? "Seen \(item.occurrences) times" : "Seen once"
        return pages > 0 ? "\(seen) · on \(pages == 1 ? "1 page" : "\(pages) pages")" : seen
    }

    private func decide(_ item: HubWikiSuggestion, _ action: HubSuggestionAction) {
        busy.insert(item.slug)
        Task {
            defer { busy.remove(item.slug) }
            do {
                try await app.hub?.api.decide(suggestion: item.slug, action)
                problem = nil
                await model.reload()
            } catch {
                problem = HubErrorText.message(for: error)
            }
        }
    }
}
