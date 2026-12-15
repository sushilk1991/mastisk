import Foundation

/// What a merge did, relative to the `current` side. Counts, so a caller can say
/// "merged 2 notes from another device" without diffing documents.
public struct MergeReport: Sendable, Equatable {
    /// Annotations in the result that `current` did not have (they came from `other`).
    public var added: Int
    /// Annotations dropped because one side deleted them and the other left them alone.
    public var removed: Int
    /// Fields both sides changed differently, settled by the newer edit.
    public var fieldConflicts: Int
    /// Texts both sides changed differently, where both were kept.
    public var textConflictsKeptBoth: Int
    /// Stale copies of removed notes that were dropped because a removal record said so.
    public var deletionsApplied: Int
    /// Removals that did not apply because the other side had edited the note since.
    public var deletionsKeptEdited: Int
    /// The ids behind `deletionsApplied`, so the app can say which notes.
    public var appliedDeletionIDs: [String]
    /// How many removal records the merged file holds (filled in by the conflict resolver;
    /// the merge keeps every record). Feeds `RemovalRecord.growthWarning`.
    public var removalRecords = 0

    public init(
        added: Int = 0, removed: Int = 0, fieldConflicts: Int = 0, textConflictsKeptBoth: Int = 0,
        deletionsApplied: Int = 0, deletionsKeptEdited: Int = 0, appliedDeletionIDs: [String] = []
    ) {
        self.deletionsApplied = deletionsApplied
        self.deletionsKeptEdited = deletionsKeptEdited
        self.appliedDeletionIDs = appliedDeletionIDs
        self.added = added
        self.removed = removed
        self.fieldConflicts = fieldConflicts
        self.textConflictsKeptBoth = textConflictsKeptBoth
    }

    public var isEmpty: Bool { self == MergeReport() }

    mutating func absorb(_ other: MergeReport) {
        added += other.added
        removed += other.removed
        fieldConflicts += other.fieldConflicts
        textConflictsKeptBoth += other.textConflictsKeptBoth
        deletionsApplied += other.deletionsApplied
        deletionsKeptEdited += other.deletionsKeptEdited
        appliedDeletionIDs += other.appliedDeletionIDs
        // Each step's result contains the earlier steps' records: the last one is the file.
        removalRecords = other.removalRecords
    }
}

