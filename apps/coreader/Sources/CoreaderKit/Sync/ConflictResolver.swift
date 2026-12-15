import Foundation

/// Merges iCloud conflict versions back into the file they conflict with, without losing
/// either side. For each file, in this order:
///
/// 1. Read the current file. If it cannot be read or parsed, stop: nothing is touched.
/// 2. Read and parse each conflict version. One that is not on this device yet, is empty,
///    is not this book's notes, or cannot be parsed is left unresolved and untouched
///    (`Resolution.skipped`): parsing alone would take a stub for an empty document.
/// 3. Save a copy of the current file and of every version being merged under
///    `backupRoot`. If that fails, stop.
/// 4. Merge, and write the result atomically (unless it equals the current file).
///    If the file changed while merging, stop; the conflict is still there for next time.
/// 5. Only now mark the versions resolved and remove them.
///
/// There is no common ancestor, so merging is a union. What tells "one side was made from
/// the other" from "both changed" is each annotation's `lineage` (content hashes of its
/// earlier versions), not the clocks; see `NotesMerge`. A last-written snapshot would not
/// be an ancestor: when this device wrote last, the snapshot equals one side of the
/// conflict, and everything the other side lacks would look like a deletion.
public struct ConflictResolver: Sendable {
    public struct Resolution: Sendable, Equatable {
        public enum Outcome: Sendable, Equatable {
            case merged
            /// Nothing was changed (or only backups were made); the reason says why.
            case leftAlone(String)
            /// The merged file is written but iCloud would not drop the versions; the
            /// next run merges them again, which changes nothing further.
            case versionsNotCleared(String)
        }

        public struct Skipped: Sendable, Equatable {
            public var version: ConflictVersion
            public var reason: String
        }

        public var file: URL
        public var outcome: Outcome
        public var versionsMerged: Int
        /// Versions left unresolved and untouched, with why: not downloaded yet, empty,
        /// not this book's notes, unreadable. Try again later; they are never removed.
        public var skipped: [Skipped] = []
        public var report: MergeReport
        /// Notes dropped because a removal record said they were removed on another
        /// device. Their text is in this resolution's backups.
        public var removedNoteIDs: [String] { report.appliedDeletionIDs }
        /// Removal records in the merged `notes.md` (0 for other files).
        public var removalCount: Int { report.removalRecords }
        /// The sentence to show when the merged notes file keeps very many removal records.
        public var growthWarning: String? {
            file.lastPathComponent == "notes.md"
                ? RemovalRecord.growthWarning(count: removalCount, book: file.deletingLastPathComponent().lastPathComponent) : nil
        }
        /// Backups written for this resolution. The first is the file as it was before
        /// the merge; the others are the merged versions, oldest first.
        public var backups: [URL]
    }

    public var versions: any FileVersionProviding
    /// Backups kept per book and file name; older ones are deleted.
    public var keepBackups: Int
    public var now: @Sendable () -> Date

    public init(versions: any FileVersionProviding = SystemFileVersions(), keepBackups: Int = 20, now: @escaping @Sendable () -> Date = { Date() }) {
        self.versions = versions
        self.keepBackups = keepBackups
        self.now = now
    }

    /// Every book's `notes.md` and `book.json`, then `review.json` and `reading-log.json`.
    /// Only files that had conflicts appear in the result.
    public func resolveAll(in library: LibraryStore, backupRoot: URL) -> [Resolution] {
        var results: [Resolution] = []
        for entry in (try? library.allBooks()) ?? [] {
            results += [resolveNotes(of: entry, backupRoot: backupRoot), resolveMetadata(of: entry, in: library, backupRoot: backupRoot)].compactMap { $0 }
        }
        results += [
            resolveReview(in: library, backupRoot: backupRoot),
            resolveReadingLog(in: library, backupRoot: backupRoot),
        ].compactMap { $0 }
        return results
    }

    public func resolveNotes(of entry: BookEntry, backupRoot: URL) -> Resolution? {
        resolve(entry.notesURL, area: entry.folder.lastPathComponent, backupRoot: backupRoot, Codec(
            decode: { String(data: $0, encoding: .utf8).map(NotesDocument.parse) },
            doubt: { document, data in Self.doubt(document, bytes: data, bookID: entry.book.id) },
            merge: {
                var step = NotesMerge.merge(current: $0, other: $1)
                step.report.removalRecords = step.merged.removals.count
                return step
            },
            write: { try NotesStore().write($0, for: entry, now: now()) }))
    }

    public func resolveMetadata(of entry: BookEntry, in library: LibraryStore, backupRoot: URL) -> Resolution? {
        resolve(entry.metadataURL, area: entry.folder.lastPathComponent, backupRoot: backupRoot, Codec(
            decode: { try? LibraryJSON.decoder().decode(Book.self, from: $0) },
            merge: { (BookMerge.merge(current: $0, other: $1), MergeReport()) },
            write: { try library.save($0, in: entry.folder) }))
    }

    public func resolveReview(in library: LibraryStore, backupRoot: URL) -> Resolution? {
        let store = ReviewStore(libraryRoot: library.root)
        return resolve(store.fileURL, area: Self.libraryArea, backupRoot: backupRoot, Codec(
            decode: { LibraryJSONFile.decode(ReviewState.self, from: $0) },
            merge: { (ReviewMerge.merge(current: $0, other: $1), MergeReport()) },
            write: { try store.save($0) }))
    }

