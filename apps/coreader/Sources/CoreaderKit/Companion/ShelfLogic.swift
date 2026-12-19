import Foundation

/// What the phone's shelf shows: a status tab, a search and an order. Pure, so the rules
/// are tested without a screen.
public struct ShelfFilter: Sendable, Equatable {
    public enum Tab: String, Sendable, CaseIterable, Identifiable {
        case all, reading, toRead, read
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .all: "All"
            case .reading: "Reading"
            case .toRead: "To Read"
            case .read: "Read"
            }
        }
        public var status: ReadingStatus? {
            switch self {
            case .all: nil
            case .reading: .reading
            case .toRead: .toRead
            case .read: .read
            }
        }
    }

    public enum Sort: String, Sendable, CaseIterable, Identifiable {
        case recent, added, title, author, progress
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .recent: "Recently opened"
            case .added: "Recently added"
            case .title: "Title"
            case .author: "Author"
            case .progress: "Progress"
            }
        }
    }

    public var tab: Tab = .all
    public var query = ""
    public var sort: Sort = .recent

    public init(tab: Tab = .all, query: String = "", sort: Sort = .recent) {
        self.tab = tab
        self.query = query
        self.sort = sort
    }

    public var isFiltering: Bool { tab != .all || !query.trimmingCharacters(in: .whitespaces).isEmpty }

    public func apply(to books: [BookEntry]) -> [BookEntry] {
        let terms = Self.fold(query).split(whereSeparator: \.isWhitespace)
        let hits = books.filter { entry in
            let book = entry.book
            if let status = tab.status, book.status != status { return false }
            guard !terms.isEmpty else { return true }
            let haystack = Self.fold(([book.title, book.authorLine] + book.tags).joined(separator: " "))
            return terms.allSatisfy { haystack.contains($0) }
        }
        // Ties fall back to the title and then the id, so the order never flickers.
        return hits.sorted { l, r in
            let a = l.book, b = r.book
            let primary: ComparisonResult = switch sort {
            case .recent: Self.compare(a.lastOpenedAt ?? a.addedAt, b.lastOpenedAt ?? b.addedAt, descending: true)
            case .added: Self.compare(a.addedAt, b.addedAt, descending: true)
            case .title: a.title.localizedStandardCompare(b.title)
            case .author: a.authorLine.localizedStandardCompare(b.authorLine)
            case .progress: Self.compare(a.progress, b.progress, descending: true)
            }
            if primary != .orderedSame { return primary == .orderedAscending }
            let byTitle = a.title.localizedStandardCompare(b.title)
            return byTitle != .orderedSame ? byTitle == .orderedAscending : a.id < b.id
        }
    }

    private static func compare<T: Comparable>(_ l: T, _ r: T, descending: Bool) -> ComparisonResult {
        if l == r { return .orderedSame }
        return (l < r) != descending ? .orderedAscending : .orderedDescending
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

/// The one line of progress under a title.
public enum ProgressText {
    public static func percent(_ progress: Double) -> Int {
        Int((Book.clampedFraction(progress) * 100).rounded())
    }

    /// "Not started", "42%", "42% · p. 130" or "Finished". Short enough for a phone shelf card.
    public static func line(for book: Book) -> String {
        if book.status == .read { return "Finished" }
        if book.progress <= 0, book.location == nil { return "Not started" }
        let percent = "\(percent(book.progress))%"
        if book.format == .pdf, let page = book.location?.page, let count = book.pageCount, count > 0 {
            return "\(percent) · p. \(min(page + 1, count))"
        }
        return percent
    }
}

/// The colour of a book's stand-in cover. It comes from the book's id with a fixed hash
/// (Swift's `hashValue` is reseeded on every launch and would recolour the book each time).
public enum CoverHue {
    /// 0..<1, the same for the same id on every launch and every screen.
    public static func value(for id: String) -> Double {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in id.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return Double(hash % 360) / 360
    }
}
