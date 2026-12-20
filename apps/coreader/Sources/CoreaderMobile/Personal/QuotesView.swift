import CoreaderKit
import CoreaderUI
import SwiftUI

/// The wiki's saved quotes (not the highlights in your Coreader books): search the words, tags
/// and sources, narrow to one kind of source, or to one book.
struct QuotesView: View {
    let model: HubListModel<[HubQuote]>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var search = ""
    @State private var sourceType: String?
    @State private var source: String?

    private static let types = ["book", "article", "podcast", "conversation"]

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { quotes in
                if quotes.isEmpty {
                    EmptyState(symbol: AppSection.quotes.symbol, title: "No quotes yet",
                               message: "Quotes you save in Mastisk, from a book, an article or a conversation, show here.")
                } else {
                    list(quotes)
                }
            }
        }
        .task { await model.loadIfStale() }
    }

    private func list(_ quotes: [HubQuote]) -> some View {
        let shown = HubQuoteFilter.apply(quotes, search: search, sourceType: sourceType, source: source)
        let present = Self.types.filter { type in quotes.contains { $0.sourceType == type } }
        return List {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip("All", selected: sourceType == nil) { sourceType = nil; source = nil }
                        ForEach(present, id: \.self) { type in
                            chip(Self.plural(type), selected: sourceType == type) { sourceType = type; source = nil }
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(Color.clear)
                if sourceType == "book" {
                    let books = HubQuoteFilter.sources(quotes, sourceType: "book")
                    Picker("Book", selection: $source) {
                        Text("Every book").tag(String?.none)
                        ForEach(books, id: \.name) { book in Text("\(book.name) (\(book.count))").tag(String?.some(book.name)) }
                    }
                    .font(Typo.ui(15))
                    .accessibilityIdentifier("quotes-book-filter")
                }
            }
            Section {
                if shown.isEmpty { Text("No quotes match.").foregroundStyle(palette.secondary).accessibilityIdentifier("quotes-none") }
                ForEach(shown) { quote in
                    NavigationLink(value: AppRoute.quote(quote.id)) { row(quote) }
                        .accessibilityIdentifier("quote-row")
                }
            } header: {
                if !shown.isEmpty { Text(shown.count == 1 ? "1 quote" : "\(shown.count) quotes") }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("quotes-list")
        .pageBackground(palette)
        .searchable(text: $search, prompt: "Search quotes")
        .refreshable { await model.reload() }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Chip(title, isSelected: selected).tapTarget() }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private static func plural(_ type: String) -> String {
        switch type {
        case "book": "Books"
        case "article": "Articles"
        case "podcast": "Podcasts"
        default: "Conversations"
        }
    }

    private func row(_ quote: HubQuote) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(quote.text).font(Typo.display(16)).foregroundStyle(palette.ink).lines(5)
            Text(QuoteText.source(quote)).font(Typo.ui(12)).foregroundStyle(palette.tertiary).lines(2)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

enum QuoteText {
    static func source(_ quote: HubQuote) -> String {
        var parts: [String] = []
        if let ref = quote.sourceRef, !ref.isEmpty { parts.append(ref) } else { parts.append(quote.sourceType.capitalized) }
        parts += quote.tags.map { "#\($0)" }
        return parts.joined(separator: " · ")
    }
}

/// One quote in full, with where it came from and the thoughts written beside it.
struct QuoteDetailView: View {
    let id: String
    @Environment(\.palette) private var palette

    var body: some View {
        HubRecordPage(make: { hub in
            HubListModel(cached: { await hub.cachedQuote(id) }, refresh: { try await hub.refreshQuote(id) })
        }) { detail, model in
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(detail.quote.text).font(Typo.display(20)).foregroundStyle(palette.ink).textSelection(.enabled)
                        Text(QuoteText.source(detail.quote)).font(Typo.ui(13)).foregroundStyle(palette.secondary)
                    }
                    ShareLink(item: detail.quote.text) { Label("Share", systemImage: "square.and.arrow.up").frame(minHeight: 44, alignment: .leading) }
                }
                Section("Thoughts") {
                    if detail.thoughts.isEmpty { Text("No thoughts yet.").foregroundStyle(palette.secondary) }
                    ForEach(detail.thoughts) { thought in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(thought.text).font(Typo.ui(15)).foregroundStyle(palette.ink)
                            Text(PersonalFormat.day(thought.ts) ?? thought.ts).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("quote-detail")
            .pageBackground(palette)
            .refreshable { await model.reload() }
        }
        .background(palette.page)
        .navigationTitle("Quote")
        .navigationBarTitleDisplayMode(.inline)
    }
}
