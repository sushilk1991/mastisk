import Foundation

/// Mastisk text is not clean Markdown: article summaries are HTML (`<em>...</em>`), notes are
/// captured pages with front matter and comments, and bodies carry `<span class="link">`
/// markup. The phone shows no raw markup, so this turns all of that into plain Markdown (or
/// nothing) before `MarkdownBlocks` draws it. Fenced code and `inline code` are left alone.
public enum MarkdownCleaner {
    public static func clean(_ text: String) -> String {
        let lines = withoutFrontMatter(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        var result: [String] = []
        var prose: [String] = []
        var fence: String?
        func flushProse() {
            guard !prose.isEmpty else { return }
            result.append(cleanedProse(prose.joined(separator: "\n")))
            prose = []
        }
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                result.append(line)
                if trimmed.hasPrefix(open) { fence = nil }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushProse()
                fence = String(trimmed.prefix(3))
                result.append(line)
            } else {
                prose.append(line)
            }
        }
        flushProse()
        return result.joined(separator: "\n")
    }

    // MARK: Front matter

    /// A leading `---` ... `---` block of `key: value` lines is metadata, not text. A `---`
    /// that opens a document and is not closed by one (or has prose inside) is a rule.
    static func withoutFrontMatter(_ text: String) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.first?.hasPrefix("\u{FEFF}") == true { lines[0].removeFirst() }
        while let first = lines.first, first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lines.removeFirst() }
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let close = lines.dropFirst().prefix(80).firstIndex(where: { ["---", "..."].contains($0.trimmingCharacters(in: .whitespaces)) })
        else { return lines }
        let inside = lines[1..<close]
        let isMetadata = inside.allSatisfy { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.isEmpty || t.hasPrefix("#") || line.first == " " || line.first == "\t" || t.hasPrefix("- ")
                || t.range(of: #"^[A-Za-z_][\w .-]*:(\s|$)"#, options: .regularExpression) != nil
        }
        return isMetadata ? Array(lines[(close + 1)...]) : lines
    }

    // MARK: Prose

    private static let comment = try! NSRegularExpression(pattern: #"<!--.*?(?:-->|\z)"#, options: [.dotMatchesLineSeparators])
    private static let script = try! NSRegularExpression(pattern: #"<(script|style)\b[^>]*>.*?</\1\s*>"#, options: [.dotMatchesLineSeparators, .caseInsensitive])
    private static let codeSpan = try! NSRegularExpression(pattern: #"`[^`\n]+`"#)

    private static func cleanedProse(_ text: String) -> String {
        var out = replacing(comment, in: text, with: "")
        // HTML code holds literal text: `&lt;x&gt;` there is `<x>`. Made a code span first, so
        // the tag clean-up below leaves it alone.
        out = replacingEach(htmlCode, in: out, groups: true) { groups in
            let inner = decoded(groups[0])
            return inner.contains("`") ? "`` \(inner) ``" : "`\(inner)`"
        }
        // Inline code is kept as written: `<slug>` is text there, not a tag.
        var spans: [String] = []
        out = replacingEach(codeSpan, in: out) { span in
            spans.append(span)
            return "\u{E000}\(spans.count - 1)\u{E001}"
        }
        out = replacing(script, in: out, with: "")
        out = htmlToMarkdown(out)
        out = wikiLinks(out)
        for (index, span) in spans.enumerated() { out = out.replacingOccurrences(of: "\u{E000}\(index)\u{E001}", with: span) }
        return out
    }

    private static let tagPatterns: [(NSRegularExpression, String)] = {
        func rx(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) }
        return [
            (rx(#"<a\s[^>]*?href\s*=\s*["']([^"']*)["'][^>]*>(.*?)</a\s*>"#), "[$2]($1)"),
            // The wiki's own link markup: `<span class="link" data-target="id">label</span>`.
            (rx(#"<span\s[^>]*?data-target\s*=\s*["']([^"']*)["'][^>]*>(.*?)</span\s*>"#), "[[$2|$1]]"),
            (rx(#"<img\s[^>]*?src\s*=\s*["']([^"']*)["'][^>]*?alt\s*=\s*["']([^"']*)["'][^>]*>"#), "\n\n![$2]($1)\n\n"),
            (rx(#"<img\s[^>]*?alt\s*=\s*["']([^"']*)["'][^>]*?src\s*=\s*["']([^"']*)["'][^>]*>"#), "\n\n![$1]($2)\n\n"),
            (rx(#"<img\s[^>]*?src\s*=\s*["']([^"']*)["'][^>]*>"#), "\n\n![]($1)\n\n"),
            (rx(#"<h([1-6])\b[^>]*>"#), "\n\n\u{E002}$1 "),
            (rx(#"</h[1-6]\s*>"#), "\n\n"),
            (rx(#"<(?:strong|b)\b[^>]*>"#), "**"), (rx(#"</(?:strong|b)\s*>"#), "**"),
            (rx(#"<(?:em|i)\b[^>]*>"#), "*"), (rx(#"</(?:em|i)\s*>"#), "*"),
            (rx(#"<br\s*/?>"#), "\n"),
            (rx(#"<hr\s*/?>"#), "\n\n---\n\n"),
            (rx(#"<li\b[^>]*>"#), "\n- "),
            (rx(#"</?(?:ul|ol|dl)\b[^>]*>"#), "\n"),
            (rx(#"<blockquote\b[^>]*>"#), "\n\n> "), (rx(#"</blockquote\s*>"#), "\n\n"),
            (rx(#"</?(?:p|div|section|article|pre|details|summary|figure|figcaption|table|thead|tbody|caption)\b[^>]*>"#), "\n\n"),
            (rx(#"<tr\b[^>]*>"#), "\n|"), (rx(#"</t[dh]\s*>"#), "|"),
            // What is left: any other tag, never an `<https://...>` autolink or `a < b`.
            (rx(#"</?[A-Za-z][A-Za-z0-9-]*(?:\s[^<>]*)?/?>"#), ""),
        ]
    }()

    private static let htmlCode = try! NSRegularExpression(pattern: #"<code\b[^>]*>(.*?)</code\s*>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])

    private static func decoded(_ text: String) -> String {
        var result = text
        for (entity, plain) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] { result = result.replacingOccurrences(of: entity, with: plain) }
        return result
    }

    private static func htmlToMarkdown(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var out = text
        for (pattern, template) in tagPatterns { out = replacing(pattern, in: out, with: template) }
        // Heading markers become `###`.
        for level in 1...6 { out = out.replacingOccurrences(of: "\u{E002}\(level) ", with: String(repeating: "#", count: level) + " ") }
        return out
    }

    private static let wiki = try! NSRegularExpression(pattern: #"\[\[([^\]\|\n]+)(?:\|([^\]\n]+))?\]\]"#)

    /// `[[label|article-id]]` and `[[Page]]` as Markdown links to `/a/<id>`, which the app
    /// opens as an article. The label rides along as `?title=` when the id alone would not
    /// read as it, so the page has its name before it has loaded.
    static func wikiLinks(_ text: String) -> String {
        guard text.contains("[[") else { return text }
        return replacingEach(wiki, in: text, groups: true) { groups in
            let first = groups[0].trimmingCharacters(in: .whitespaces)
            let second = groups.count > 1 ? groups[1].trimmingCharacters(in: .whitespaces) : ""
            let (label, id) = wikiTarget(first, second)
            guard !label.isEmpty, !id.isEmpty else { return label }
            let escaped = label.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
            return "[\(escaped)](\(articleAddress(id: id, title: label)))"
        }
    }

    /// The label and page id of `[[first|second]]`. Mastisk writes `[[label|id]]`; a few pages
    /// have `[[id|Label]]`, told apart by which side is a slug. `[[Page]]` is its own label,
    /// and its slug is the id.
    static func wikiTarget(_ first: String, _ second: String) -> (label: String, id: String) {
        if second.isEmpty { return (HumanText.title(fromID: first), slug(first)) }
        if isSlug(first), !isSlug(second) { return (second, first) }
        return (HumanText.title(fromID: first), second)
    }

    private static func isSlug(_ text: String) -> Bool {
        text.range(of: #"^[a-z0-9][a-z0-9_-]*$"#, options: .regularExpression) != nil
    }

    /// `/a/<id>`, with `?title=` unless the id already reads as the title.
    public static func articleAddress(id: String, title: String?) -> String {
        let path = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)?.replacingOccurrences(of: "/", with: "%2F") ?? id
        guard let title, !title.isEmpty, title != HumanText.title(fromID: id) else { return "/a/" + path }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+#=()")
        return "/a/" + path + "?title=" + (title.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
    }

    public static func slug(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        var out = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) { out.unicodeScalars.append(scalar) } else if !out.hasSuffix("-") { out += "-" }
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    // MARK: Regex helpers

    private static func replacing(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
    }

    private static func replacingEach(_ regex: NSRegularExpression, in text: String, _ transform: (String) -> String) -> String {
        replacingEach(regex, in: text, groups: false) { transform($0[0]) }
    }

    /// `groups`: the transform gets the capture groups (empty string for one that did not
    /// take part); otherwise it gets the whole match.
    private static func replacingEach(_ regex: NSRegularExpression, in text: String, groups: Bool, _ transform: ([String]) -> String) -> String {
        let ns = text as NSString
        var result = "", cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            if groups {
                result += transform((1..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : ns.substring(with: match.range(at: $0)) })
            } else {
                result += transform([ns.substring(with: match.range)])
            }
            cursor = match.range.location + match.range.length
        }
        return result + ns.substring(from: cursor)
    }
}
