import CoreaderKit
import CoreaderUI
import SwiftUI

/// The one renderer for Mastisk text on the phone: articles, notes, the digest and Ask
/// answers. `MarkdownBlocks` cleans the text (no raw HTML, front matter or comments reach the
/// screen) and splits it into blocks; each block is native SwiftUI, except Mermaid, which is
/// drawn by Pele in a web view (`DiagramView`).
struct MarkdownView: View {
    let blocks: [MarkdownBlock]
    /// False in a preview of text being edited: a link must not leave the editor.
    let followsLinks: Bool
    @Environment(AppModel.self) private var app

    init(markdown: String, followsLinks: Bool = true) {
        blocks = MarkdownBlocks.parse(markdown)
        self.followsLinks = followsLinks
    }

    /// The text comes from web pages and from a model that read them, so a link in it is only
    /// followed when `LinkTarget` knows it (a book, an article, a web or mail address), never
    /// another app's scheme.
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                MarkdownBlockView(block: block)
                    .padding(.top, index == 0 ? 0 : spacing(before: block, after: blocks[index - 1]))
            }
        }
        .textSelection(.enabled)
        .followsLinks(followsLinks)
    }

    private func spacing(before block: MarkdownBlock, after previous: MarkdownBlock) -> CGFloat {
        switch (previous, block) {
        case (.listItem, .listItem): 5
        case (_, .heading): 22
        case (.heading, _): 8
        default: 14
        }
    }
}

extension View {
    /// Taps on links in this view's text go through `AppModel.follow`: pages push on the screen
    /// being read, web addresses open in the in-app browser. Text comes from web pages and from
    /// a model that read them, so only what `LinkTarget` knows is followed, never another app's scheme.
    func followsLinks(_ enabled: Bool = true) -> some View { modifier(LinkFollower(enabled: enabled)) }
}

private struct LinkFollower: ViewModifier {
    let enabled: Bool
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            guard let target = LinkTarget.parse(url.absoluteString) else { return .discarded }
            if enabled { app.follow(target) }
            return .handled
        })
    }
}

struct MarkdownBlockView: View {
    let block: MarkdownBlock
    @Environment(\.palette) private var palette

    var body: some View {
        switch block {
        case .heading(let level, let text):
            InlineText(text).font(Typo.display(level == 1 ? 22 : level == 2 ? 19 : 17, weight: .semibold)).foregroundStyle(palette.ink)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            InlineText(text).font(Typo.serif(17)).foregroundStyle(palette.ink).lineSpacing(4)
        case .listItem(let marker, let text, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).font(Typo.serif(17)).foregroundStyle(palette.tertiary).frame(minWidth: 18, alignment: .trailing)
                InlineText(text).font(Typo.serif(17)).foregroundStyle(palette.ink).lineSpacing(4)
            }
            .padding(.leading, CGFloat(depth) * 20)
        case .quote(let text):
            InlineText(text).font(Typo.serif(17, italic: true)).foregroundStyle(palette.secondary).lineSpacing(4)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(palette.rule).frame(width: 3) }
        case .callout(let kind, let title, let text):
            CalloutView(kind: kind, title: title, text: text)
        case .code(let language, let text):
            CodeBlockView(language: language, text: text)
        case .diagram(let source):
            DiagramView(source: source)
        case .table(let header, let rows):
            TableBlockView(header: header, rows: rows)
        case .image(let alt, let url):
            ImageNote(alt: alt, url: url)
        case .rule:
            Divider()
        }
    }
}

/// Inline Markdown (bold, italics, links, code) as the system renders it; text it cannot
/// parse shows as it is. Every link is the accent colour and underlined, so it reads as
/// something to tap.
struct InlineText: View {
    let markdown: String
    /// False where the text sits inside a tappable row: a link then reads as a name, not as something to tap.
    let underlinesLinks: Bool
    @Environment(\.palette) private var palette
    init(_ markdown: String, underlinesLinks: Bool = true) {
        self.markdown = markdown
        self.underlinesLinks = underlinesLinks
    }

    var body: Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var attributed = try? AttributedString(markdown: markdown, options: options) else { return Text(markdown) }
        for range in attributed.runs.filter({ $0.link != nil }).map(\.range) {
            attributed[range].foregroundColor = palette.accent
            if underlinesLinks { attributed[range].underlineStyle = .single }
        }
        return Text(attributed)
    }
}

