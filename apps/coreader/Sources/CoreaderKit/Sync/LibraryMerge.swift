import Foundation

/// Merges for the JSON files, same contract as `NotesMerge`: deterministic, idempotent,
/// and `merge(a, b)` equals `merge(b, a)` apart from list order.

/// `book.json`.
public enum BookMerge {
    /// The side opened more recently decides where the reader is (location, progress,
    /// status, dates). Reading time only grows, so it takes the larger; tags are a union.
    /// A rating is the newer side's unless that side has none. `id`, `fileName` and
    /// `contentHash` identify the file on disk and are never dropped.
    public static func merge(current: Book, other: Book) -> Book {
        let otherIsNewer = isNewer(other, than: current)
        let (newer, older) = otherIsNewer ? (other, current) : (current, other)

        var merged = newer
        merged.id = current.id
        merged.fileName = current.fileName
        merged.contentHash = current.contentHash ?? other.contentHash
        merged.secondsRead = max(current.secondsRead, other.secondsRead)
        merged.tags = MergeOrder.union(current.tags, other.tags)
        merged.addedAt = min(current.addedAt, other.addedAt)
        merged.rating = newer.rating ?? older.rating
        merged.location = newer.location ?? older.location
        // Descriptive metadata: the newer side's, but never blank where the other knows.
        merged.summary = newer.summary ?? older.summary
        merged.publisher = newer.publisher ?? older.publisher
        merged.year = newer.year ?? older.year
        merged.language = newer.language ?? older.language
        merged.pageCount = newer.pageCount ?? older.pageCount
        merged.sourceURL = newer.sourceURL ?? older.sourceURL
        merged.doi = newer.doi ?? older.doi
        merged.arxivID = newer.arxivID ?? older.arxivID
        if newer.coverFile == nil, let cover = older.coverFile {
            merged.coverFile = cover
            merged.coverIsGenerated = older.coverIsGenerated
            merged.coverVariant = older.coverVariant
        }
        return merged
    }

    /// Later `lastOpenedAt` wins (never opened is oldest). A tie goes to the side further
    /// along (progress, then status, then a finish date), then to the larger encoding, so
    /// the answer never depends on which side is `current`. The fields the merge itself
    /// rewrites are blanked in that encoding: a merged book has to keep beating the side
    /// it already beat, and its time, tags and filled-in details differ from both.
    private static func isNewer(_ a: Book, than b: Book) -> Bool {
        let (x, y) = (a.lastOpenedAt ?? .distantPast, b.lastOpenedAt ?? .distantPast)
        if x != y { return x > y }
        func progress(_ book: Book) -> (Double, Int, Int) {
            (book.progress, ReadingStatus.allCases.firstIndex(of: book.status) ?? 0, book.finishedAt == nil ? 0 : 1)
        }
        if progress(a) != progress(b) { return progress(a) > progress(b) }
        func key(_ book: Book) -> String {
            var book = book
            book.secondsRead = 0
            book.tags = []
            book.rating = nil
            book.addedAt = Date(timeIntervalSince1970: 0)
            book.contentHash = nil
            (book.summary, book.publisher, book.year, book.language) = (nil, nil, nil, nil)
            (book.pageCount, book.sourceURL, book.doi, book.arxivID) = (nil, nil, nil, nil)
            (book.coverFile, book.coverIsGenerated, book.coverVariant) = (nil, false, nil)
            return (try? LibraryJSON.encoder(pretty: false).encode(book)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        return key(a) > key(b)
    }
}

/// `reading-log.json`.
public enum ReadingLogMerge {
    /// Per day: the larger `seconds` and the union of `books`. Two devices that read the
    /// same day offline each hold a total that includes the synced part, so adding them
    /// would count that part twice; the larger one undercounts at worst.
    public static func merge(current: ReadingLog, other: ReadingLog) -> ReadingLog {
        var merged = current
        for (key, theirs) in other.days {
            guard var mine = merged.days[key] else {
                merged.days[key] = theirs
                continue
            }
            mine.seconds = max(mine.seconds, theirs.seconds)
            mine.books = MergeOrder.union(mine.books, theirs.books)
            merged.days[key] = mine
        }
        return merged
    }
}

/// `review.json`.
public enum ReviewMerge {
    /// Per card, the state left by the later review: its interval, ease and due date
    /// belong together (SM-2 state depends on the whole history), so fields are not mixed.
    /// A tie falls back to more reviews, then the larger values.
    public static func merge(current: ReviewState, other: ReviewState) -> ReviewState {
        var merged = current
        for (id, theirs) in other.items {
            guard let mine = merged.items[id] else {
                merged.items[id] = theirs
                continue
            }
            merged.items[id] = rank(theirs) > rank(mine) ? theirs : mine
        }
        return merged
    }

    private static func rank(_ item: ReviewState.Item) -> (Date, Int, Double, Double, Date) {
        (item.lastReviewed ?? .distantPast, item.reviews, item.interval, item.ease, item.due)
    }
}
