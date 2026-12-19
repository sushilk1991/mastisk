import Foundation

public enum AnnotationKind: String, Codable, Sendable {
    /// Marked passage, optionally with a note.
    case highlight
    /// Free-standing note attached to a place in the book.
    case note
    /// Image saved from the book: a region snip or a right-clicked figure.
    case image
}

public enum HighlightColor: String, Codable, Sendable, CaseIterable {
    case yellow, green, blue, pink, purple
}

/// One entry in a book's `notes.md`. The Markdown file is the only stored copy;
/// this struct is what the file parses to and is written from.
public struct Annotation: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var kind: AnnotationKind
    /// The quoted passage (highlight) or a caption (image). Empty for a bare note.
    public var quote: String
    /// The reader's own words, Markdown.
    public var note: String
    public var color: HighlightColor
    public var locator: Locator
    /// Chapter or section title at the annotation, for grouping in the Markdown.
    public var chapter: String?
    /// File name inside the book's `assets/` folder, for images.
    public var asset: String?
    public var tags: [String]
    public var createdAt: Date
    /// When the annotation was last changed by Coreader (`NotesStore` stamps it). Nil in
    /// files written before this field existed and by older apps; read it as `createdAt`
    /// through `modifiedAt`. Sync uses it to decide whose edit wins.
    public var updatedAt: Date?
    /// `contentHash` of this annotation's earlier versions, oldest first, at most
    /// `lineageLimit`. `NotesStore` appends the hash of what was in the file before each
    /// change. Sync reads it to tell "this one descends from that one" (take the newer,
    /// no conflict) from "both changed" (keep both), without trusting clocks. Empty in
    /// files written before this field existed and by older apps.
    public var lineage: [String]

    public static let lineageLimit = 12

    public init(
        id: String = Annotation.newID(),
        kind: AnnotationKind,
        quote: String = "",
        note: String = "",
        color: HighlightColor = .yellow,
        locator: Locator,
        chapter: String? = nil,
        asset: String? = nil,
        tags: [String] = [],
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        lineage: [String] = []
    ) {
        self.id = id
        self.kind = kind
        self.quote = quote
        self.note = note
        self.color = color
        self.locator = locator
        self.chapter = chapter
        self.asset = asset
        self.tags = tags
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lineage = lineage
    }

    /// `lineage` is absent from older files and from other tools' JSON.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(AnnotationKind.self, forKey: .kind)
        quote = try c.decode(String.self, forKey: .quote)
        note = try c.decode(String.self, forKey: .note)
        color = try c.decode(HighlightColor.self, forKey: .color)
        locator = try c.decode(Locator.self, forKey: .locator)
        chapter = try c.decodeIfPresent(String.self, forKey: .chapter)
        asset = try c.decodeIfPresent(String.self, forKey: .asset)
        tags = try c.decode([String].self, forKey: .tags)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        lineage = try c.decodeIfPresent([String].self, forKey: .lineage) ?? []
    }

    /// First 10 hex digits of SHA-256 over everything a person can change: kind, quote,
    /// note, color, tags, chapter, asset and locator. Not the id, the times or `lineage`.
    /// Computed from an annotation as parsed from the file, so hashes made on different
    /// devices agree.
    public var contentHash: String {
        struct Content: Encodable {
            var kind: AnnotationKind, quote: String, note: String, color: HighlightColor
            var tags: [String], chapter: String?, asset: String?, locator: Locator
        }
        let content = Content(kind: kind, quote: quote, note: note, color: color, tags: tags, chapter: chapter, asset: asset, locator: locator)
        // Sorted keys: the same content always encodes to the same bytes.
        let data = (try? LibraryJSON.encoder(pretty: false).encode(content)) ?? Data()
        return String(SHA256.hex(of: data).prefix(10))
    }

    /// Records `earlier` as an ancestor of this annotation, unless it has the same
    /// content (nothing was changed) or is already the newest entry.
    public mutating func recordAncestor(_ earlier: Annotation) {
        let hash = earlier.contentHash
        lineage = earlier.lineage
        guard hash != contentHash, lineage.last != hash else { return }
        lineage.append(hash)
        trimLineage()
    }

    mutating func trimLineage() {
        if lineage.count > Self.lineageLimit { lineage.removeFirst(lineage.count - Self.lineageLimit) }
    }

    /// The last time this annotation is known to have changed.
    public var modifiedAt: Date { updatedAt ?? createdAt }

    /// Short, URL-safe id: annotations are referenced in deep links and Markdown.
    public static func newID() -> String {
        String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12))
    }
}

/// Deep links the app registers: `coreader://open?book=<id>&a=<annotationID>` and friends.
/// They appear in notes, agent answers and the CLI so any Markdown viewer can jump back
/// to the exact place in the book.
public enum DeepLink: Sendable, Equatable {
    case book(id: String)
    case annotation(bookID: String, annotationID: String)
    case location(bookID: String, locator: Locator)

    public static let scheme = "coreader"

    public var bookID: String {
        switch self {
        case .book(let id), .annotation(let id, _), .location(let id, _): id
        }
    }

    public var url: URL {
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = "open"
        switch self {
        case .book(let id):
            c.queryItems = [.init(name: "book", value: id)]
        case .annotation(let bookID, let annotationID):
            c.queryItems = [.init(name: "book", value: bookID), .init(name: "a", value: annotationID)]
        case .location(let bookID, let locator):
            var items = [URLQueryItem(name: "book", value: bookID)]
            if let cfi = locator.cfi { items.append(.init(name: "cfi", value: cfi)) }
            // Pages are one-based in links because people and agents read them.
            if let page = locator.page { items.append(.init(name: "page", value: String(page + 1))) }
            if locator.cfi == nil, locator.page == nil {
                items.append(.init(name: "at", value: String(format: "%.4f", locator.fraction)))
            }
            c.queryItems = items
        }
        return c.url!
    }

    public init?(url: URL) {
        guard url.scheme == Self.scheme,
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let q = Dictionary((c.queryItems ?? []).compactMap { i in i.value.map { (i.name, $0) } }, uniquingKeysWith: { a, _ in a })
        guard let book = q["book"], !book.isEmpty else { return nil }
        if let a = q["a"] { self = .annotation(bookID: book, annotationID: a); return }
        if let cfi = q["cfi"] { self = .location(bookID: book, locator: Locator(cfi: cfi)); return }
        if let p = q["page"], let n = Int(p), n >= 1 { self = .location(bookID: book, locator: Locator(page: n - 1)); return }
        // NaN and infinity parse as Double and would trap later when turned into a page.
        if let at = q["at"], let f = Double(at), f.isFinite { self = .location(bookID: book, locator: Locator(fraction: min(max(f, 0), 1))); return }
        self = .book(id: book)
    }
}
