import CoreaderKit
import CoreaderUI
import SwiftUI

/// The questions the wiki's pages say they leave open, newest first: a place to pick what
/// to read or ask next. Tap one to open its page; swipe to ask about it.
struct OpenQuestionsView: View {
    let model: HubListModel<HubOpenQuestions>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { page in
                let shown = filtered(page.questions)
                List {
                    Section {
                        ForEach(shown) { question in
                            NavigationLink(value: AppRoute.article(ArticleRoute(id: question.articleID, title: question.articleTitle))) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(question.articleTitle).font(Typo.ui(12, weight: .semibold)).foregroundStyle(palette.tertiary).lines(1)
                                    Text(HubText.plain(html: question.body)).font(Typo.serif(16)).foregroundStyle(palette.ink).lines(6)
                                }
                                .padding(.vertical, 2)
                            }
                            .swipeActions(edge: .trailing) {
                                Button {
                                    app.ask(scope: .article(id: question.articleID, title: question.articleTitle),
                                            selection: HubText.plain(html: question.body))
                                } label: { Label("Ask", systemImage: "sparkles") }
                                    .tint(palette.accent)
                            }
                            .accessibilityIdentifier("open-question")
                        }
                        if shown.isEmpty {
                            Text(query.isEmpty ? "No open questions." : "Nothing matches.").foregroundStyle(palette.secondary)
                        }
                    } header: {
                        if let total = page.total { Text("\(total.formatted()) open across \((page.articles ?? 0).formatted()) pages") }
                    } footer: {
                        if let total = page.total, total > page.questions.count, query.isEmpty {
                            Text("Showing the latest \(page.questions.count).")
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .accessibilityIdentifier("open-questions-list")
                .pageBackground(palette)
                .refreshable { await model.reload() }
            }
        }
        .searchable(text: $query, prompt: "Filter questions")
        .task { await model.loadIfStale() }
    }

    private func filtered(_ questions: [HubOpenQuestion]) -> [HubOpenQuestion] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return questions }
        return questions.filter {
            $0.articleTitle.localizedCaseInsensitiveContains(needle) || HubText.plain(html: $0.body).localizedCaseInsensitiveContains(needle)
        }
    }
}