/// Merges two versions of one `notes.md` that were edited apart (two devices offline,
/// iCloud keeping one as the file and one as a conflict version).
///
/// The rule behind every choice: nothing a person wrote may disappear. When the two sides
/// cannot be told apart from an edit and a deletion, both are kept.
///
/// With a common ancestor (`base`) a side that equals the base loses to the side that
/// changed, so a deletion can be told from an addition. Without one the merge is a union.
/// The result is deterministic and idempotent: merging it with either input again changes
/// nothing, and swapping `current` and `other` yields the same annotations and text (only
/// the order of appended conflict text follows `current`).
public enum NotesMerge {
    public static func merge(
        current: NotesDocument, other: NotesDocument, base: NotesDocument? = nil
    ) -> (merged: NotesDocument, report: MergeReport) {
        // A block copied in an editor repeats its id; each repeat becomes its own annotation.
        var current = uniqueIDs(current), other = uniqueIDs(other)
        let base = base.map(uniqueIDs)
        let settled = settleRemovals(&current, &other)
        var report = settled.report
        var merged = current
        // The writer re-stamps these from book.json; only fill gaps.
        if merged.bookID.isEmpty { merged.bookID = other.bookID }
        if merged.title.isEmpty { merged.title = other.title }
        if merged.authors.isEmpty { merged.authors = other.authors }
        merged.updated = [current.updated, other.updated].compactMap { $0 }.max()
        merged.removals = settled.records

        let ours = Dictionary(current.annotations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let theirs = Dictionary(other.annotations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ancestors = Dictionary((base?.annotations ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        /// Only on one side: a deletion on the other side if the base had it and this side
        /// has not touched it since; otherwise an addition.
        func survives(_ annotation: Annotation) -> Bool {
            guard let ancestor = ancestors[annotation.id] else { return true }
            return !sameContent(annotation, ancestor)
        }

        merged.annotations = []
        for mine in current.annotations {
            if let theirsOne = theirs[mine.id] {
                merged.annotations.append(mergeAnnotation(mine, theirsOne, base: ancestors[mine.id], report: &report))
            } else if survives(mine) {
                merged.annotations.append(mine)
            } else {
                report.removed += 1
            }
        }
        for theirsOne in other.annotations where ours[theirsOne.id] == nil {
            if survives(theirsOne) {
                merged.annotations.append(theirsOne)
                report.added += 1
            } else {
                report.removed += 1
            }
        }

        merged.preamble = mergeText(
            current.preamble, other.preamble, base: base?.preamble, currentWins: true, loserDate: other.updated, report: &report)
        merged.trailer = mergeText(
            current.trailer, other.trailer, base: base?.trailer, currentWins: true, loserDate: other.updated, report: &report)

        // Text under an annotation that was dropped stays under its id: `markdown()` writes
        // such orphaned text at the end instead of losing it.
        merged.interleaved = [:]
        for id in Set(current.interleaved.keys).union(other.interleaved.keys) {
            let text = mergeText(
                current.interleaved[id] ?? "", other.interleaved[id] ?? "",
                base: base.map { $0.interleaved[id] ?? "" }, currentWins: true, loserDate: other.updated, report: &report)
            if !text.isEmpty { merged.interleaved[id] = text }
        }

        merged.extraFrontMatter = mergeFrontMatter(
            current.extraFrontMatter, other.extraFrontMatter, base: base?.extraFrontMatter, report: &report)
        return (merged, report)
    }

    // MARK: - Repeated ids

    /// A block copied in an editor (comment line and all) leaves two annotations with one
    /// id, and `NotesDocument.parse` keeps both. Matching by id would pair the first with
    /// the other side and drop the rest, so every repeat gets an id of its own first:
    /// derived from the old id and the block's content, never random, so the same pasted
    /// block on both sides is the same annotation and merging a result again adds nothing.
    ///
    /// The model keys the user's text between blocks by id, so text after a repeated block
    /// cannot be told apart from text after the first one: it stays under the first id
    /// (where `markdown()` writes it) and is merged there. Nothing is dropped, but it may
    /// sit after the first block instead of after the copy.
    static func uniqueIDs(_ document: NotesDocument) -> NotesDocument {
        let ids = document.annotations.map(\.id)
        guard Set(ids).count != ids.count else { return document }
        var document = document
        var used = Set<String>()
        var taken = Set(ids)
        for index in document.annotations.indices {
            let annotation = document.annotations[index]
            if used.insert(annotation.id).inserted { continue }
            var attempt = 0
            var candidate: String
            repeat {
                let seed = "\(annotation.id)|\(annotation.contentHash)" + (attempt == 0 ? "" : "|\(attempt)")
                candidate = String(SHA256.hex(of: Data(seed.utf8)).prefix(12))
                attempt += 1
            } while taken.contains(candidate) || used.contains(candidate)
            taken.insert(candidate)
            used.insert(candidate)
            document.annotations[index].id = candidate
        }
        return document
    }

    // MARK: - One annotation

    /// Equal apart from the modification time, which only says when, not what.
    private static func sameContent(_ a: Annotation, _ b: Annotation) -> Bool {
        var a = a
        a.updatedAt = b.updatedAt
        return a == b
    }

    /// 1 when `a` is the newer edit, -1 when `b` is, 0 when nothing can tell them apart.
    /// A tie in time goes to the larger scalar fields (tags and note left out, because the
    /// merge changes those: a result must keep beating the side it already beat), so the
    /// choice never depends on which side is `current`.
    private static func compare(_ a: Annotation, _ b: Annotation) -> Int {
        if a.modifiedAt != b.modifiedAt { return a.modifiedAt > b.modifiedAt ? 1 : -1 }
        func key(_ x: Annotation) -> String {
            var x = x
            x.tags = []
            x.note = ""
            x.updatedAt = nil
            x.createdAt = Date(timeIntervalSince1970: 0)
            return NotesMachineLine.render(x) + "\n" + x.quote
        }
        let (left, right) = (key(a), key(b))
        return left == right ? 0 : left > right ? 1 : -1
    }

    /// Without a base, `lineage` is what tells an ancestor from a rival: if one side's
    /// content is in the other's lineage, the other side was made from it and simply wins.
    /// If neither is, both changed (or one was edited by hand, which leaves no trace in
    /// the lineage), and nothing may be dropped.
    private static func mergeAnnotation(_ current: Annotation, _ other: Annotation, base: Annotation?, report: inout MergeReport) -> Annotation {
        if current == other { return current }
        let hashes = (current: current.contentHash, other: other.contentHash)

        if base == nil, hashes.current != hashes.other {
            let currentDescends = current.lineage.contains(hashes.other)
            let otherDescends = other.lineage.contains(hashes.current)
            if currentDescends || otherDescends {
                // Both: the content went back and forth; the longer history is the later.
                let takeCurrent = currentDescends && (!otherDescends || current.lineage.count >= other.lineage.count)
                var result = takeCurrent ? current : other
                finish(&result, current, other)
                return result
            }
        }

        var result = current
        let order = compare(current, other)
        let (winner, loser) = order >= 0 ? (current, other) : (other, current)
        // Which side's note text comes first when both are kept.
        let currentFirst = order != 0 ? order > 0 : current.note > other.note

        /// A side equal to the base loses to the side that changed. If both changed (or
        /// there is no base to tell), the newer edit decides. True when it had to decide.
        @discardableResult
        func pick<T: Equatable>(_ path: WritableKeyPath<Annotation, T>) -> Bool {
            let mine = current[keyPath: path], theirs = other[keyPath: path]
            guard mine != theirs else { return false }
            if let ancestor = base?[keyPath: path] {
                if mine == ancestor { result[keyPath: path] = theirs; return false }
                if theirs == ancestor { return false }
            }
            result[keyPath: path] = winner[keyPath: path]
            report.fieldConflicts += 1
            return true
        }
        pick(\.kind)
        let quoteConflict = pick(\.quote)
        pick(\.color)
        pick(\.locator)
        pick(\.chapter)
        let assetConflict = pick(\.asset)

        result.tags = mergeTags(current.tags, other.tags, base: base?.tags)
        result.note = mergeText(
            current.note, other.note, base: base?.note, currentWins: currentFirst,
            loserDate: (currentFirst ? other : current).modifiedAt, report: &report)

        // A quote or an image is not prose to append to, but the one that lost must not
        // vanish from the file: it moves into the note, under a marker. A `>` block or an
        // image line inside the note is read back as note text, not as the quote or asset.
        let when = ", " + ISODate.string(loser.modifiedAt)
        var kept: [String] = []
        if quoteConflict, !loser.quote.isEmpty {
            let block = NotesText.lines(loser.quote).map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n")
            if !NotesParagraphs.contains(result.note, block) {
                kept.append("*(other device\(when), quote)*\n" + block)
                report.textConflictsKeptBoth += 1
            }
        }
        if assetConflict, let asset = loser.asset {
            let reference = "![](assets/\(NotesText.encodePath(asset)))"
            if !result.note.contains(reference) {
                kept.append("*(other device\(when), image)*\n" + reference)
                report.textConflictsKeptBoth += 1
            }
        }
        if !kept.isEmpty { result.note = ([result.note].filter { !$0.isEmpty } + kept).joined(separator: "\n\n") }

        finish(&result, current, other)
        result.createdAt = winner.createdAt
        return result
    }

    /// Times and history of a merge result: never earlier than either side, so the result
    /// keeps beating what it merged, and knowing both sides' contents as ancestors, so
    /// merging it with either input again is the clean "descends from" case.
    private static func finish(_ result: inout Annotation, _ current: Annotation, _ other: Annotation) {
        if current.updatedAt != nil || other.updatedAt != nil {
            result.updatedAt = max(current.modifiedAt, other.modifiedAt)
        }
        let own = result.contentHash
        var lineage = MergeOrder.union(current.lineage, other.lineage)
        for hash in [current.contentHash, other.contentHash] where !lineage.contains(hash) { lineage.append(hash) }
        result.lineage = lineage.filter { $0 != own }
        result.trimLineage()
    }

    /// Union of both sides' tags, minus the tags either side removed since the base.
    /// Tags are labels, not prose: a union loses nothing and needs no conflict marker.
    private static func mergeTags(_ mine: [String], _ theirs: [String], base: [String]?) -> [String] {
        var tags = MergeOrder.union(mine, theirs)
        if let base {
            let removed = Set(base).subtracting(mine).union(Set(base).subtracting(theirs))
            tags.removeAll { removed.contains($0) }
        }
        // Reuse a side's own array when it already is the answer, so order is stable.
        return [mine, theirs].first { Set($0) == Set(tags) } ?? tags
    }

    // MARK: - Free text

    /// Three-way merge of text a person typed. When both sides changed it, the winner's
    /// text comes first and the other's follows under a marker line, unless every
    /// paragraph of one is already a whole paragraph of the other (a previous merge).
    /// Paragraphs, not substrings: "No" is not "contained" in "Not sure about this".
    static func mergeText(
        _ mine: String, _ theirs: String, base: String?, currentWins: Bool, loserDate: Date?, report: inout MergeReport
    ) -> String {
        if mine == theirs { return mine }
        if let base {
            if mine == base { return theirs }
            if theirs == base { return mine }
        }
        if NotesParagraphs.of(theirs).isEmpty { return mine }
        if NotesParagraphs.of(mine).isEmpty { return theirs }
        if NotesParagraphs.contains(mine, theirs) { return mine }
        if NotesParagraphs.contains(theirs, mine) { return theirs }
        report.textConflictsKeptBoth += 1
        let (first, second) = currentWins ? (mine, theirs) : (theirs, mine)
        let when = loserDate.map { ", " + ISODate.string($0) } ?? ""
        return first + "\n\n*(other device\(when))*\n" + second
    }

    // MARK: - Front matter

    /// Keys Coreader does not own (Obsidian `tags:`, `aliases:`), merged per key. A key
    /// both sides changed keeps `current`'s value and the other value as YAML comment
    /// lines: appending a second `key:` would make the front matter invalid.
    private static func mergeFrontMatter(_ mine: [String], _ theirs: [String], base: [String]?, report: inout MergeReport) -> [String] {
        typealias Entry = (key: String, lines: [String])
        func entries(_ lines: [String]) -> [Entry] {
            var result: [Entry] = []
            for line in lines {
                let continues = line.hasPrefix(" ") || line.hasPrefix("\t") || line.hasPrefix("- ") || line == "-"
                if continues, !result.isEmpty {
                    result[result.count - 1].lines.append(line)
                } else {
                    let key = line.firstIndex(of: ":").map { String(line[..<$0]) } ?? line
                    result.append((key.hasPrefix("#") ? line : key, [line]))
                }
            }
            return result
        }
        let ourEntries = entries(mine), theirEntries = entries(theirs), ancestors = base.map(entries)
        func lines(_ list: [Entry], _ key: String) -> [String]? { list.first { $0.key == key }?.lines }

        var result: [String] = []
        let present = Set(mine)
        var keys: [String] = []
        for key in (ourEntries + theirEntries).map(\.key) where !keys.contains(key) { keys.append(key) }
        for key in keys {
            let m = lines(ourEntries, key), t = lines(theirEntries, key), b = ancestors.map { lines($0, key) }
            switch (m, t) {
            case (let m?, let t?) where m == t:
                result += m
            case (let m?, let t?):
                if let b = b ?? nil {
                    if m == b { result += t; continue }
                    if t == b { result += m; continue }
                }
                // The other side may already hold this side's value as a comment, from an
                // earlier merge: then it is the result, and merging again adds nothing.
                if m.map({ "# (other device) " + $0 }).allSatisfy(Set(theirs).contains) { result += t; continue }
                result += m
                let note = t.map { "# (other device) " + $0 }
                if !note.allSatisfy(present.contains) {
                    result += note
                    report.textConflictsKeptBoth += 1
                }
            case (let only?, nil), (nil, let only?):
                // Only one side has it: a deletion by the other side if the base had it
                // and this side has not changed it; otherwise an addition.
                if let b = b ?? nil, b == only { continue }
                result += only
            case (nil, nil):
                break
            }
        }
        return result
    }
}

/// Order-stable set union for lists where order is cosmetic (tags, the books of a day).
enum MergeOrder {
    /// `a` then what only `b` has; when one side already holds everything, that side as
    /// it is, so merging a result with either input again changes nothing.
    static func union(_ a: [String], _ b: [String]) -> [String] {
        let setA = Set(a), setB = Set(b)
        if setB.isSubset(of: setA) { return a }
        if setA.isSubset(of: setB) { return b }
        return a + b.filter { !setA.contains($0) }
    }
}

/// Text as blank-line separated paragraphs, with the `*(other device…)*` marker lines a
/// merge adds left out, so a merge result is recognised as holding what it merged.
enum NotesParagraphs {
    static func of(_ text: String) -> [String] {
        var result: [String] = []
        var current: [String] = []
        func flush() {
            let paragraph = current.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !paragraph.isEmpty { result.append(paragraph) }
            current = []
        }
        for line in NotesText.lines(text) {
            if isMarker(line) || NotesText.isBlank(line) {
                flush()
            } else {
                current.append(NotesText.trimTrailing(line))
            }
        }
        flush()
        return result
    }

    static func isMarker(_ line: String) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        return line.hasPrefix("*(other device") && line.hasSuffix(")*")
    }

    /// True when `part` has text and every paragraph of it is a whole paragraph of `whole`.
    static func contains(_ whole: String, _ part: String) -> Bool {
        let wanted = of(part)
        let have = Set(of(whole))
        return !wanted.isEmpty && wanted.allSatisfy(have.contains)
    }
}
