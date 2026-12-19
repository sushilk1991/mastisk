import Foundation
import Testing
@testable import CoreaderKit

private func note(_ id: String, _ text: String, fraction: Double = 0.1) -> Annotation {
    Annotation(id: id, kind: .note, note: text, locator: Locator(fraction: fraction), createdAt: date("2026-12-01T08:00:00Z"))
}

private func doc(_ annotations: [Annotation], removals: [RemovalRecord] = [], trailer: String = "") -> NotesDocument {
    NotesDocument(bookID: "book-1", title: "A Book", annotations: annotations, trailer: trailer, removals: removals)
}

/// The document as it is after `NotesStore.remove`: note gone, record in its place.
private func removing(_ id: String, from document: NotesDocument, at time: String = "2026-12-10T00:00:00Z") -> NotesDocument {
    var next = document
    let removed = next.annotations.first { $0.id == id }!
    next.annotations.removeAll { $0.id == id }
    next.removals.append(RemovalRecord(id: id, at: date(time), hash: removed.contentHash, lineage: removed.lineage))
    return next
}

private func edited(_ annotation: Annotation, at time: String, _ change: (inout Annotation) -> Void) -> Annotation {
    var next = annotation
    change(&next)
    next.updatedAt = date(time)
    next.recordAncestor(annotation)
    return next
}

private func ids(_ document: NotesDocument) -> [String] { document.annotations.map(\.id).sorted() }

private func byID(_ document: NotesDocument) -> [String: Annotation] {
    Dictionary(uniqueKeysWithValues: document.annotations.map { ($0.id, $0) })
}

// MARK: - 1. Stale version

@Suite struct RemovalStaleVersionTests {
    let x = note("x", "note x", fraction: 0.1)
    let y = note("y", "note y", fraction: 0.5)

    @Test func aStaleCopyOfARemovedNoteStaysRemoved() {
        let mac = removing("x", from: doc([x, y]))
        let stale = doc([x, y])
        for (c, o) in [(mac, stale), (stale, mac)] {
            let (merged, report) = NotesMerge.merge(current: c, other: o, base: nil)
            #expect(ids(merged) == ["y"])
            #expect(report.deletionsApplied == 1 && report.deletionsKeptEdited == 0)
            #expect(report.appliedDeletionIDs == ["x"])
            #expect(merged.removals.map(\.id) == ["x"], "the record stays, to stop the next stale version too")
        }
    }

    @Test func anOlderAncestorOfTheRemovedVersionStaysRemoved() {
        let v1 = x
        let v2 = edited(v1, at: "2026-12-05T00:00:00Z") { $0.note = "note x, edited" }
        let mac = removing("x", from: doc([v2, y]))
        for ancestor in [v1, v2] {
            for (c, o) in [(mac, doc([ancestor, y])), (doc([ancestor, y]), mac)] {
                let (merged, report) = NotesMerge.merge(current: c, other: o, base: nil)
                #expect(ids(merged) == ["y"])
                #expect(report.deletionsApplied == 1)
            }
        }
    }

    @Test func mergingTheResultAgainWithEitherInputChangesNothing() {
        let mac = removing("x", from: doc([x, y]))
        let stale = doc([x, y])
        let result = NotesMerge.merge(current: mac, other: stale, base: nil).merged
        for (c, o) in [(result, mac), (result, stale), (mac, result), (stale, result), (result, result)] {
            let again = NotesMerge.merge(current: c, other: o, base: nil).merged
            #expect(again.annotations == result.annotations)
            #expect(again.removals == result.removals)
        }
    }

    @Test func aRecordWithNoNoteAnywhereIsKeptToStopALaterStaleVersion() {
        let mac = removing("x", from: doc([x, y]))
        let gone = NotesMerge.merge(current: mac, other: removing("x", from: doc([x, y])), base: nil).merged
        #expect(gone.removals.map(\.id) == ["x"])
        let later = NotesMerge.merge(current: gone, other: doc([x, y]), base: nil)
        #expect(ids(later.merged) == ["y"])
    }
}

// MARK: - 2. Concurrent edit / delete

@Suite struct RemovalConcurrentEditTests {
    let x = note("x", "note x", fraction: 0.1)
    let y = note("y", "note y", fraction: 0.5)