private struct CalloutView: View {
    let kind: String
    let title: String?
    let text: String
    @Environment(\.palette) private var palette

    private var symbol: String {
        switch kind {
        case "warning", "caution", "danger", "bug": "exclamationmark.triangle"
        case "tip", "hint", "success", "check", "done": "lightbulb"
        case "question", "help", "faq": "questionmark.circle"
        case "quote", "cite": "quote.opening"
        default: "info.circle"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(palette.accent).accessibilityHidden(true).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                InlineText(title ?? kind.capitalized).font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink)
                if !text.isEmpty { InlineText(text).font(Typo.serif(16)).foregroundStyle(palette.ink).lineSpacing(3) }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct CodeBlockView: View {
    let language: String?
    let text: String
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let language, !language.isEmpty { Text(language).font(Typo.label()).foregroundStyle(palette.tertiary).textCase(.uppercase) }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text).font(.system(.footnote, design: .monospaced)).foregroundStyle(palette.ink).fixedSize(horizontal: true, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// A table scrolls sideways when its columns do not fit; cell text wraps at a readable width.
private struct TableBlockView: View {
    let header: [String]
    let rows: [[String]]
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ScaledMetric(relativeTo: .subheadline) private var characterWidth: CGFloat = 7.5
    @ScaledMetric(relativeTo: .caption) private var labelWidth: CGFloat = 84

    /// Each column is as wide as its longest cell, between 56 and 240 points; longer text
    /// wraps. Fixed widths keep the rows from overlapping inside the sideways scroll.
    private func width(ofColumn column: Int) -> CGFloat {
        let longest = ([header] + rows).compactMap { $0.indices.contains(column) ? MarkdownBlocks.plainText($0[column]).count : nil }.max() ?? 0
        return min(max(CGFloat(longest) * characterWidth + 4, 56), 240)
    }

    var body: some View {
        if sizeClass == .compact, header.count > 2 { stacked } else { grid }
    }

    /// On a phone a wide table would clip or scroll sideways: each row becomes a card with
    /// its first cell as the title and one "column: value" line for each of the others.
    private var stacked: some View {
        VStack(spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 4) {
                    InlineText(row.first ?? "").font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink)
                    ForEach(Array(row.enumerated().dropFirst()), id: \.offset) { column, cell in
                        if !MarkdownBlocks.plainText(cell).isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(header.indices.contains(column) ? MarkdownBlocks.plainText(header[column]) : "")
                                    .font(Typo.ui(12)).foregroundStyle(palette.tertiary).frame(width: labelWidth, alignment: .leading)
                                InlineText(cell).font(Typo.ui(14)).foregroundStyle(palette.ink)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .accessibilityIdentifier("markdown-table")
    }

    private var grid: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow { ForEach(Array(header.enumerated()), id: \.offset) { column, cell in cellView(cell, column: column, bold: true) } }
                Rectangle().fill(palette.rule).frame(height: 1).gridCellColumns(max(header.count, 1))
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow { ForEach(Array(row.enumerated()), id: \.offset) { column, cell in cellView(cell, column: column, bold: false) } }
                }
            }
            .padding(12)
        }
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityIdentifier("markdown-table")
    }

    private func cellView(_ cell: String, column: Int, bold: Bool) -> some View {
        InlineText(cell).font(Typo.ui(14, weight: bold ? .semibold : .regular)).foregroundStyle(palette.ink)
            .frame(width: width(ofColumn: column), alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }
}

/// Pictures in articles come from pages a model read; the web app drops them rather than
/// fetch them, and so does the phone. The caption stays, and a web address opens in the
/// in-app browser on tap.
private struct ImageNote: View {
    let alt: String
    let url: String
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    var body: some View {
        let target = LinkTarget.parse(url)
        Button {
            if case .web(let address)? = target { openURL(address) }
        } label: {
            Label(alt.isEmpty ? "Image" : alt, systemImage: "photo").font(Typo.ui(14)).foregroundStyle(palette.secondary)
                .frame(minHeight: 44, alignment: .leading)
        }
        .buttonStyle(.plain)
        .disabled(target == nil)
        .accessibilityLabel(alt.isEmpty ? "Image" : "Image: \(alt)")
    }
}
