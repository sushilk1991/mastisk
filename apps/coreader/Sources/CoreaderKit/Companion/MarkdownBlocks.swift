import Foundation

/// Mastisk article and note bodies are Markdown, often with HTML and web-capture debris in
/// them. SwiftUI's `Text` only does inline styling, so the phone cleans the text
/// (`MarkdownCleaner`), splits it into blocks and draws each one; this is the splitting.
public enum MarkdownBlock: Sendable, Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    /// `marker` is "•", a checkbox or the number as written ("3."); `depth` is the nesting.
    case listItem(marker: String, text: String, depth: Int)
    case quote(String)
    /// A quote that opens with `[!kind] Title`.
    case callout(kind: String, title: String?, text: String)
    case code(language: String?, text: String)
    /// Mermaid source: drawn as a diagram.
    case diagram(String)
    case table(header: [String], rows: [[String]])
    case image(alt: String, url: String)
    case rule
}

public enum MarkdownBlocks {
    public static func parse(_ markdown: String) -> [MarkdownBlock] {
        parseCleaned(MarkdownCleaner.clean(markdown))
    }

    /// The text without any markup, on one line: for list previews and titles.
    public static func plainText(_ markdown: String, limit: Int? = nil) -> String {
        let parts: [String] = parse(markdown).compactMap { block in
            switch block {
            case .heading(_, let text), .paragraph(let text), .quote(let text), .listItem(_, let text, _): text
            case .callout(_, let title, let text): [title, text].compactMap { $0 }.joined(separator: " ")
            case .table(let header, let rows): ([header] + rows).map { $0.joined(separator: " ") }.joined(separator: " ")
            case .image(let alt, _): alt
            case .code, .diagram, .rule: nil
            }
        }
        let joined = parts.map(visibleText).joined(separator: " ")
        let flat = joined.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let limit else { return flat }
        return HubRows.clipped(flat, limit)
    }

    /// Inline Markdown as the reader sees it, without the marks.
    private static func visibleText(_ inlineMarkdown: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let attributed = try? AttributedString(markdown: inlineMarkdown, options: options) else { return inlineMarkdown }
        return String(attributed.characters)
    }

    private static func parseCleaned(_ markdown: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var code: (language: String?, closer: String, lines: [String])?
        var inList = false
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        func flush() {
            if !paragraph.isEmpty { appendParagraph(paragraph.joined(separator: " "), to: &blocks); paragraph = [] }
            if !quote.isEmpty { blocks.append(quoteBlock(quote)); quote = [] }
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            index += 1
            if let open = code {
                if trimmed.hasPrefix(open.closer) {
                    blocks.append(contentsOf: codeBlocks(language: open.language, lines: open.lines))
                    code = nil
                } else {
                    code!.lines.append(line)
                }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush(); inList = false
                let language = trimmed.drop { $0 == "`" || $0 == "~" }.split(whereSeparator: \.isWhitespace).first.map(String.init)
                code = (language, String(trimmed.prefix(3)), [])
                continue
            }
            if trimmed.isEmpty { flush(); continue }
            if let heading = headingParts(trimmed) { flush(); inList = false; blocks.append(.heading(level: heading.level, text: inline(heading.text))); continue }
            if isRule(trimmed) { flush(); inList = false; blocks.append(.rule); continue }
            if isTableStart(trimmed, next: index < lines.count ? lines[index] : nil) {
                flush(); inList = false
                var group = [trimmed]
                while index < lines.count {
                    // A capture can leave blank lines between the rows of one table.
                    var peek = index
                    while peek < lines.count, lines[peek].trimmingCharacters(in: .whitespaces).isEmpty { peek += 1 }
                    guard peek < lines.count else { break }
                    let candidate = lines[peek].trimmingCharacters(in: .whitespaces)
                    guard candidate.hasPrefix("|") || (peek == index && candidate.contains("|")) else { break }
                    group.append(candidate)
                    index = peek + 1
                }
                blocks.append(contentsOf: tableBlocks(group))
                continue
            }
            if let item = listParts(line) {
                flush(); inList = true
                blocks.append(.listItem(marker: item.marker, text: inline(item.text), depth: item.depth))
                continue
            }
            if trimmed.hasPrefix(">") {
                if !paragraph.isEmpty { flush() }
                inList = false
                quote.append(String(trimmed.drop { $0 == ">" || $0 == " " }))
                continue
            }
            if !quote.isEmpty { flush() }
            // An indented line under a list item belongs to that item.
            if inList, paragraph.isEmpty, line.first == " " || line.first == "\t", case .listItem(let marker, let text, let depth)? = blocks.last {
                blocks[blocks.count - 1] = .listItem(marker: marker, text: text + " " + inline(trimmed), depth: depth)
                continue
            }
            inList = false
            paragraph.append(trimmed)
        }
        flush()
        // An unclosed fence still shows what was written.
        if let code { blocks.append(contentsOf: codeBlocks(language: code.language, lines: code.lines)) }
        return blocks
    }

