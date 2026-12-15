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

    /// `[[Page|label]]` and `[[Page]]` (wiki links) become their visible text; the rest of the
    /// inline Markdown is left for `AttributedString(markdown:)`.
    public static func inline(_ text: String) -> String {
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
