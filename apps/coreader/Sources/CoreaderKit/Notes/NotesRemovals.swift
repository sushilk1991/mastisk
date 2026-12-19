import Foundation

/// A note that was removed, kept in `notes.md` so a conflict version made before the
/// removal cannot bring it back. One hidden line per removed note at the end of the file
/// (about 150 to 250 bytes):
///
///     <!-- coreader-removed {"id":"…","at":"<ISO>","hash":"<contentHash>","lineage":[…]} -->
///
/// `hash` and `lineage` are those of the note as it was removed. When two versions of a
/// file are merged, a removal applies only to a copy of the note that is that version or
/// an ancestor of it; a copy with any other content was changed since, and wins.
///
/// A record lasts: it has no expiry. A note found only in a stale version is either
/// "removed long ago" or "written offline and never synced", and the only safe reading of
/// that is to keep it, so the record itself has to outlive any device's absence. `at` only
/// orders records and is shown to people; it never decides whether a note is kept.
///
/// Nothing drops or weakens a record automatically: no expiry, no count cap, no trimming
/// of `lineage`. A file with many records only gets a warning (`growthWarning`), and the
/// person can prune with `coreader note forget`, knowing what it means.
///
/// What this does not cover:
/// - A note deleted in Coreader 1.0.5 or earlier leaves no record and can come back after
///   a conflict. Those apps keep record lines when they rewrite a file but never add any.
/// - A block deleted by hand in an editor leaves no record.
/// - Deleting or editing a `coreader-removed` line by hand removes that protection.
/// - Removal records are kept until you run `coreader note forget`; the file grows by one
///   short line per removed note.
public struct RemovalRecord: Sendable, Equatable, Hashable {
    public var id: String
    public var at: Date
    public var hash: String
    public var lineage: [String]

    public init(id: String, at: Date, hash: String, lineage: [String] = []) {
        self.id = id
        self.at = at
        self.hash = hash
        self.lineage = lineage
    }

    /// Past this many records in one book people are told the file is growing (a threshold
    /// for a warning, never a limit).
    public static let growthWarningCount = 5_000

    /// The sentence to show when a book holds `count` records, nil below the threshold.
    /// `book` is what to pass to `coreader` to name the book (its slug).
    public static func growthWarning(count: Int, book: String = "<book>") -> String? {
        guard count >= growthWarningCount else { return nil }
        let number = count.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))
        return "This book keeps \(number) removal records so removed notes stay removed on every device. "
            + "Nothing is wrong, but the notes file is growing; run `coreader note forget \(book) --before <date>` "
            + "to prune ones every device has certainly seen."
    }

    static let prefix = "<!-- coreader-removed"

    /// One record per id (the latest; on a tie the one with more history), oldest first.
    /// Nothing is dropped.
    static func deduplicated(_ records: [RemovalRecord]) -> [RemovalRecord] {
        var latest: [String: RemovalRecord] = [:]
        for record in records {
            if let known = latest[record.id], (known.at, known.hash, known.lineage.count) >= (record.at, record.hash, record.lineage.count) { continue }
            latest[record.id] = record
        }
        return latest.values.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
    }

    var line: String {
        let encoder = LibraryJSON.encoder(pretty: false)
        func json<T: Encodable>(_ value: T) -> String {
            (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
        }
        var fields = ["\"id\":\(json(id))", "\"at\":\(json(at))", "\"hash\":\(json(hash))"]
        if !lineage.isEmpty { fields.append("\"lineage\":\(json(lineage))") }
        let body = "{\(fields.joined(separator: ","))}".replacingOccurrences(of: ">", with: "\\u003e").replacingOccurrences(of: "<", with: "\\u003c")
        return "\(Self.prefix) \(body) -->"
    }

    /// Nil unless the line is a well-formed record with an id.
    init?(line: String) {
        let line = NotesText.trimTrailing(line)
        guard line.hasPrefix(Self.prefix + " "), line.hasSuffix("-->") else { return nil }
        let json = line.dropFirst(Self.prefix.count).dropLast(3).trimmingCharacters(in: .whitespaces)
        struct Raw: Decodable { var id: String; var at: String?; var hash: String?; var lineage: [String]? }
        guard let raw = try? JSONDecoder().decode(Raw.self, from: Data(json.utf8)), !raw.id.isEmpty else { return nil }
        // A record without a date reads as the oldest, so `forget --before` finds it first.
        self.init(id: raw.id, at: raw.at.flatMap(ISODate.parse) ?? Date(timeIntervalSince1970: 0), hash: raw.hash ?? "", lineage: raw.lineage ?? [])
    }
}

extension NotesMerge {
    /// Settles removal records against the notes of both sides before the notes are
    /// merged: a stale copy of a removed note is dropped from its side, so the ordinary
    /// merge never sees it. Returns the records the result keeps.
    ///
    /// - A note on one side, a record on the other: dropped if it is the removed version
    ///   or an ancestor of it; otherwise it was changed since, so it stays and the record
    ///   goes (`deletionsKeptEdited`). No lineage to prove ancestry reads as changed.
    /// - A note and a record on the same side: the note was restored; the record goes, for
    ///   both sides, and nothing is counted.
    /// - A record with no note anywhere stays, to stop a later stale version.
    static func settleRemovals(_ current: inout NotesDocument, _ other: inout NotesDocument) -> (records: [RemovalRecord], report: MergeReport) {
        var report = MergeReport()
        var kept: [RemovalRecord] = []
        // The latest record per id on each side, and where each side's notes are: one pass
        // each, so a book with thousands of records stays fast.
        func latest(_ records: [RemovalRecord]) -> [String: RemovalRecord] {
            Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { _, later in later })
        }
        func positions(_ document: NotesDocument) -> [String: Int] {
            Dictionary(document.annotations.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        let records = [latest(current.removals), latest(other.removals)]
        let notes = [positions(current), positions(other)]
        var dropped: [Set<String>] = [[], []]
        for id in Set(records[0].keys).union(records[1].keys).sorted() {
            let held = [records[0][id], records[1][id]]
            // A side holding the note and its own record restored the note: that record is
            // void for both sides, whatever the other side has. The copies merge as usual.
            if (0..<2).contains(where: { held[$0] != nil && notes[$0][id] != nil }) { continue }
            var keep = true
            for side in 0..<2 {
                guard let index = notes[side][id], let rival = held[1 - side] else { continue }
                let note = (side == 0 ? current : other).annotations[index]
                if rival.hash == note.contentHash || rival.lineage.contains(note.contentHash) {
                    dropped[side].insert(id)
                    report.deletionsApplied += 1
                    report.appliedDeletionIDs.append(id)
                } else {
                    report.deletionsKeptEdited += 1
                    keep = false
                }
            }
            if keep, let record = held.compactMap({ $0 }).max(by: { ($0.at, $0.hash, $0.lineage.count) < ($1.at, $1.hash, $1.lineage.count) }) { kept.append(record) }
        }
        current.annotations.removeAll { dropped[0].contains($0.id) }
        other.annotations.removeAll { dropped[1].contains($0.id) }
        return (RemovalRecord.deduplicated(kept), report)
    }
}
