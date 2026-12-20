import Foundation

/// What a person reading an article or note should see. Wiki text keeps engineering residue
/// from where it was captured: commit hashes, files on the Mac that hosts Mastisk, metadata
/// lines. The phone hides it when drawing; the page on the server is not changed.
public enum HumanText {
    /// `markdown` without commit hashes, local file paths and metadata lines. Fenced code is
    /// left as written: it is the content there.
    public static func body(_ markdown: String) -> String {
        var fenced = false
        var kept: [String] = []
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { fenced.toggle(); kept.append(line); continue }
            if fenced { kept.append(line); continue }
            if matches(metadataLine, trimmed) { continue }
            kept.append(tidied(line))
        }
        return kept.joined(separator: "\n")
    }

    /// An article id or slug as words: `note-000043-verifier-gap-economics-` is
    /// "Verifier gap economics". Anything that is not a lowercase slug is returned as it is.
    public static func title(fromID id: String) -> String {
        guard id.contains(where: { "-_".contains($0) }), !id.contains(" "), id == id.lowercased() else { return id }
        var rest = id
        if let prefix = rest.range(of: #"^note-\d+-?"#, options: .regularExpression) { rest.removeSubrange(prefix) }
        let words = rest.split(whereSeparator: { "-_".contains($0) }).joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    // MARK: Patterns

    private static func rx(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }

    private static let metadataLine = rx(#"^(?:[-*]\s*)?\**(?:confidence|vault_path|updated_by|source_note_id|curated_at|created_at|updated_at|slug)\**\s*:"#)
    /// Hex of 7 to 40 characters with a digit and a letter in it, so words and plain numbers pass.
    private static let hash = #"(?<![\w/.\-])(?=[0-9a-f]*\d)(?=[0-9a-f]*[a-f])[0-9a-f]{7,40}(?![\w/\-])"#
    private static let hashSpan = rx("`\(hash)`")
    private static let barehash = rx(hash)
    private static let openingCommit = rx(#"^(\W*)commit\s+(?=\#(hash))"#)
    private static let pathStart = #"(?:/Users/|/home/|~/Library/|(?:entities|concepts|sources|synthesis|inbox)/[\w.\-/ ]*?\.md\b)"#
    /// A path in backticks may hold spaces ("Mobile Documents"); a bare one ends at the first.
    private static let localPath = rx(#"`(?<![\w:/])\#(pathStart)[^`\n]*`|(?<![\w:/])\#(pathStart)[^\s`)\]]*"#)
    private static let emptyBrackets = rx(#"\(\s*(?:commit|sha|hash|revision)?\s*\)|\[\s*\]"#)

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func replacing(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    private static func tidied(_ line: String) -> String {
        var out = line
        out = replacing(openingCommit, in: out, with: "$1A commit ")
        out = replacing(hashSpan, in: out, with: "")
        out = replacing(barehash, in: out, with: "")
        out = replacing(localPath, in: out, with: "a local file")
        guard out != line else { return line }
        out = replacing(emptyBrackets, in: out, with: "")
        out = out.replacingOccurrences(of: #" {2,}"#, with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: #" +([.,;:)])"#, with: "$1", options: .regularExpression)
        return out
    }
}