    @Test func anEditMadeWhileTheOtherDeviceRemovedTheNoteWins() {
        let mac = removing("x", from: doc([x, y]))
        let phone = doc([edited(x, at: "2026-12-11T00:00:00Z") { $0.note = "x, thought about on the phone" }, y])
        for (c, o) in [(mac, phone), (phone, mac)] {
            let (merged, report) = NotesMerge.merge(current: c, other: o, base: nil)
            #expect(ids(merged) == ["x", "y"])
            #expect(byID(merged)["x"]?.note == "x, thought about on the phone")
            #expect(report.deletionsKeptEdited == 1 && report.deletionsApplied == 0)
            #expect(merged.removals.isEmpty, "the record goes with the removal it undid")
        }
    }

    @Test func aNoteWithNoWayToProveItIsAnAncestorIsKept() {
        // The record has no lineage and the other copy has different content: edited, or a
        // hand edit, or restored. Either way it is not provably the removed version.
        let removedVersion = edited(x, at: "2026-12-05T00:00:00Z") { $0.note = "the version that was removed" }
        var record = RemovalRecord(id: "x", at: date("2026-12-10T00:00:00Z"), hash: removedVersion.contentHash, lineage: [])
        record.lineage = []
        let mac = doc([y], removals: [record])
        let older = doc([x, y])      // it IS older, but nothing says so
        let (merged, report) = NotesMerge.merge(current: mac, other: older, base: nil)
        #expect(ids(merged) == ["x", "y"])
        #expect(report.deletionsKeptEdited == 1)
    }

    @Test func removalAppliesWhenTheOtherDeviceOnlyEditedADifferentNote() {
        let mac = removing("x", from: doc([x, y]))
        let phoneY = edited(y, at: "2026-12-11T00:00:00Z") { $0.note = "y, edited on the phone" }
        let phone = doc([x, phoneY])
        for (c, o) in [(mac, phone), (phone, mac)] {
            let (merged, report) = NotesMerge.merge(current: c, other: o, base: nil)
            #expect(ids(merged) == ["y"])
            #expect(byID(merged)["y"]?.note == "y, edited on the phone")
            #expect(report.deletionsApplied == 1 && report.deletionsKeptEdited == 0)
        }
    }

    @Test func removedOnBothSidesIsRemovedWithOneRecord() {
        let one = removing("x", from: doc([x, y]), at: "2026-12-10T00:00:00Z")
        let two = removing("x", from: doc([x, y]), at: "2026-12-12T00:00:00Z")
        let (merged, report) = NotesMerge.merge(current: one, other: two, base: nil)
        #expect(ids(merged) == ["y"])
        #expect(merged.removals.count == 1)
        #expect(merged.removals.first?.at == date("2026-12-12T00:00:00Z"))
        #expect(report.deletionsApplied == 0 && report.deletionsKeptEdited == 0)
    }

    @Test func aNoteRestoredBesideItsOwnRecordIsNotReportedAsRemoved() {
        // An older app's Undo puts the note back without dropping its record.
        let record = RemovalRecord(id: "x", at: date("2026-12-10T00:00:00Z"), hash: x.contentHash)
        let restored = doc([x, y], removals: [record])
        let stale = doc([x, y])
        for (c, o) in [(restored, stale), (stale, restored)] {
            let (merged, report) = NotesMerge.merge(current: c, other: o, base: nil)
            #expect(ids(merged) == ["x", "y"], "once, not twice")
            #expect(report.deletionsApplied == 0 && report.deletionsKeptEdited == 0)
            #expect(report.appliedDeletionIDs.isEmpty)
            #expect(merged.removals.isEmpty)
        }
    }

    @Test func removeThenRestoreWhileTheOtherDeviceHoldsTheStaleCopyKeepsOneNote() throws {
        let library = TestLibrary()
        let store = NotesStore()
        let entry = try library.add("Undo")
        try store.upsert(x, in: entry)
        try store.upsert(y, in: entry)
        let stale = try store.document(for: entry)

        let removed = try #require(try store.load(entry).first { $0.id == "x" })
        try store.remove(id: "x", from: entry)
        #expect(try store.document(for: entry).removals.map(\.id) == ["x"])
        try store.upsert(removed, in: entry)             // Undo
        let restored = try store.document(for: entry)
        #expect(restored.removals.isEmpty, "restoring takes the record away")

        for (c, o) in [(restored, stale), (stale, restored)] {
            let (merged, report) = NotesMerge.merge(current: c, other: o, base: nil)
            #expect(ids(merged) == ["x", "y"], "once, not twice")
            #expect(report.deletionsApplied == 0 && report.deletionsKeptEdited == 0)
            #expect(merged.removals.isEmpty)
        }
    }
}

