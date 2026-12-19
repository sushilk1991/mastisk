import Foundation

/// A passage selected in a book, before it becomes a highlight.
public struct SelectionDraft: Sendable, Equatable {
    public var text: String
    public var locator: Locator
    public var chapter: String

    public init(text: String, locator: Locator, chapter: String = "") {
        self.text = text
        self.locator = locator
        self.chapter = chapter
    }
}

/// One edit to an annotation, applied to the copy in the file.
public enum AnnotationChange: Sendable, Equatable {
    case color(HighlightColor)
    case note(String)

    func apply(to annotation: inout Annotation) {
        switch self {
        case .color(let color): annotation.color = color
        case .note(let text): annotation.note = text
        }
    }
}

public enum CompanionError: LocalizedError, Equatable {
    /// `book.json` exists in iCloud but is not on the phone yet; the download was requested.
    case metadataNotDownloaded(String)
    case bookMissing(String)

    public var errorDescription: String? {
        switch self {
        case .metadataNotDownloaded(let title): "“\(title)” is still downloading from iCloud. Try again in a moment."
        case .bookMissing(let title): "“\(title)” is no longer in the library."
        }
    }
}

/// Every write the phone makes to the library goes through this one actor: one at a time,
/// off the main actor, each a read-modify-write of the file as it is right now. (The Mac
/// does the same through its `WriteQueue`.) An edit never starts from a copy held by a
/// screen, so what iCloud, the Mac or an agent wrote in the meantime survives.
public actor LibraryWriter {
    public nonisolated let library: LibraryStore
    private let notes = NotesStore()
    private let didWrite: (@Sendable () -> Void)?

    /// - Parameter didWrite: called after each write made through this writer (not after
    ///   `perform`, which is what sync writes with), so sync can follow a local change.
    public init(library: LibraryStore, didWrite: (@Sendable () -> Void)? = nil) {
        self.library = library
        self.didWrite = didWrite
    }

    /// Runs `work` in this writer's turn, so it reads and writes library files between two
    /// of the screens' writes, never across one. For sync, which writes files it received.
    public func perform<T: Sendable>(_ work: @Sendable (LibraryStore) throws -> T) rethrows -> T {
        try work(library)
    }

    // MARK: Books

    public func books() throws -> [BookEntry] {
        try library.allBooks()
    }

    /// Reads `book.json` now, applies `change`, writes it back. `entry` only says where the
    /// book lives; its `book` is not used.
    @discardableResult
    public func updateBook(_ entry: BookEntry, _ change: @Sendable (Book) -> Book) throws -> BookEntry {
        let current = try currentBook(entry)
        var updated = BookEntry(book: change(current), folder: entry.folder)
        // The id and file name are what the folder is; an edit never moves them.
        updated.book.id = current.id
        updated.book.fileName = current.fileName
        try library.save(updated.book, in: entry.folder)
        didWrite?()
        return updated
    }

    /// Writes the reading position. A book that lost its `book.json` (deleted on the Mac)
    /// is reported, not recreated.
    @discardableResult
    public func recordPosition(_ locator: Locator, in entry: BookEntry, now: Date = Date()) throws -> BookEntry {
        try updateBook(entry) { $0.recordingPosition(locator, now: now) }
    }

    public func currentBook(_ entry: BookEntry) throws -> Book {
        let fm = FileManager.default
        guard let data = try? Data(contentsOf: entry.metadataURL) else {
            if fm.fileExists(atPath: entry.metadataURL.path) || fm.fileExists(atPath: entry.folder.appendingPathComponent(".book.json.icloud").path) {
                try? fm.startDownloadingUbiquitousItem(at: entry.metadataURL)
                throw CompanionError.metadataNotDownloaded(entry.book.title)
            }
            throw CompanionError.bookMissing(entry.book.title)
        }
        return try LibraryJSON.decoder().decode(Book.self, from: data)
    }

    // MARK: Notes

    public func annotations(of entry: BookEntry) throws -> [Annotation] {
        try notes.load(entry)
    }

    /// Every annotation in the library, books in shelf order. Books whose notes are not
    /// readable yet (still in iCloud) are left out.
    public func allNotes() throws -> [LibraryNote] {
        try notes.all(in: library).map { LibraryNote(entry: $0.entry, annotation: $0.annotation) }
    }

    /// Highlights the selection. The same passage highlighted again (same position, as it
    /// is in the file now) changes colour instead of stacking a second mark on it; a note
    /// given then is kept. Returns the annotation as written.
    @discardableResult
    public func highlight(_ selection: SelectionDraft, color: HighlightColor, note: String = "", in entry: BookEntry, now: Date = Date()) throws -> Annotation {
        let quote = Self.collapse(selection.text)
        let existing = try notes.load(entry).first { a in
            guard a.kind == .highlight else { return false }
            if let cfi = selection.locator.cfi { return a.locator.cfi == cfi }
            return a.locator.page == selection.locator.page && a.quote == quote
        }
        if let existing {
            let changed = try notes.update(id: existing.id, in: entry, now: now) { a in
                a.color = color
                if !note.isEmpty { a.note = note }
            }
            didWrite?()
            return changed ?? existing
        }
        let annotation = Annotation(kind: .highlight, quote: quote, note: note, color: color, locator: selection.locator,
                                    chapter: selection.chapter.isEmpty ? nil : selection.chapter, createdAt: Self.whole(now))
        try notes.upsert(annotation, in: entry, now: now)
        didWrite?()
        return annotation
    }

    /// A note not tied to a passage, at the book's current place.
    @discardableResult
    public func addNote(_ text: String, to entry: BookEntry, now: Date = Date()) throws -> Annotation {
        let book = (try? currentBook(entry)) ?? entry.book
        let place = book.location ?? Locator(fraction: Book.clampedFraction(book.progress))
        let annotation = Annotation(kind: .note, note: text, locator: place, createdAt: Self.whole(now))
        try notes.upsert(annotation, in: entry, now: now)
        didWrite?()
        return annotation
    }

    /// nil when the annotation is no longer in the file (removed on another device).
    @discardableResult
    public func change(_ id: String, in entry: BookEntry, _ change: AnnotationChange, now: Date = Date()) throws -> Annotation? {
        defer { didWrite?() }
        return try notes.update(id: id, in: entry, now: now) { change.apply(to: &$0) }
    }

    /// Removes the annotation and returns it as it was in the file, for `restore`.
    @discardableResult
    public func remove(_ id: String, from entry: BookEntry) throws -> Annotation? {
        guard let found = try notes.load(entry).first(where: { $0.id == id }) else { return nil }
        try notes.remove(id: id, from: entry)
        didWrite?()
        return found
    }

    /// Puts a removed annotation back (undo). Text the person wrote around it by hand in
    /// another editor is not part of the annotation and is not restored.
    public func restore(_ annotation: Annotation, in entry: BookEntry, now: Date = Date()) throws {
        try notes.upsert(annotation, in: entry, now: now)
        didWrite?()
    }

    private static func collapse(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The time stamped on a new annotation is whole seconds, like everything in the file.
    private static func whole(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}
