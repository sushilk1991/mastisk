import CoreaderKit
import CoreaderUI
import SwiftUI

/// The content pipeline, idea to published: every piece under its stage. Swipe a row to send
/// it to the next stage, or long-press for any stage.
struct ContentPipelineView: View {
    let model: HubListModel<[HubContentItem]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { items in
                if items.isEmpty {
                    EmptyState(symbol: AppSection.content.symbol, title: "No content yet",
                               message: "Videos, articles, podcasts and newsletters you plan in Mastisk show here, stage by stage.")
                } else {
                    List {
                        ProblemSection(text: problem)
                        ForEach(HubContentItem.stages, id: \.self) { stage in
                            let rows = items.filter { $0.status == stage }
                            if !rows.isEmpty {
                                Section {
                                    ForEach(rows) { item in
                                        NavigationLink(value: AppRoute.contentItem(item.slug)) { row(item) }
                                            .accessibilityIdentifier("content-row")
                                            .swipeActions(edge: .trailing) {
                                                if let next = ContentText.next(after: item.status) {
                                                    Button { move(item, to: next) } label: { Label(next.capitalized, systemImage: "arrow.right") }
                                                        .tint(palette.accent)
                                                }
                                            }
                                            .contextMenu { ContentStageMenu(current: item.status) { move(item, to: $0) } }
                                    }
                                } header: {
                                    Text("\(stage.capitalized) · \(rows.count)")
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .accessibilityIdentifier("content-list")
                    .pageBackground(palette)
                    .refreshable { await model.reload() }
                }
            }
        }
        .task { await model.loadIfStale() }
    }

    private func row(_ item: HubContentItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.title).font(Typo.ui(16, weight: .medium)).foregroundStyle(palette.ink).lines(2)
            HStack(spacing: 6) {
                Image(systemName: ContentText.symbol(item.kind)).accessibilityHidden(true)
                Text(ContentText.subtitle(item))
                if item.needsTriage { Text("· needs triage").foregroundStyle(palette.danger) }
            }
            .font(Typo.ui(12)).foregroundStyle(palette.tertiary)
        }
        .frame(minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func move(_ item: HubContentItem, to stage: String) {
        Task {
            do {
                try await app.hub?.api.moveContent(slug: item.slug, to: stage)
                problem = nil
                await model.reload()
            } catch {
                problem = HubErrorText.message(for: error)
            }
        }
    }
}

enum ContentText {
    static func next(after stage: String) -> String? {
        guard let index = HubContentItem.stages.firstIndex(of: stage), index + 1 < HubContentItem.stages.count else { return nil }
        return HubContentItem.stages[index + 1]
    }

    static func symbol(_ kind: String) -> String {
        switch kind {
        case "video": "play.rectangle"
        case "podcast": "mic"
        case "newsletter": "envelope"
        default: "doc.text"
        }
    }

    static func subtitle(_ item: HubContentItem) -> String {
        var parts = [item.kind.capitalized]
        if let channel = item.channel, !channel.isEmpty { parts.append(channel) }
        if let domain = item.domain, !domain.isEmpty { parts.append(domain) }
        if let date = PersonalFormat.day(item.publishDate) { parts.append(item.status == "published" || item.status == "done" ? "published \(date)" : "for \(date)") }
        return parts.joined(separator: " · ")
    }
}

/// The stages as menu items, the current one ticked.
struct ContentStageMenu: View {
    let current: String
    let pick: (String) -> Void

    var body: some View {
        ForEach(HubContentItem.stages, id: \.self) { stage in
            Button { pick(stage) } label: {
                if stage == current { Label(stage.capitalized, systemImage: "checkmark") } else { Text(stage.capitalized) }
            }
            .disabled(stage == current)
        }
    }
}

/// One piece: its stage (change it from the menu), where it goes and the outline.
struct ContentItemView: View {
    let slug: String
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var problem: String?

    var body: some View {
        HubRecordPage(make: { hub in
            HubListModel(cached: { await hub.cachedContentItem(slug) }, refresh: { try await hub.refreshContentItem(slug) })
        }) { detail, model in
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(detail.item.title).font(Typo.display(22)).foregroundStyle(palette.ink)
                        Text(ContentText.subtitle(detail.item)).font(Typo.ui(13)).foregroundStyle(palette.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    Menu {
                        ContentStageMenu(current: detail.item.status) { stage in move(to: stage, model) }
                    } label: {
                        HStack {
                            Text("Stage")
                            Spacer()
                            Text(detail.item.status.capitalized).foregroundStyle(palette.accent)
                            Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(palette.tertiary)
                        }
                        .font(Typo.ui(16)).frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("content-stage")
                    if let url = detail.item.url.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme?.lowercased()) {
                        Link(destination: url) { Label(url.host() ?? "Open link", systemImage: "arrow.up.right.square").frame(minHeight: 44, alignment: .leading) }
                    }
                }
                ProblemSection(text: problem)
                if !detail.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section("Outline") { MarkdownView(markdown: detail.body) }
                }
            }
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("content-detail")
            .pageBackground(palette)
            .refreshable { await model.reload() }
        }
        .background(palette.page)
        .navigationTitle("Content")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func move(to stage: String, _ model: HubListModel<HubContentDetail>) {
        Task {
            do {
                try await app.hub?.api.moveContent(slug: slug, to: stage)
                problem = nil
                await model.reload()
                await app.screens?.content.reload()
            } catch {
                problem = HubErrorText.message(for: error)
            }
        }
    }
}
