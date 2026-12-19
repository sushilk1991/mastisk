import Foundation

/// Mastisk article bodies are Markdown. SwiftUI's `Text` only does inline styling, so the
/// phone splits a body into blocks and draws each one; this is the splitting.
public enum MarkdownBlock: Sendable, Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    /// `marker` is "•" or the number as written ("3.").
    case listItem(marker: String, text: String)
    case quote(String)
    case code(String)
    case rule
}

public enum MarkdownBlocks {
    public static func parse(_ markdown: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var code: [String]?

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(inline(paragraph.joined(separator: " ")))); paragraph = [] }
            if !quote.isEmpty { blocks.append(.quote(inline(quote.joined(separator: " ")))); quote = [] }
        }

        for raw in markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if code != nil {
                if trimmed.hasPrefix("```") {
                    blocks.append(.code(code!.joined(separator: "\n")))
                    code = nil
                } else {
                    code!.append(line)
                }
                continue
            }
            if trimmed.hasPrefix("```") { flush(); code = []; continue }
            if trimmed.isEmpty { flush(); continue }
            if let heading = headingParts(trimmed) { flush(); blocks.append(.heading(level: heading.level, text: inline(heading.text))); continue }
            if isRule(trimmed) { flush(); blocks.append(.rule); continue }
            if let item = listParts(trimmed) { flush(); blocks.append(.listItem(marker: item.marker, text: inline(item.text))); continue }
            if trimmed.hasPrefix(">") {
                if !paragraph.isEmpty { flush() }
                quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
                continue
            }
            if !quote.isEmpty { flush() }
            paragraph.append(trimmed)
        }
        flush()
        // An unclosed fence still shows what was written.
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }
        return blocks
    }

    /// `[[Page|label]]` and `[[Page]]` (wiki links) become their visible text, and bare
    /// `coreader://` and http(s) addresses become links; the rest of the inline Markdown is
    /// left for `AttributedString(markdown:)`.
    public static func inline(_ text: String) -> String {
        autolinked(unwikied(text))
    }

    private static func unwikied(_ text: String) -> String {
        var result = ""
        var rest = Substring(text)
        while let open = rest.range(of: "[[") {
            result += rest[..<open.lowerBound]
            let after = rest[open.upperBound...]
            guard let close = after.range(of: "]]") else {
                result += rest[open.lowerBound...]
                return result
            }
            let inner = after[..<close.lowerBound]
            result += inner.split(separator: "|", maxSplits: 1).last.map(String.init) ?? ""
            rest = after[close.upperBound...]
        }
        return result + rest
    }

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
        case .article(let id): "/a/" + (id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)?.replacingOccurrences(of: "/", with: "%2F") ?? id)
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

    private static func listParts(_ line: String) -> (marker: String, text: String)? {
        for bullet in ["- ", "* ", "+ "] where line.hasPrefix(bullet) {
            return ("•", String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces))
        }
        let digits = line.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3, line.dropFirst(digits.count).hasPrefix(". ") {
            return ("\(digits).", String(line.dropFirst(digits.count + 2)).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }
}