    private static func appendParagraph(_ text: String, to blocks: inout [MarkdownBlock]) {
        // A line that is only an image is a figure.
        if text.hasPrefix("!["), text.hasSuffix(")"), let close = text.range(of: "]("), !text[close.upperBound...].dropLast().contains(")") {
            let alt = String(text[text.index(text.startIndex, offsetBy: 2)..<close.lowerBound])
            blocks.append(.image(alt: alt, url: String(text[close.upperBound...].dropLast())))
        } else {
            blocks.append(.paragraph(inline(text)))
        }
    }

    private static func quoteBlock(_ lines: [String]) -> MarkdownBlock {
        if let first = lines.first, first.hasPrefix("[!"), let close = first.firstIndex(of: "]") {
            let kind = first[first.index(first.startIndex, offsetBy: 2)..<close].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
            let title = first[first.index(after: close)...].trimmingCharacters(in: .whitespaces)
            return .callout(kind: kind, title: title.isEmpty ? nil : inline(title), text: inline(lines.dropFirst().joined(separator: " ")))
        }
        return .quote(inline(lines.joined(separator: " ")))
    }

    /// A "mermaid" fence is a diagram; one that holds prose or HTML instead (the wiki has
    /// those) is read as text.
    private static func codeBlocks(language: String?, lines: [String]) -> [MarkdownBlock] {
        let text = lines.joined(separator: "\n")
        guard language?.lowercased() == "mermaid" else { return [.code(language: language, text: text)] }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") { return parse(text) }
        return [.diagram(text)]
    }

    // MARK: Tables

    private static func isSeparatorRow(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.contains("-") && t.contains("|") && t.allSatisfy { "|-: \t+".contains($0) } && t.filter({ $0 == "-" }).count >= 3
    }

    private static func isTableStart(_ line: String, next: String?) -> Bool {
        if isSeparatorRow(line) { return true }
        if line.hasPrefix("|") { return true }
        guard line.contains("|"), let next else { return false }
        return isSeparatorRow(next)
    }

