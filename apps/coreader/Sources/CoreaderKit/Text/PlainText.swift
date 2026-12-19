import Foundation

/// Descriptions arrive as HTML from Apple Books and from EPUB metadata, or as plain text
/// that already had its tags stripped. Both read right after `PlainText.from`.
public enum PlainText {
    /// Plain text with paragraphs separated by one blank line. Entities are decoded, block
    /// tags and `<br>` become line breaks, other tags are dropped and runs of whitespace
    /// collapse. Text without tags keeps its own line breaks, so running it again is harmless.
    public static func from(_ source: String) -> String {
        var text = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if text.contains(#/<[A-Za-z!/]/#) {
            text = text.replacing(#/<!--.*?-->/#.dotMatchesNewlines(), with: "")
            text = text.replacing(#/<(script|style)\b.*?</\1\s*>/#.dotMatchesNewlines().ignoresCase(), with: "")
            // In HTML a line break in the source is a space; only tags make breaks.
            text = text.replacing(#/\s+/#, with: " ")
            text = text.replacing(#/<br\b[^>]*>/#.ignoresCase(), with: "\n")
            text = text.replacing(#/</li\s*>/#.ignoresCase(), with: "\n")
            text = text.replacing(#/</?(?:p|div|h[1-6]|ul|ol|blockquote|section|article|header|footer|table|tr|pre|figure|hr)\b[^>]*>/#.ignoresCase(), with: "\n\n")
            text = text.replacing(#/<[A-Za-z!\/][^>]*>/#, with: "")
        }
        text = decodeEntities(text)

        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.replacing(#/[ \t\u{00A0}]+/#, with: " ").trimmingCharacters(in: .whitespaces)
        }
        // At most one blank line between paragraphs.
        lines = lines.enumerated().filter { $0.offset == 0 || !$0.element.isEmpty || !lines[$0.offset - 1].isEmpty }.map(\.element)
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `&amp;`, `&#8212;` and `&#x2014;`. Anything unrecognised stays as written.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var rest = text[...]
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            let tail = rest[rest.index(after: amp)...]
            if let semicolon = tail.prefix(12).firstIndex(of: ";"), let decoded = decode(String(tail[..<semicolon])) {
                result += decoded
                rest = tail[tail.index(after: semicolon)...]
            } else {
                result += "&"
                rest = tail
            }
        }
        return result + rest
    }

    private static func decode(_ name: String) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let hex = digits.first == "x" || digits.first == "X"
            guard let code = UInt32(hex ? digits.dropFirst() : digits, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code) else { return nil }
            return String(Character(scalar))
        }
        return named[name]
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "sbquo": "‚", "bdquo": "„", "laquo": "«", "raquo": "»", "bull": "•", "middot": "·", "dagger": "†",
        "copy": "©", "reg": "®", "trade": "™", "deg": "°", "plusmn": "±", "times": "×", "divide": "÷",
        "sect": "§", "para": "¶", "cent": "¢", "pound": "£", "euro": "€", "yen": "¥", "frac12": "½",
        "eacute": "é", "egrave": "è", "ecirc": "ê", "euml": "ë", "aacute": "á", "agrave": "à", "acirc": "â",
        "auml": "ä", "aring": "å", "atilde": "ã", "ccedil": "ç", "iacute": "í", "icirc": "î", "iuml": "ï",
        "ntilde": "ñ", "oacute": "ó", "ocirc": "ô", "ouml": "ö", "oslash": "ø", "uacute": "ú", "ucirc": "û",
        "uuml": "ü", "szlig": "ß", "Eacute": "É", "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü", "Aacute": "Á",
    ]
}

/// A title of the form "Title: Subtitle", split so the subtitle can sit on its own line.
public struct BookTitle: Sendable, Equatable {
    public let title: String
    public let subtitle: String?

    public init(_ full: String) {
        if let colon = full.range(of: ": "), colon.lowerBound > full.startIndex {
            let head = full[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)
            let tail = full[colon.upperBound...].trimmingCharacters(in: .whitespaces)
            if !head.isEmpty, !tail.isEmpty {
                title = head
                subtitle = tail
                return
            }
        }
        title = full
        subtitle = nil
    }

    /// Publisher descriptions often open with the subtitle, which the header already shows.
    public func droppingSubtitle(_ description: String) -> String {
        guard let subtitle, description.range(of: subtitle, options: [.anchored, .caseInsensitive]) != nil else { return description }
        let rest = description.dropFirst(subtitle.count).drop { $0.isWhitespace || $0.isPunctuation }
        return rest.isEmpty ? description : String(rest)
    }
}