    public func resolveReadingLog(in library: LibraryStore, backupRoot: URL) -> Resolution? {
        let store = ReadingLogStore(libraryRoot: library.root)
        return resolve(store.fileURL, area: Self.libraryArea, backupRoot: backupRoot, Codec(
            decode: { LibraryJSONFile.decode(ReadingLog.self, from: $0) },
            merge: { (ReadingLogMerge.merge(current: $0, other: $1), MergeReport()) },
            write: { try store.save($0) }))
    }

    /// Backup folder for the library-level files. Not a possible slug.
    static let libraryArea = "_library"

    // MARK: - One file

    private struct Codec<Value: Equatable> {
        var decode: (Data) -> Value?
        /// Why a version that parsed is still not to be trusted (nil = fine).
        var doubt: (Value, Data) -> String? = { _, _ in nil }
        var merge: (Value, Value) -> (merged: Value, report: MergeReport)
        var write: (Value) throws -> Void
    }

    private func resolve<Value>(_ file: URL, area: String, backupRoot: URL, _ codec: Codec<Value>) -> Resolution? {
        let pending = versions.unresolvedConflicts(of: file)
        guard !pending.isEmpty else { return nil }
        var skipped: [Resolution.Skipped] = []
        func leftAlone(_ reason: String, backups: [URL] = []) -> Resolution {
            Resolution(file: file, outcome: .leftAlone(reason), versionsMerged: 0, skipped: skipped, report: MergeReport(), backups: backups)
        }

        guard let currentData = try? Data(contentsOf: file), let original = codec.decode(currentData) else {
            return leftAlone("The current file cannot be read or parsed.")
        }

        var merged = original
        var report = MergeReport()
        var used: [(version: ConflictVersion, data: Data)] = []
        for version in pending.sorted(by: { ($0.modified ?? .distantPast, $0.url.path) < ($1.modified ?? .distantPast, $1.url.path) }) {
            func skip(_ reason: String) { skipped.append(.init(version: version, reason: reason)) }
            guard version.hasLocalContents else { skip("Its contents are not on this device yet."); continue }
            guard let data = try? Data(contentsOf: version.url), !data.isEmpty else { skip("It is empty or cannot be read."); continue }
            guard let other = codec.decode(data) else { skip("It cannot be parsed."); continue }
            if let reason = codec.doubt(other, data) { skip(reason); continue }
            let step = codec.merge(merged, other)
            merged = step.merged
            report.absorb(step.report)
            used.append((version, data))
        }
        guard !used.isEmpty else { return leftAlone("None of the conflict versions can be merged yet.") }

        var backups: [URL] = []
        do {
            let folder = backupRoot.appendingPathComponent(area, isDirectory: true)
            let stamp = Self.timestamp(now())
            for data in [currentData] + used.map(\.data) {
                backups.append(try Self.writeBackup(data, name: file.lastPathComponent, stamp: stamp, in: folder))
            }
        } catch {
            return leftAlone("Could not save a backup first: \(error.localizedDescription)", backups: backups)
        }

        if merged != original {
            // Whoever rewrote the file meanwhile (the app, an editor) has the newer say.
            guard (try? Data(contentsOf: file)) == currentData else {
                return leftAlone("The file changed while it was being merged. Will try again.", backups: backups)
            }
            do { try codec.write(merged) } catch {
                return leftAlone("Could not write the merged file: \(error.localizedDescription)", backups: backups)
            }
        }

        var outcome = Resolution.Outcome.merged
        do { try versions.markResolvedAndRemove(used.map(\.version), of: file) } catch {
            outcome = .versionsNotCleared(error.localizedDescription)
        }
        prune(folder: backupRoot.appendingPathComponent(area, isDirectory: true), keeping: Set(backups.map(\.lastPathComponent)))
        return Resolution(file: file, outcome: outcome, versionsMerged: used.count, skipped: skipped, report: report, backups: backups)
    }

    /// A notes version is only merged if it looks like this book's notes: front matter
    /// with this book's `coreader_id`, or else some actual content. A different id, or
    /// nothing at all, is a stub or someone else's file.
    private static func doubt(_ document: NotesDocument, bytes: Data, bookID: String) -> String? {
        if !document.bookID.isEmpty { return document.bookID == bookID ? nil : "It belongs to a different book." }
        let hasContent = !document.annotations.isEmpty || ![document.preamble, document.trailer].allSatisfy { $0.isEmpty }
            || !document.interleaved.isEmpty
        return hasContent ? nil : "It has no Coreader front matter and no notes."
    }

    // MARK: - Backups

    /// `<stamp>-<nn>-<file name>`, the first `nn` not taken, so two resolutions in the same
    /// second never overwrite each other.
    private static func writeBackup(_ data: Data, name: String, stamp: String, in folder: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var n = 0
        while true {
            let url = folder.appendingPathComponent(String(format: "%@-%02d-%@", stamp, n, name))
            if !fm.fileExists(atPath: url.path) {
                try AtomicFile.write(data, to: url)
                return url
            }
            n += 1
        }
    }

    /// UTC and fixed-width, so names sort by time.
    private static func timestamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d%02d%02dT%02d%02d%02dZ", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    /// Keeps the newest `keepBackups` per file name. Counted per name so that
    /// `book.json`, which conflicts often, cannot push out the `notes.md` backups.
    /// Never deletes `keeping`, the backups made just now.
    private func prune(folder: URL, keeping: Set<String>) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        var byFile: [String: [String]] = [:]
        for name in names {
            let parts = name.split(separator: "-", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            byFile[String(parts[2]), default: []].append(name)
        }
        for group in byFile.values {
            for name in group.sorted(by: >).dropFirst(max(keepBackups, 0)) where !keeping.contains(name) {
                try? fm.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }
}