    private static func cells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|"), !text.hasSuffix("\\|") { text.removeLast() }
        var out: [String] = [], current = ""
        var escaped = false
        for ch in text {
            if escaped { current.append(ch == "|" ? "|" : "\\\(ch)"); escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if ch == "|" { out.append(current); current = "" } else { current.append(ch) }
        }
        out.append(current)
        return out.map { inline($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// Rows with their separator lines removed. A lone row is text, not a table; a stray
    /// separator (`|---|---|`) never shows.
    private static func tableBlocks(_ group: [String]) -> [MarkdownBlock] {
        let rows = group.filter { !isSeparatorRow($0) }.map(cells).filter { !$0.allSatisfy(\.isEmpty) }
        guard let header = rows.first else { return [] }
        if rows.count == 1, group.count == 1 { return [.paragraph(header.filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))] }
        let width = rows.map(\.count).max() ?? 0
        func padded(_ row: [String]) -> [String] { row + Array(repeating: "", count: width - row.count) }
        return [.table(header: padded(header), rows: rows.dropFirst().map(padded))]
    }

    /// `[[Page|label]]` and `[[Page]]` (wiki links) become links the app opens as articles,
    /// and bare `coreader://` and http(s) addresses become links; the rest of the inline
    /// Markdown is left for `AttributedString(markdown:)`.
    public static func inline(_ text: String) -> String {
        autolinked(MarkdownCleaner.wikiLinks(text))
    }

    /// The wiki pages a text links to (`[[Page|id]]` or `[label](/a/id)`), once each, in order:
    /// what a note can offer as "Open page" where its own text cannot be tapped.
    public struct PageLink: Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String
    }

    public static func pageLinks(in text: String) -> [PageLink] {
        let linked = MarkdownCleaner.wikiLinks(text)
        let ns = linked as NSString
        var seen = Set<String>(), found: [PageLink] = []
        for match in pageLink.matches(in: linked, range: NSRange(location: 0, length: ns.length)) {
            let label = ns.substring(with: match.range(at: 1)).replacingOccurrences(of: #"\"#, with: "", options: [], range: nil)
            guard case .article(let id, let title)? = LinkTarget.parse(ns.substring(with: match.range(at: 2))), seen.insert(id).inserted else { continue }
            found.append(PageLink(id: id, title: title ?? label))
        }
        return found
    }

    private static let pageLink = try! NSRegularExpression(pattern: #"\[((?:\\.|[^\]\\])*)\]\((/a/[^)]*)\)"#)

    private static let bareURL = try! NSRegularExpression(pattern: #"(?:coreader|https?)://[^\s<>"\[\]]+"#, options: [.caseInsensitive])
    private static let markdownLink = try! NSRegularExpression(pattern: #"\[(?:\\.|[^\]\\])*\]\([^)]*\)"#)

    /// A model answer often prints an address as plain text, and Markdown only links what is
    /// written as a link. Leaves alone what already is one (`[x](url)`, `<url>`), and code,
    /// except a code span that is nothing but one address: models put addresses in backticks.
    static func autolinked(_ text: String) -> String {
        let parts = text.split(separator: "`", omittingEmptySubsequences: false)
        var result = ""
        var previousWasLink = false
        for (index, part) in parts.enumerated() {
            // Odd parts sit between two backticks; an unclosed last one is not code.
            let isCode = index % 2 == 1 && index < parts.count - 1
            let link = isCode ? linkedCodeSpan(String(part)) : nil
            // A span that became a link takes both of its backticks with it.
            if index > 0, link == nil, !previousWasLink { result += "`" }
            result += link ?? (isCode ? String(part) : linkURLs(in: String(part)))
            previousWasLink = link != nil
        }
        return result
    }

    /// Autolinks a whole Markdown answer for a renderer that does not do it itself, leaving
    /// fenced code as written.
    public static func autolinkedMarkdown(_ markdown: String) -> String {
        var fenced = false
        return markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { fenced.toggle(); return String(line) }
            return fenced ? String(line) : autolinked(String(line))
        }.joined(separator: "\n")
    }

    private static let citation = try! NSRegularExpression(pattern: #"(\s*)\[\s*(S\d+(?:\s*[,;]\s*S\d+)*)\s*\]"#)
    private static let citedNumber = try! NSRegularExpression(pattern: #"S(\d+)"#)

    /// Turns the model's `[S7]` markers into small `[7]` links to the source they name, the
    /// same number the source card shows. A marker naming a source that is not listed cannot
    /// be checked, so it is dropped, with the space before it. A listed source with nothing to
    /// open keeps a plain `[7]`. Fenced and inline code is left as written.
    public static func citing(_ markdown: String, sources: [AskSource]) -> String {
        var fenced = false
        return markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { fenced.toggle(); return String(line) }
            if fenced { return String(line) }
            let parts = line.split(separator: "`", omittingEmptySubsequences: false)
            return parts.enumerated().map { index, part in
                index % 2 == 1 && index < parts.count - 1 ? String(part) : cited(String(part), sources)
            }.joined(separator: "`")
        }.joined(separator: "\n")
    }

    private static func cited(_ text: String, _ sources: [AskSource]) -> String {
        let ns = text as NSString
        var result = "", cursor = 0
        for match in citation.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            cursor = match.range.location + match.range.length
            let group = ns.substring(with: match.range(at: 2))
            let numbers = citedNumber.matches(in: group, range: NSRange(location: 0, length: (group as NSString).length))
                .compactMap { Int((group as NSString).substring(with: $0.range(at: 1))) }
            let known = numbers.compactMap { n in sources.first { $0.number == n } }
            guard !known.isEmpty else { continue }
            result += ns.substring(with: match.range(at: 1))
            result += known.map { source in
                guard let url = source.target.flatMap(address) else { return "\\[\(source.number!)\\]" }
                return "[\\[\(source.number!)\\]](\(destination(url)))"
            }.joined()
        }
        return result + ns.substring(from: cursor)
    }

    private static func address(_ target: LinkTarget) -> String {
        switch target {
        case .article(let id, let title): MarkdownCleaner.articleAddress(id: id, title: title)
        case .note(let id): "/notes/\(id)"
        case .book(let url), .web(let url), .mail(let url): url.absoluteString
        }
    }

    private static let wholeURL = try! NSRegularExpression(pattern: #"^(?:coreader|https?)://[^\s`]+$"#, options: [.caseInsensitive])

    /// `` `coreader://open?...` `` as a link, when the span holds one address and nothing else.
    private static func linkedCodeSpan(_ content: String) -> String? {
        let url = content.trimmingCharacters(in: .whitespaces)
        let whole = NSRange(location: 0, length: (url as NSString).length)
        guard wholeURL.firstMatch(in: url, range: whole) != nil, LinkTarget.parse(url) != nil else { return nil }
        return "[\(label(for: url))](\(destination(url)))"
    }

    private static func linkURLs(in text: String) -> String {
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        let existing = markdownLink.matches(in: text, range: whole).map(\.range)
        var result = "", cursor = 0
        for match in bareURL.matches(in: text, range: whole) {
            let range = match.range
            if range.location > 0, ["<", "["].contains(ns.substring(with: NSRange(location: range.location - 1, length: 1))) { continue }
            if existing.contains(where: { NSIntersectionRange($0, range).length > 0 }) { continue }
            var url = ns.substring(with: range)
            // Sentence punctuation and emphasis marks after an address are not part of it,
            // nor is a closing bracket it never opened.
            while let last = url.last {
                let unbalanced = last == ")" && url.filter { $0 == "(" }.count < url.filter { $0 == ")" }.count
                guard ".,;:!?'*_~".contains(last) || unbalanced else { break }
                url.removeLast()
            }
            guard let scheme = url.range(of: "://"), scheme.upperBound < url.endIndex else { continue }
            result += ns.substring(with: NSRange(location: cursor, length: range.location - cursor))
            result += "[\(label(for: url))](\(destination(url)))"
            cursor = range.location + (url as NSString).length
        }
        return result + ns.substring(from: cursor)
    }

    private static func label(for url: String) -> String {
        // A deep link is long and means nothing to read; say what it does.
        if url.lowercased().hasPrefix("coreader:") { return "Open in Coreader" }
        return url.reduce(into: "") { out, c in
            if "\\*_[]`~".contains(c) { out.append("\\") }
            out.append(c)
        }
    }

    private static func destination(_ url: String) -> String {
        url.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
            .replacingOccurrences(of: "[", with: "%5B").replacingOccurrences(of: "]", with: "%5D")
    }

    private static func headingParts(_ line: String) -> (level: Int, text: String)? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return (hashes, String(line.dropFirst(hashes)).trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ line: String) -> Bool {
        let chars = Set(line.filter { !$0.isWhitespace })
        return line.count >= 3 && chars.count == 1 && (chars.first == "-" || chars.first == "*" || chars.first == "_")
    }

    private static func listParts(_ line: String) -> (marker: String, text: String, depth: Int)? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let text = line.trimmingCharacters(in: .whitespaces)
        let depth = min(indent / 2, 4)
        for bullet in ["- ", "* ", "+ "] where text.hasPrefix(bullet) {
            let rest = String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            for (box, mark) in [("[ ] ", "\u{2610}"), ("[x] ", "\u{2611}"), ("[X] ", "\u{2611}")] where rest.hasPrefix(box) {
                return (mark, String(rest.dropFirst(4)), depth)
            }
            return ("\u{2022}", rest, depth)
        }
        let digits = text.prefix { $0.isASCII && $0.isNumber }
        if !digits.isEmpty, digits.count <= 3, let separator = text.dropFirst(digits.count).first, separator == "." || separator == ")",
           text.dropFirst(digits.count + 1).first == " " {
            return ("\(digits).", String(text.dropFirst(digits.count + 2)).trimmingCharacters(in: .whitespaces), depth)
        }
        return nil
    }
}
