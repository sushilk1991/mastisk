import Foundation

/// A note's file split for editing: the front matter Mastisk keeps (and refuses to see
/// changed) and the Markdown body a person edits. Same rules as the web editor's
/// `splitFrontmatter` and `joinFrontmatterAndBody`.
public struct NoteFile: Sendable, Equatable {
    public var frontMatter: String
    public var body: String

    public init(_ content: String) {
        guard content.hasPrefix("---\n"),
              let close = content.range(of: #"(?m)^---[ \t]*\r?$"#, options: .regularExpression, range: content.index(content.startIndex, offsetBy: 4)..<content.endIndex)
        else { frontMatter = ""; body = content; return }
        var end = close.upperBound
        for _ in 0..<2 where end < content.endIndex && content[end] == "\n" { end = content.index(after: end) }
        frontMatter = String(content[..<end])
        body = String(content[end...])
    }

    /// The file to send back for an edited `body`.
    public func joined(withBody edited: String) -> String {
        if frontMatter.isEmpty || edited.isEmpty { return frontMatter + edited }
        if frontMatter.hasSuffix("\n\n") { return frontMatter + edited }
        if frontMatter.hasSuffix("\n") { return frontMatter + "\n" + edited }
        return frontMatter + "\n\n" + edited
    }
}