// MARK: - Format and store

@Suite struct RemovalFormatTests {
    let x = note("x", "note x")
    let y = note("y", "note y", fraction: 0.5)

    private func records() -> [RemovalRecord] {
        [
            RemovalRecord(id: "gone-1", at: date("2026-12-01T10:00:00Z"), hash: "0123456789"),
            RemovalRecord(id: "gone<2>", at: date("2026-12-02T10:00:00Z"), hash: "abcdefabcd", lineage: ["1111111111", "2222222222"]),
        ]
    }

    @Test func aFileWithRecordsRoundTripsByteForByte() {
        let document = doc([x, y], removals: records(), trailer: "## My summary\n\nWritten by hand.")
        let text = document.markdown()
        #expect(text.hasSuffix("Written by hand.\n\n\(records()[0].line)\n\(records()[1].line)\n"))
        #expect(!text.contains("<2>"), "angle brackets are escaped inside the comment")
        let parsed = NotesDocument.parse(text)
        #expect(parsed.removals == records())
        #expect(parsed.trailer == "## My summary\n\nWritten by hand.", "the records are not left in the user's text")
        #expect(parsed.markdown() == text)
    }

    @Test func aFileWithoutRecordsIsUnchanged() {
        let text = doc([x, y]).markdown()
        #expect(!text.contains("coreader-removed"))
        #expect(NotesDocument.parse(text).markdown() == text)
    }

    @Test func aRecordFoundAnywhereMovesToTheEnd() {
        let text = doc([x, y], trailer: "after").markdown()
        let moved = text.replacingOccurrences(of: "\nafter\n", with: "\n\(records()[0].line)\nafter\n")
        let parsed = NotesDocument.parse(moved)
        #expect(parsed.removals == [records()[0]])
        #expect(parsed.trailer == "after")
        #expect(parsed.markdown().hasSuffix("after\n\n\(records()[0].line)\n"))
    }

    @Test func aNoteThatLooksLikeARecordStaysANote() {
        let lookalike = note("z", "before\n\(records()[0].line)\nafter")
        let text = doc([lookalike]).markdown()
        let parsed = NotesDocument.parse(text)
        #expect(parsed.removals.isEmpty)
        #expect(parsed.annotations.first?.note == lookalike.note)
        #expect(parsed.markdown() == text)
    }

    @Test func aMalformedRecordLineIsPlainText() {
        let text = doc([x], trailer: "<!-- coreader-removed {not json} -->").markdown()
        let parsed = NotesDocument.parse(text)
        #expect(parsed.removals.isEmpty)
        #expect(parsed.trailer == "<!-- coreader-removed {not json} -->")
    }

    @Test func removeWritesTheRecordInTheSameWriteAndRestoreDropsIt() throws {
        let library = TestLibrary()
        let store = NotesStore()
        let entry = try library.add("Records")
        try store.upsert(x, in: entry)
        try store.upsert(y, in: entry)
        let removed = try #require(try store.load(entry).first { $0.id == "x" })
        try store.remove(id: "x", from: entry, now: date("2026-12-10T10:00:00Z"))

        let text = try String(contentsOf: entry.notesURL, encoding: .utf8)
        #expect(!text.contains("note x"))
        #expect(text.contains(RemovalRecord(id: "x", at: date("2026-12-10T10:00:00Z"), hash: removed.contentHash, lineage: removed.lineage).line))
        // A new store object on the same file sees it: nothing lives in memory.
        #expect(try NotesStore().document(for: entry).removals.map(\.id) == ["x"])
        #expect(try NotesStore().load(entry).map(\.id) == ["y"])

        try store.upsert(removed, in: entry)
        #expect(try NotesStore().document(for: entry).removals.isEmpty)
        #expect(try String(contentsOf: entry.notesURL, encoding: .utf8).contains("coreader-removed") == false)
    }

    @Test func removingAnUnknownIDLeavesAFileWithRecordsAlone() throws {
        let library = TestLibrary()
        let store = NotesStore()
        let entry = try library.add("Hands off")
        try store.upsert(x, in: entry)
        try store.remove(id: "x", from: entry)
        let before = try Data(contentsOf: entry.notesURL)
        try store.remove(id: "nope", from: entry)
        #expect(try store.update(id: "nope", in: entry) { $0.note = "x" } == nil)
        #expect(try Data(contentsOf: entry.notesURL) == before)
    }

