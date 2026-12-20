import CoreaderKit
import CoreaderUI
import SwiftUI

/// Podcast episodes and videos Mastisk has turned into pages: open one to read what it took
/// from the transcript.
struct PodcastsView: View {
    let model: HubListModel<[HubPodcast]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { items in
                let shown = filtered(items)
                List {
                    if shown.isEmpty { Text(query.isEmpty ? "No podcasts or videos yet." : "Nothing matches.").foregroundStyle(palette.secondary) }
                    ForEach(shown) { item in
                        NavigationLink(value: AppRoute.article(ArticleRoute(id: item.articleID, title: item.articleTitle))) { row(item) }
                            .accessibilityIdentifier("podcast-row")
                    }
                }
                .listStyle(.plain)
                .accessibilityIdentifier("podcasts-list")
                .pageBackground(palette)
                .refreshable { await model.reload() }
            }
        }
        .searchable(text: $query, prompt: "Filter episodes")
        .task { await model.loadIfStale() }
    }

    private func row(_ item: HubPodcast) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.sourceKind == "podcast" ? "headphones" : "play.rectangle")
                .font(.title3).foregroundStyle(palette.accent)
                .frame(width: 40, height: 40)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.articleTitle).font(Typo.display(16, weight: .semibold)).foregroundStyle(palette.ink).lines(2)
                Text(byline(item)).font(Typo.ui(12)).foregroundStyle(palette.tertiary).lines(1)
                let summary = HubText.plain(html: item.articleSummary)
                if !summary.isEmpty { Text(summary).font(Typo.ui(14)).foregroundStyle(palette.secondary).lines(3) }
            }
        }
        .padding(.vertical, 4)
    }

    private func byline(_ item: HubPodcast) -> String {
        [item.sourceAuthor, HubText.duration(seconds: item.durationSeconds), item.sourcePublishedAt.map { TodoDay.short(TodoDay.day(of: $0), today: TodoDay.string(Date())) }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func filtered(_ items: [HubPodcast]) -> [HubPodcast] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return items }
        return items.filter { $0.articleTitle.localizedCaseInsensitiveContains(needle) || ($0.sourceAuthor ?? "").localizedCaseInsensitiveContains(needle) }
    }
}

/// Roundtables: one question put to several models, with their synthesis.
struct RoundtablesView: View {
    let model: HubListModel<[HubRoundtable]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { items in
                List {
                    if items.isEmpty { Text("No roundtables yet. Start one from a note or page on the Mac or the web.").foregroundStyle(palette.secondary) }
                    ForEach(items) { item in
                        NavigationLink(value: AppRoute.roundtable(item.id)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.preview ?? "Roundtable \(item.id)").font(Typo.ui(15)).foregroundStyle(palette.ink).lines(4)
                                Text(detail(item)).font(Typo.ui(12)).foregroundStyle(item.status == "failed" ? palette.danger : palette.tertiary)
                            }
                            .padding(.vertical, 2)
                        }
                        .accessibilityIdentifier("roundtable-row")
                    }
                }
                .listStyle(.plain)
                .accessibilityIdentifier("roundtables-list")
                .pageBackground(palette)
                .refreshable { await model.reload() }
            }
        }
        .task { await model.loadIfStale() }
    }

    private func detail(_ item: HubRoundtable) -> String {
        var parts: [String] = []
        if let when = item.createdAt, let day = HubDate.parse(when).map({ TodoDay.string($0) }) { parts.append(TodoDay.short(day, today: TodoDay.string(Date()))) }
        if let type = item.inputType { parts.append("from a \(type)") }
        if item.status != "done" { parts.append(item.status) }
        return parts.joined(separator: " · ")
    }
}

/// One roundtable: the question, the synthesis, and what each model said.
struct RoundtableDetailView: View {
    let id: Int
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var table: HubRoundtable?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let table {
                    if let prompt = table.prompt, !prompt.isEmpty {
                        Text(prompt).font(Typo.display(20, weight: .semibold)).foregroundStyle(palette.ink)
                    }
                    if let synthesis = table.synthesis, !synthesis.isEmpty {
                        Text("Synthesis").sectionLabel(palette)
                        blocks(synthesis)
                    } else {
                        Text(table.status == "done" ? "No synthesis was written." : "Status: \(table.status)").font(Typo.ui(14)).foregroundStyle(palette.secondary)
                    }
                    if !table.perspectives.isEmpty {
                        Text("What each model said").sectionLabel(palette).padding(.top, 6)
                        ForEach(table.perspectives) { perspective in
                            DisclosureGroup {
                                blocks(perspective.content ?? "").padding(.top, 6)
                            } label: {
                                Text(perspective.backend.capitalized + (perspective.model.map { " · \($0)" } ?? ""))
                                    .font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink).frame(minHeight: 44, alignment: .leading)
                            }
                            .tint(palette.accent)
                        }
                    }
                } else if let problem {
                    Text(problem).font(Typo.ui(14)).foregroundStyle(palette.danger)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(20)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("roundtable-detail")
        .background(palette.page)
        .navigationTitle("Roundtable")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do { table = try await app.hub?.api.roundtable(id: id) } catch { problem = HubErrorText.message(for: error) }
        }
    }

    private func blocks(_ markdown: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(MarkdownBlocks.parse(markdown).enumerated()), id: \.offset) { _, block in MarkdownBlockView(block: block) }
        }
    }
}
