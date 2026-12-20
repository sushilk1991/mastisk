import Foundation

/// Text from Mastisk that arrives as HTML or with search markers, turned into what a phone
/// screen shows. Untrusted: nothing here is rendered as markup.
public enum HubText {
    /// Tags removed, block ends as line breaks, the common entities decoded.
    public static func plain(html: String?) -> String {
        guard var text = html, !text.isEmpty else { return "" }
        text = text.replacingOccurrences(of: #"</(p|li|h[1-6]|div|blockquote)>|<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        let entities = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&#x27;": "'", "&nbsp;": " ", "&rsquo;": "\u{2019}", "&lsquo;": "\u{2018}"]
        for (entity, value) in entities { text = text.replacingOccurrences(of: entity, with: value) }
        let paragraphs = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return paragraphs.joined(separator: "\n\n")
    }

    /// A search snippet as runs: `isMatch` is true for the text Mastisk wrapped in
    /// STX (U+0002) and ETX (U+0003).
    public static func runs(marked snippet: String?) -> [(text: String, isMatch: Bool)] {
        // Summaries are stored as HTML, so a snippet can carry tags next to the markers.
        guard let snippet = snippet?.replacingOccurrences(of: #"</?[a-zA-Z][^>]*>"#, with: "", options: .regularExpression), !snippet.isEmpty else { return [] }
        var runs: [(String, Bool)] = []
        var current = ""
        var inMatch = false
        for character in snippet {
            if character == "\u{2}" || character == "\u{3}" {
                if !current.isEmpty { runs.append((current, inMatch)) }
                current = ""
                inMatch = character == "\u{2}"
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { runs.append((current, inMatch)) }
        return runs
    }

    /// "2h 25m" or "45 min" from seconds.
    public static func duration(seconds: Int?) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        let minutes = (seconds + 30) / 60
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(max(minutes, 1)) min"
    }
}