    @Test func repeatedIDsAreStillNormalisedWhenRecordsArePresent() throws {
        let copy = Annotation(id: "x", kind: .note, note: "pasted copy", locator: Locator(fraction: 0.1), createdAt: date("2026-12-01T08:00:00Z"))
        let record = RemovalRecord(id: "old", at: date("2026-12-01T00:00:00Z"), hash: "dddddddddd")
        let merged = NotesMerge.merge(current: doc([x, copy], removals: [record]), other: doc([x]), base: nil).merged
        #expect(merged.annotations.count == 2 && Set(merged.annotations.map(\.id)).count == 2)
        #expect(merged.removals == [record])

        let library = TestLibrary()
        let store = NotesStore()
        let entry = try library.add("Dupes and records")
        try Data(doc([x, copy], removals: [record]).markdown().utf8).write(to: entry.notesURL)
        try store.remove(id: "x", from: entry, now: date("2026-12-10T00:00:00Z"))
        let after = try store.document(for: entry)
        #expect(after.annotations.map(\.note) == ["pasted copy"])
        #expect(Set(after.removals.map(\.id)) == ["old", "x"])
    }
}

// MARK: - Long offline

/// Removal records never expire: a device that comes back after a year, or five, must not
/// bring a deleted note back.
@Suite struct RemovalLongOfflineTests {
    let x = note("x", "note x", fraction: 0.1)
    let y = note("y", "note y", fraction: 0.5)
    let removedAt = date("2026-12-10T00:00:00Z")
    let day: TimeInterval = 86_400

    @Test func recordsWrittenFourHundredDaysAgoSurviveLaterWritesAndANewStore() throws {
        let library = TestLibrary()
        let store = NotesStore()
        let entry = try library.add("Long ago")
        let t0 = date("2025-11-01T08:00:00Z")
        try store.upsert(x, in: entry, now: t0)
        try store.upsert(y, in: entry, now: t0)
        try store.remove(id: "x", from: entry, now: t0)

        // Many writes over the next 400+ days, the last one far in the future.
        var clock = t0
        for n in 0..<25 {
            clock = clock.addingTimeInterval(17 * day)
            try store.update(id: "y", in: entry, now: clock) { $0.note = "edit \(n)" }
        }
        #expect(clock.timeIntervalSince(t0) > 400 * day)
        let records = try NotesStore().document(for: entry).removals
        #expect(records.map(\.id) == ["x"])
        #expect(records.first?.at == t0, "the record is as it was written; nothing ages it")
        try store.write(try store.document(for: entry), for: entry, now: clock.addingTimeInterval(5 * 365 * day))
        #expect(try NotesStore().document(for: entry).removals == records)
    }

    @Test func aStaleCopyStaysRemovedAtAnyAge() throws {
        // Age is not an input of the merge at all: the result is the same for any `at`.
        let v2 = edited(x, at: "2026-12-05T00:00:00Z") { $0.note = "note x, edited" }
        for years in [0.0, 1.1, 5.0] {
            let at = removedAt.addingTimeInterval(years * 365 * day)
            let mac = removing("x", from: doc([v2, y]), at: ISODate.string(at))
            for stale in [v2, x] {
                let (merged, report) = NotesMerge.merge(current: mac, other: doc([stale, y]), base: nil)
                #expect(ids(merged) == ["y"])
                #expect(report.deletionsApplied == 1)
            }
        }
    }

    @Test func aFileWrittenWithThePreviousFormatRoundTripsByteForByte() throws {
        // Records as the first version wrote them: lineage, and any `at`, however old.
        let old = [
            RemovalRecord(id: "a1", at: date("2001-02-03T04:05:06Z"), hash: "0123456789", lineage: ["aaaaaaaaaa", "bbbbbbbbbb"]),
            RemovalRecord(id: "a2", at: date("2026-06-10T10:00:00Z"), hash: "abcdefabcd"),
            RemovalRecord(id: "a3", at: date("2026-12-01T10:00:00Z"), hash: "fedcbafedc", lineage: ["cccccccccc"]),
        ]
        let text = doc([x, y], removals: old, trailer: "mine").markdown()
        #expect(NotesDocument.parse(text).markdown() == text)

        let library = TestLibrary()
        let store = NotesStore()
        let entry = try library.add("Previous")
        try Data(text.utf8).write(to: entry.notesURL)
        let parsed = try store.document(for: entry)
        #expect(parsed.removals == old)
        #expect(try store.write(parsed, for: entry, now: parsed.updated ?? Date()) == 3)
        #expect(try NotesStore().document(for: entry).removals == old, "nothing is aged, stripped or dropped")
    }

