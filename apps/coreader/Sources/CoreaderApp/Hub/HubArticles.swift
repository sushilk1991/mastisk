import CoreaderKit
import CoreaderUI
import SwiftUI

/// The wiki: a list with search across it, and a comfortable page to read one article.
struct HubArticles: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 0) {
            ArticleList().frame(width: 344)
            Rectangle().fill(palette.rule.opacity(0.7)).frame(width: 0.5)
            ArticleReader().frame(maxWidth: .infinity)
        }
    }
}

private struct ArticleList: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var hub = app.hub
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(palette.tertiary).accessibilityHidden(true)
                TextField("", text: $hub.query, prompt: Text("Search the wiki").foregroundStyle(palette.tertiary))
                    .textFieldStyle(.plain).font(Typo.ui(13)).foregroundStyle(palette.ink)
                    .focused($searchFocused)
                    .accessibilityLabel("Search the wiki")
                    .onSubmit { hub.openFirstArticle() }
                    .help("Search the wiki; Return opens the first article (⌘L to jump here)")
                if !hub.query.isEmpty {
                    Button { hub.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(palette.tertiary) }
                        .buttonStyle(.plain).accessibilityLabel("Clear search").help("Clear search")
                }
            }
            .padding(.horizontal, 12).frame(height: 32)
            .background(palette.raised.opacity(0.8), in: Capsule())
            .overlay(Capsule().strokeBorder(palette.rule, lineWidth: 0.5))
            .padding(.horizontal, 16).padding(.vertical, 14)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !hub.query.trimmingCharacters(in: .whitespaces).isEmpty {
                        searchResults
                    } else if let articles = hub.articles {
                        HStack {
                            Text("\(articles.value.count) articles").font(Typo.ui(11.5)).foregroundStyle(palette.tertiary)
                            Spacer()
                            HubStamp(fetchedAt: articles.fetchedAt, isOffline: articles.isOffline)
                        }
                        .padding(.horizontal, 20).padding(.bottom, 8)
                        ForEach(articles.value) { item in
                            row(id: item.id, title: item.title, meta: [item.kind, item.readingMinutes.map { "\($0) min" }].compactMap { $0 }.joined(separator: " · "), detail: item.summary)
                        }
                    } else {
                        Text(hub.isSyncing ? "Loading…" : "No articles saved yet.")
                            .font(Typo.ui(13)).foregroundStyle(palette.secondary).padding(20)
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollContentBackground(.hidden)
        }
        .onChange(of: hub.inputFocusRequests) { searchFocused = true }
        // Wait for a pause in typing, and cancel with the view or the next keystroke.
        .task(id: hub.query) {
            try? await Task.sleep(for: .milliseconds(320))
            if !Task.isCancelled { await hub.search() }
        }
        .background(palette.surface)
    }

    @ViewBuilder
    private var searchResults: some View {
        let hub = app.hub
        if let note = hub.searchNote {
            Text(note).font(Typo.ui(11.5)).foregroundStyle(palette.accent).padding(.horizontal, 20).padding(.bottom, 8)
        }
        if let results = hub.results {
            if results.isEmpty {
                Text("Nothing matches “\(hub.query)”.").font(Typo.ui(13)).foregroundStyle(palette.secondary).padding(20)
            }
            ForEach(results) { hit in
                row(id: hit.kind == "article" ? hit.targetID : nil, title: hit.title,
                    meta: [hit.subtitle, hit.kind == "article" ? nil : hit.kind].compactMap { $0 }.joined(separator: " · "),
                    detail: hit.snippet, highlighted: true)
            }
        } else {
            Text("Searching…").font(Typo.ui(13)).foregroundStyle(palette.secondary).padding(20)
        }
    }

    private func row(id: String?, title: String, meta: String, detail: String?, highlighted: Bool = false) -> some View {
        let hub = app.hub
        let isOn = id != nil && hub.selectedArticleID == id
        return Button {
            if let id { Task { await hub.open(article: id) } }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if let id, hub.isPinned(id) { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(palette.accent).accessibilityLabel("Pinned") }
                    Text(title).font(Typo.ui(13.5, weight: .semibold)).foregroundStyle(palette.ink).lineLimit(2).multilineTextAlignment(.leading)
                }
                if !meta.isEmpty { Text(meta).font(Typo.ui(11.5)).foregroundStyle(palette.tertiary) }
                if let detail, !detail.isEmpty {
                    (highlighted ? HubText.highlighted(detail, palette: palette) : Text(HubText.plain(detail)))
                        .font(Typo.ui(12.5)).foregroundStyle(palette.secondary).lineSpacing(2).lineLimit(2).multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isOn ? palette.raised : .clear)
            .overlay(alignment: .leading) { Rectangle().fill(isOn ? palette.accent : .clear).frame(width: 2) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(id == nil ? 0.6 : 1)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityLabel([title, meta, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

private struct ArticleReader: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        let hub = app.hub
        if let snapshot = hub.article, snapshot.value.id == hub.selectedArticleID {
            page(snapshot)
                .environment(\.openURL, OpenURLAction { url in
                    // The text is from the web: a link in it opens only as a web or mail address.
                    guard url.scheme == HubText.articleScheme else { return ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded }
                    Task { await hub.open(article: url.lastPathComponent) }
                    return .handled
                })
        } else if let error = hub.articleError {
            VStack(spacing: 8) {
                Image(systemName: "doc.text").font(.system(size: 28, weight: .light)).foregroundStyle(palette.tertiary).accessibilityHidden(true)
                Text(error).font(Typo.ui(13)).foregroundStyle(palette.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if hub.selectedArticleID != nil {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "books.vertical").font(.system(size: 28, weight: .light)).foregroundStyle(palette.tertiary).accessibilityHidden(true)
                Text("Pick an article to read").font(Typo.display(20)).foregroundStyle(palette.ink)
                Text("Search covers the whole wiki. Articles you have opened stay readable offline.")
                    .font(Typo.ui(13)).foregroundStyle(palette.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func page(_ snapshot: HubSnapshot<HubArticle>) -> some View {
        let article = snapshot.value
        let hub = app.hub
        let titles = hub.articles?.value ?? []
        return HubPage(width: 700) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(article.kind).sectionLabel(palette)
                    Spacer()
                    HubStamp(fetchedAt: snapshot.fetchedAt, isOffline: snapshot.isOffline)
                    Button { Task { await hub.togglePin(article.id) } } label: {
                        let pinned = hub.isPinned(article.id)
                        Label(pinned ? "Pinned" : "Pin", systemImage: pinned ? "pin.fill" : "pin")
                            .font(Typo.ui(12, weight: .medium))
                            .foregroundStyle(pinned ? palette.ink : palette.secondary)
                            .padding(.horizontal, 10).frame(height: 24)
                            .background(pinned ? palette.accent.opacity(0.12) : palette.ink.opacity(0.05), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 8)
                    .help(hub.isPinned(article.id) ? "Unpin this article in Mastisk" : "Pin this article in Mastisk")
                    .accessibilityLabel("Pin article")
                    .accessibilityValue(hub.isPinned(article.id) ? "Pinned" : "Not pinned")
                }
                .padding(.bottom, 10)
                Text(article.title).font(Typo.display(36, weight: .semibold)).foregroundStyle(palette.ink)
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.bottom, 10)
                let meta = [article.readingTime, HubDate.parse(article.updatedAt).map { "Updated " + $0.formatted(date: .abbreviated, time: .omitted) }]
                    .compactMap { $0 }.joined(separator: " · ")
                if !meta.isEmpty { Text(meta).font(Typo.ui(12)).foregroundStyle(palette.tertiary).padding(.bottom, 18) }
                if let summary = article.summary, !summary.isEmpty {
                    Text(HubText.plain(summary)).font(Typo.serif(18, italic: true)).foregroundStyle(palette.secondary)
                        .lineSpacing(6).fixedSize(horizontal: false, vertical: true).padding(.bottom, 24)
                }
                body(of: article, titles: titles)
                related(article, titles: titles)
                sources(article)
            }
        }
        .id(article.id)
    }

    @ViewBuilder
    private func body(of article: HubArticle, titles: [HubArticleSummary]) -> some View {
        if !article.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            MarkdownText(text: HubText.wikiLinks(article.bodyMarkdown, titles: titles), baseSize: 16.5, prose: true)
        } else if article.sections.isEmpty {
            Text("This article has no text yet.").font(Typo.ui(13)).foregroundStyle(palette.secondary)
        } else {
            VStack(alignment: .leading, spacing: 26) {
                ForEach(Array(article.sections.enumerated()), id: \.offset) { _, section in
                    let text = HubText.markdown(fromHTML: section.body ?? "")
                    VStack(alignment: .leading, spacing: 8) {
                        if let heading = section.h, !heading.isEmpty {
                            Text(heading).font(Typo.display(section.kind == "callout" ? 13 : 22, weight: .semibold))
                                .foregroundStyle(section.kind == "callout" ? palette.accent : palette.ink)
                                .textCase(section.kind == "callout" ? .uppercase : nil)
                        }
                        MarkdownText(text: text, baseSize: 16.5, prose: true)
                    }
                    .padding(section.kind == "callout" ? 16 : 0)
                    .background { if section.kind == "callout" { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.accent.opacity(0.07)) } }
                }
            }
        }
    }

    @ViewBuilder
    private func related(_ article: HubArticle, titles: [HubArticleSummary]) -> some View {
        if !article.related.isEmpty {
            Text("Related").sectionLabel(palette).padding(.top, 36).padding(.bottom, 10)
            FlowLayout(spacing: 6) {
                ForEach(article.related, id: \.id) { item in
                    Button { Task { await app.hub.open(article: item.id) } } label: {
                        Text(item.label ?? titles.first { $0.id == item.id }?.title ?? item.id)
                            .font(Typo.ui(12.5, weight: .medium)).foregroundStyle(palette.accent)
                            .padding(.horizontal, 10).frame(height: 26)
                            .background(palette.accent.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func sources(_ article: HubArticle) -> some View {
        if !article.sourceList.isEmpty {
            Text("Sources").sectionLabel(palette).padding(.top, 30).padding(.bottom, 8)
            ForEach(Array(article.sourceList.enumerated()), id: \.offset) { _, source in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let url = source.url.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme) {
                        Link(source.title ?? url.host ?? "Source", destination: url).font(Typo.ui(13)).foregroundStyle(palette.accent)
                    } else {
                        Text(source.title ?? "Source").font(Typo.ui(13)).foregroundStyle(palette.ink)
                    }
                    if let kind = source.kind { Text(kind).font(Typo.ui(11.5)).foregroundStyle(palette.tertiary) }
                }
                .padding(.vertical, 3)
            }
        }
    }
}

/// Mastisk's text arrives in three dialects: Markdown, light HTML in article sections,
/// and `[[wiki links]]`. This turns each into Markdown the app can draw.
enum HubText {
    static let articleScheme = "mastisk-article"

    private static func link(_ label: String, to id: String) -> String {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? id
        return "[\(label)](\(articleScheme):///\(encoded))"
    }

    /// `<em>`, `<strong>`, and `<span class="link" data-target="id">` become Markdown; any
    /// other tag is dropped; entities are decoded.
    static func markdown(fromHTML html: String) -> String {
        var s = html
        s = s.replacing(/<span[^>]*data-target="([^"]+)"[^>]*>(.*?)<\/span>/) { link(String($0.2), to: String($0.1)) }
        s = s.replacing(/<\/?(?:em|i)>/, with: "*")
        s = s.replacing(/<\/?(?:strong|b)>/, with: "**")
        s = s.replacing(/<br\s*\/?>/, with: "\n")
        s = s.replacing(/<\/(?:p|li|div)>/, with: "\n\n")
        s = s.replacing(/<[^>]+>/, with: "")
        return decodeEntities(s).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `[[Title]]` and `[[id|label]]` become links when the title (or id) names an article.
    static func wikiLinks(_ markdown: String, titles: [HubArticleSummary]) -> String {
        markdown.replacing(/\[\[([^\]|]+)(?:\|([^\]]+))?\]\]/) { match in
            let target = String(match.1).trimmingCharacters(in: .whitespaces)
            let label = match.2.map(String.init) ?? target
            let found = titles.first { $0.id == target || $0.title.caseInsensitiveCompare(target) == .orderedSame }
            return found.map { link(label, to: $0.id) } ?? label
        }
    }

    /// A preview line: no tags, no emphasis marks.
    static func plain(_ text: String) -> String {
        var s = markdown(fromHTML: text)
        s = s.replacing(/\[\[([^\]|]+)(?:\|([^\]]+))?\]\]/) { String($0.2 ?? $0.1) }
        s = s.replacing(/\[([^\]]+)\]\([^)]*\)/) { String($0.1) }
        return s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "*", with: "")
    }

    /// Search snippets mark the matched words with U+0002 before and U+0003 after.
    static func highlighted(_ snippet: String, palette: Palette) -> Text {
        var attributed = AttributedString()
        var inMatch = false
        for piece in snippet.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\u{2}" || $0 == "\u{3}" }) {
            var part = AttributedString(String(piece))
            if inMatch {
                part.inlinePresentationIntent = .stronglyEmphasized
                part.foregroundColor = palette.ink
            }
            attributed += part
            inMatch.toggle()
        }
        return Text(attributed)
    }

    private static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
    }
}