    // MARK: Forget

    @Test func forgettingIsExplicitAndWritesNothingWhenNothingMatches() throws {
        let library = TestLibrary()
        let store = NotesStore()
        let entry = try library.add("Forget")
        let a = note("a", "note a", fraction: 0.2)
        let b = note("b", "note b", fraction: 0.3)
        let records = [
            RemovalRecord(id: "a", at: date("2025-01-01T00:00:00Z"), hash: a.contentHash),
            RemovalRecord(id: "b", at: date("2026-01-01T00:00:00Z"), hash: b.contentHash),
        ]
        try store.write(doc([x], removals: records), for: entry)
        let before = try Data(contentsOf: entry.notesURL)
        #expect(try store.forgetRemovals(in: entry) { $0.id == "zzz" }.isEmpty)
        #expect(try Data(contentsOf: entry.notesURL) == before)

        #expect(try store.forgetRemovals(in: entry) { $0.at < date("2025-06-01T00:00:00Z") } == ["a"])
        let after = try store.document(for: entry)
        #expect(after.removals.map(\.id) == ["b"])
        #expect(after.annotations.map(\.id) == ["x"], "notes are untouched")

        // The chosen consequence: a device that still holds a forgotten note brings it back,
        // while a record that was kept still stops its note.
        let stale = doc([a, b, x])
        for (c, o) in [(after, stale), (stale, after)] {
            let merged = NotesMerge.merge(current: c, other: o, base: nil).merged
            #expect(ids(merged) == ["a", "x"])
        }
    }
}

// MARK: - Cap crossing

/// Many records are not a problem to solve, only to say: nothing is dropped or weakened,
/// and a book at 5,000 or more is told, with the command that prunes.
@Suite struct RemovalGrowthTests {
    let x = note("x", "note x", fraction: 0.1)
    let y = note("y", "note y", fraction: 0.5)

    /// `count` records of notes that are gone everywhere, one minute apart from `start`.
    private func filler(_ count: Int, from start: Date) -> [RemovalRecord] {
        (0..<count).map {
            RemovalRecord(id: String(format: "n%05d", $0), at: start.addingTimeInterval(Double($0) * 60), hash: "cccccccccc", lineage: ["1111111111", "2222222222"])
        }
    }

    @Test func theWarningNamesTheCountAndThePruningCommandAndOnlyAppearsAtTheThreshold() throws {
        #expect(RemovalRecord.growthWarningCount == 5_000)
        #expect(RemovalRecord.growthWarning(count: 0) == nil)
        #expect(RemovalRecord.growthWarning(count: 4_999) == nil)
        let text = try #require(RemovalRecord.growthWarning(count: 5_012, book: "dune"))
        #expect(text.contains("5,012 removal records"))
        #expect(text.contains("coreader note forget dune --before <date>"))
        #expect(RemovalRecord.growthWarning(count: 5_000) != nil)
    }

    @Test func moreRemovalsOnTopOfFiveThousandDropNothing() throws {
        let library = TestLibrary()
        let store = NotesStore()
        let entry = try library.add("Growing")
        let oldest = RemovalRecord(id: "x", at: date("2020-01-01T00:00:00Z"), hash: x.contentHash, lineage: ["9999999999"])
        let start = filler(5_000, from: date("2026-01-01T00:00:00Z"))
        try store.write(doc([y], removals: [oldest] + start), for: entry)
        for n in 0..<100 { try store.upsert(note("extra\(n)", "note \(n)", fraction: 0.6), in: entry) }
        var count = 0
        for n in 0..<100 { count = try store.remove(id: "extra\(n)", from: entry, now: date("2027-01-01T00:00:00Z").addingTimeInterval(Double(n))) }
        #expect(count == 5_101)

        let stored = try NotesStore().document(for: entry).removals
        #expect(stored.count == 5_101)
        #expect(stored.first?.id == "x" && stored.first?.lineage == ["9999999999"], "the oldest is still there, with its history")
        #expect(stored.filter { !$0.lineage.isEmpty }.count == 5_001, "no lineage was stripped")
        let warning = try #require(RemovalRecord.growthWarning(count: count, book: entry.folder.lastPathComponent))
        #expect(warning.contains("5,101") && warning.contains("coreader note forget"))
    }

    @Test func aStaleCopyOfTheOldestRecordsNoteStaysRemovedAcrossTheThreshold() throws {
        let v1 = x
        let v2 = edited(v1, at: "2026-12-05T00:00:00Z") { $0.note = "note x, edited" }
        let oldest = RemovalRecord(id: "x", at: date("2020-01-01T00:00:00Z"), hash: v2.contentHash, lineage: v2.lineage)
        let mac = doc([y], removals: [oldest] + filler(5_000, from: date("2026-01-01T00:00:00Z")))   // 5,001
        for stale in [v2, v1] {
            for (c, o) in [(mac, doc([stale, y])), (doc([stale, y]), mac)] {
                let (merged, report) = NotesMerge.merge(current: c, other: o, base: nil)
                #expect(ids(merged) == ["y"])
                #expect(report.deletionsApplied == 1 && report.deletionsKeptEdited == 0)
                #expect(merged.removals.count == 5_001)
                #expect(merged.removals.first { $0.id == "x" }?.lineage == v2.lineage)
            }
        }
    }

    @Test func anEditWinsAndTheRecordIsTheOnlyOneToGo() throws {
        let oldest = RemovalRecord(id: "x", at: date("2020-01-01T00:00:00Z"), hash: x.contentHash)
        let mac = doc([y], removals: [oldest] + filler(5_000, from: date("2026-01-01T00:00:00Z")))
        let theirs = doc([edited(x, at: "2026-12-11T00:00:00Z") { $0.note = "x, kept" }, y])
        for (c, o) in [(mac, theirs), (theirs, mac)] {
            let (merged, report) = NotesMerge.merge(current: c, other: o, base: nil)
            #expect(byID(merged)["x"]?.note == "x, kept")
            #expect(report.deletionsKeptEdited == 1 && report.deletionsApplied == 0)
            #expect(merged.removals.count == 5_000)
        }
    }

    @Test func tenThousandRecordsAndHundredsOfNotesMergeQuicklyAndCorrectly() throws {
        let notes = (0..<400).map { note(String(format: "k%03d", $0), "note \($0)", fraction: Double($0) / 400) }
        // Records for the first 100 of those notes (removed here) and 9,900 for notes that are gone everywhere.
        let records = notes.prefix(100).map { RemovalRecord(id: $0.id, at: date("2026-12-10T00:00:00Z"), hash: $0.contentHash) }
            + filler(9_900, from: date("2026-01-01T00:00:00Z"))
        let mac = doc(Array(notes.dropFirst(100)), removals: records)
        let stale = doc(notes)
        let clock = ContinuousClock()
        var result: (merged: NotesDocument, report: MergeReport)?
        let took = clock.measure { result = NotesMerge.merge(current: mac, other: stale, base: nil) }
        let (merged, report) = try #require(result)
        #expect(merged.annotations.count == 300 && merged.removals.count == 10_000)
        #expect(report.deletionsApplied == 100 && report.deletionsKeptEdited == 0)
        #expect(took < .seconds(5), "took \(took)")
        print("merge of 10,000 records and 400 notes took \(took)")
    }

    @Test func parsingAndWritingStayLinearInTheNumberOfRecords() throws {
        func measure(_ count: Int) -> (parse: Duration, write: Duration, text: String) {
            let document = doc([x, y], removals: filler(count, from: date("2026-01-01T00:00:00Z")))
            let clock = ContinuousClock()
            var text = ""
            let write = clock.measure { text = document.markdown() }
            var parsed = NotesDocument(bookID: "", title: "")
            let parse = clock.measure { parsed = NotesDocument.parse(text) }
            #expect(parsed.removals.count == count && parsed.annotations.count == 2)
            #expect(parsed.markdown() == text)
            return (parse, write, text)
        }
        let small = measure(2_500), large = measure(10_000)
        print("parse 2,500: \(small.parse), 10,000: \(large.parse); write 2,500: \(small.write), 10,000: \(large.write)")
        #expect(large.parse < .seconds(5) && large.write < .seconds(5))
        // A quadratic parse would be 16 times slower for 4 times the lines; allow a wide margin.
        #expect(large.parse < small.parse * 10 + .milliseconds(50))
    }
}
