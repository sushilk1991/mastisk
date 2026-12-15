import Foundation
import Testing
@testable import CoreaderKit

@Suite struct AnnotationTimeTests {
    private let oldFormat = Annotation(
        id: "a1b2c3d4e5f6", kind: .highlight, quote: "A passage.", note: "My note.", color: .pink,
        locator: Locator(page: 4, fraction: 0.25, label: "p. 5"), chapter: "One", tags: ["x"], createdAt: date("2026-11-20T08:00:00Z"))

    @Test func filesWithoutUpdatedAtParseAndRoundTripExactly() {
        let document = NotesDocument(bookID: "book-1", title: "T", annotations: [oldFormat], updated: date("2026-11-21T00:00:00Z"))
        let text = document.markdown()
        #expect(!text.contains("updatedAt"))
        let parsed = NotesDocument.parse(text)
        #expect(parsed.annotations == [oldFormat])
        #expect(parsed.annotations[0].updatedAt == nil)
        #expect(parsed.annotations[0].modifiedAt == oldFormat.createdAt)
        #expect(parsed.markdown() == text)
    }

    @Test func updatedAtIsWrittenAfterCreatedAtAndReadBack() {
        var stamped = oldFormat
        stamped.updatedAt = date("2026-11-22T09:30:00Z")
        let text = NotesDocument(bookID: "book-1", title: "T", annotations: [stamped]).markdown()
        #expect(text.contains(#""createdAt":"2026-11-20T08:00:00Z","updatedAt":"2026-11-22T09:30:00Z","tags":["x"]"#))
        let parsed = NotesDocument.parse(text)
        #expect(parsed.annotations == [stamped])
        #expect(parsed.markdown() == text)
    }

    @Test func aCommentCarryingUnknownKeysStillParsesAndTheKeysAreDropped() {
        // What an older app does when it rewrites the file: it reads the keys it knows.
        let line = #"<!-- coreader {"id":"a1b2c3d4e5f6","kind":"note","createdAt":"2026-11-20T08:00:00Z","futureKey":{"x":1}} -->"#
        let text = "---\ntitle: \"T\"\ncoreader_id: book-1\nsource: coreader\n---\n\n# T\n\n\(line)\n\n[0%](coreader://open?book=book-1&a=a1b2c3d4e5f6)\n"
        let parsed = NotesDocument.parse(text)
        #expect(parsed.annotations.map(\.id) == ["a1b2c3d4e5f6"])
        #expect(!parsed.markdown().contains("futureKey"))
    }
}

@Suite struct NotesStoreStampTests {
    let library = TestLibrary()
    let notes = NotesStore()

    private func note(_ id: String) -> Annotation {
        Annotation(id: id, kind: .note, note: "text", locator: Locator(fraction: 0.2), createdAt: date("2026-11-01T00:00:00Z"))
    }

    @Test func upsertAndUpdateStampWholeSeconds() throws {
        let entry = try library.add("Stamped")
        let first = Date(timeIntervalSince1970: 1_800_000_000.75)
        try notes.upsert(note("n1"), in: entry, now: first)
        #expect(try notes.load(entry)[0].updatedAt == Date(timeIntervalSince1970: 1_800_000_000))

        let later = Date(timeIntervalSince1970: 1_800_000_600.25)
        let updated = try #require(try notes.update(id: "n1", in: entry, now: later) { $0.note = "changed" })
        #expect(updated.updatedAt == Date(timeIntervalSince1970: 1_800_000_600))
        #expect(try notes.load(entry)[0] == updated)
    }

    @Test func existingCallSitesStillCompile() throws {
        // The app passes the change as a plain argument, not a trailing closure.
        let entry = try library.add("Call sites")
        try notes.upsert(note("n1"), in: entry)
        let updated = try notes.update(id: "n1", in: entry, { $0.note = "edited" })
        #expect(updated?.note == "edited")
    }

    @Test func stampsAreWrittenToTheFileAndLeaveOtherAnnotationsAlone() throws {
        let entry = try library.add("Two notes")
        try notes.upsert(note("n1"), in: entry, now: date("2026-12-01T10:00:00Z"))
        try notes.upsert(note("n2"), in: entry, now: date("2026-12-02T10:00:00Z"))
        try notes.update(id: "n1", in: entry, now: date("2026-12-03T10:00:00Z")) { $0.color = .blue }
        let loaded = Dictionary(uniqueKeysWithValues: try notes.load(entry).map { ($0.id, $0) })
        #expect(loaded["n1"]?.updatedAt == date("2026-12-03T10:00:00Z"))
        #expect(loaded["n2"]?.updatedAt == date("2026-12-02T10:00:00Z"))
        #expect(try String(contentsOf: entry.notesURL, encoding: .utf8).contains(#""updatedAt":"2026-12-03T10:00:00Z""#))
    }
}

@Suite struct AnnotationLineageTests {
    let library = TestLibrary()
    let notes = NotesStore()

    private func note(_ id: String = "n1", _ text: String = "v1") -> Annotation {
        Annotation(id: id, kind: .note, note: text, locator: Locator(fraction: 0.2), createdAt: date("2026-11-01T00:00:00Z"))
    }

    private func stored(_ entry: BookEntry) throws -> Annotation { try #require(try notes.load(entry).first) }

    @Test func lineageIsWrittenOnlyWhenThereIsSome() throws {
        var annotation = note()
        let plain = NotesDocument(bookID: "b", title: "T", annotations: [annotation]).markdown()
        #expect(!plain.contains("lineage"))
        annotation.lineage = ["aaaaaaaaaa", "bbbbbbbbbb"]
        let text = NotesDocument(bookID: "b", title: "T", annotations: [annotation]).markdown()
        #expect(text.contains(#","lineage":["aaaaaaaaaa","bbbbbbbbbb"]"#))
        let parsed = NotesDocument.parse(text)
        #expect(parsed.annotations == [annotation])
        #expect(parsed.markdown() == text)
    }

    @Test func aHandWrittenLongLineageIsTrimmedToTheNewestTwelve() {
        let many = (1...15).map { String(format: "%010d", $0) }
        let list = many.map { "\"\($0)\"" }.joined(separator: ",")
        let line = "<!-- coreader {\"id\":\"x\",\"lineage\":[\(list)]} -->"
        let parsed = NotesDocument.parse("# T\n\n\(line)\n\n[0%](coreader://open?book=b&a=x)\n")
        #expect(parsed.annotations.first?.lineage == Array(many.suffix(12)))
    }

    @Test func eachChangeAppendsTheHashOfWhatWasInTheFileBefore() throws {
        let entry = try library.add("Chain")
        try notes.upsert(note(), in: entry)
        let v1 = try stored(entry)
        #expect(v1.lineage.isEmpty)

        try notes.update(id: "n1", in: entry) { $0.note = "v2" }
        let v2 = try stored(entry)
        #expect(v2.lineage == [v1.contentHash])

        try notes.update(id: "n1", in: entry) { $0.note = "v3" }
        #expect(try stored(entry).lineage == [v1.contentHash, v2.contentHash])

        // Rewriting the same content changes only the stamp.
        try notes.update(id: "n1", in: entry) { _ in }
        try notes.upsert(try stored(entry), in: entry)
        #expect(try stored(entry).lineage == [v1.contentHash, v2.contentHash])
    }

    @Test func aHandEditInAnotherEditorIsPartOfTheChain() throws {
        let entry = try library.add("Hand edit")
        try notes.upsert(note(), in: entry)
        try notes.update(id: "n1", in: entry) { $0.note = "app edit" }
        let beforeHand = try stored(entry)

        let text = try String(contentsOf: entry.notesURL, encoding: .utf8)
        try text.replacingOccurrences(of: "app edit", with: "typed in Obsidian").write(to: entry.notesURL, atomically: true, encoding: .utf8)
        let handEdited = try stored(entry)
        #expect(handEdited.note == "typed in Obsidian")
        #expect(handEdited.lineage == beforeHand.lineage, "the editor left the comment, and so the lineage, alone")

        try notes.update(id: "n1", in: entry) { $0.note = "app edit again" }
        let after = try stored(entry)
        #expect(after.lineage == beforeHand.lineage + [handEdited.contentHash])
    }

    @Test func aStaleCopyUpsertedOverANewerFileKeepsTheFilesHistory() throws {
        let entry = try library.add("Stale")
        try notes.upsert(note(), in: entry)
        let stale = try stored(entry)
        try notes.update(id: "n1", in: entry) { $0.note = "newer" }
        let newer = try stored(entry)

        try notes.upsert(stale, in: entry)     // an old in-memory copy written back
        let after = try stored(entry)
        #expect(after.note == "v1")
        #expect(after.lineage == [stale.contentHash, newer.contentHash])
    }

    @Test func theContentHashCoversWhatAPersonCanChangeAndNothingElse() {
        let base = note()
        var other = base
        other.updatedAt = date("2026-12-01T00:00:00Z")
        other.lineage = ["zzzzzzzzzz"]
        other.createdAt = date("2020-01-01T00:00:00Z")
        #expect(other.contentHash == base.contentHash)
        #expect(base.contentHash.count == 10)
        let changes: [(inout Annotation) -> Void] = [
            { $0.note = "x" }, { $0.quote = "x" }, { $0.color = .blue }, { $0.tags = ["t"] }, { $0.chapter = "c" },
            { $0.asset = "a.png" }, { $0.locator.fraction = 0.9 }, { $0.kind = .highlight },
        ]
        for change in changes {
            var changed = base
            change(&changed)
            #expect(changed.contentHash != base.contentHash)
        }
    }

    @Test func jsonWithoutLineageStillDecodes() throws {
        var json = try #require(try JSONSerialization.jsonObject(with: try LibraryJSON.encoder().encode(note())) as? [String: Any])
        json.removeValue(forKey: "lineage")
        let decoded = try LibraryJSON.decoder().decode(Annotation.self, from: try JSONSerialization.data(withJSONObject: json))
        #expect(decoded == note())
    }
}

@Suite struct NotesStoreRepeatedIDTests {
    let library = TestLibrary()
    let notes = NotesStore()

    private let original = Annotation(
        id: "d", kind: .highlight, quote: "Original quote", note: "original note", locator: Locator(fraction: 0.2),
        createdAt: date("2026-11-01T00:00:00Z"))
    private let copy = Annotation(
        id: "d", kind: .highlight, quote: "Copy quote", note: "copy note", locator: Locator(fraction: 0.2), tags: ["copy"],
        createdAt: date("2026-11-01T00:00:00Z"), lineage: ["aaaaaaaaaa"])

    /// A book whose notes.md has the same block twice, as after copy and paste in Obsidian.
    private func duplicated(_ title: String, markdown edit: (String) -> String = { $0 }) throws -> BookEntry {
        let entry = try library.add(title)
        let text = NotesDocument(bookID: entry.book.id, title: title, annotations: [original, copy]).markdown()
        try edit(text).write(to: entry.notesURL, atomically: true, encoding: .utf8)
        return entry
    }

    private func bytes(_ entry: BookEntry) throws -> Data { try Data(contentsOf: entry.notesURL) }

    @Test func removingTheIDRemovesTheOriginalAndKeepsTheCopyUnderItsOwnID() throws {
        let entry = try duplicated("Remove")
        try notes.remove(id: "d", from: entry)
        let left = try notes.load(entry)
        #expect(left.count == 1)
        #expect(left[0].id != "d" && left[0].id.count == 12)
        #expect(left[0].quote == "Copy quote" && left[0].note == "copy note" && left[0].tags == ["copy"])
        #expect(left[0].lineage == ["aaaaaaaaaa"], "the copy keeps its own history")
    }

    @Test func updatingTheIDChangesOnlyTheFirstBlockAndRenamesTheCopy() throws {
        let entry = try duplicated("Update")
        let changed = try #require(try notes.update(id: "d", in: entry) { $0.note = "original, edited" })
        #expect(changed.id == "d")
        #expect(changed.lineage == [original.contentHash], "history is taken from the first block, not the copy")

        let loaded = try notes.load(entry)
        #expect(loaded.count == 2)
        let first = try #require(loaded.first { $0.id == "d" })
        let other = try #require(loaded.first { $0.id != "d" })
        #expect(first.note == "original, edited" && first.quote == "Original quote")
        #expect(other.quote == "Copy quote" && other.note == "copy note" && other.tags == ["copy"])
    }

    @Test func upsertTreatsTheIDAsTheFirstBlockToo() throws {
        let entry = try duplicated("Upsert")
        var next = original
        next.note = "replaced"
        try notes.upsert(next, in: entry)
        let loaded = try notes.load(entry)
        #expect(loaded.count == 2)
        #expect(loaded.first { $0.id == "d" }?.note == "replaced")
        #expect(loaded.first { $0.id != "d" }?.quote == "Copy quote")
        #expect(loaded.first { $0.id == "d" }?.lineage == [original.contentHash])
    }

    @Test func textTypedBetweenAndAfterTheBlocksIsKept() throws {
        let entry = try duplicated("Typed") { text in
            // Match on the id part of the link: the book id is only known after `add`.
            let parts = text.components(separatedBy: "&a=d)")
            guard parts.count == 3 else { return text }
            return parts[0] + "&a=d)\n\nTyped after the original.\n" + parts[1] + "&a=d)\n\nTyped after the copy.\n" + parts[2]
                + "\n## My summary\n\nWritten by hand.\n"
        }
        let before = try String(contentsOf: entry.notesURL, encoding: .utf8)
        #expect(before.contains("Typed after the original.") && before.contains("Typed after the copy."))

        try notes.remove(id: "d", from: entry)
        let after = try String(contentsOf: entry.notesURL, encoding: .utf8)
        for text in ["Typed after the original.", "Typed after the copy.", "Written by hand.", "Copy quote", "copy note"] {
            #expect(after.contains(text), "\(text)")
        }
        #expect(!after.contains("Original quote"))
    }

    @Test func aReadNeverWritesAndAnUnknownIDLeavesTheFileAlone() throws {
        let entry = try duplicated("Hands off")
        let before = try bytes(entry)
        _ = try notes.load(entry)
        _ = try notes.document(for: entry)
        #expect(try notes.update(id: "nope", in: entry) { $0.note = "x" } == nil)
        try notes.remove(id: "nope", from: entry)
        #expect(try bytes(entry) == before, "no write, so no rename either")
    }

    @Test func aFileWithoutRepeatsIsNotTouchedByTheNormalisation() throws {
        let entry = try library.add("Clean")
        try notes.upsert(Annotation(id: "a", kind: .note, note: "one", locator: Locator(fraction: 0.1)), in: entry)
        try notes.upsert(Annotation(id: "b", kind: .note, note: "two", locator: Locator(fraction: 0.2)), in: entry)
        let before = try bytes(entry)
        #expect(try notes.update(id: "nope", in: entry) { $0.note = "x" } == nil)
        try notes.remove(id: "nope", from: entry)
        #expect(try bytes(entry) == before)
        try notes.update(id: "a", in: entry) { $0.note = "one, edited" }
        #expect(try notes.load(entry).map(\.id) == ["a", "b"])
        #expect(NotesMerge.uniqueIDs(try notes.document(for: entry)) == (try notes.document(for: entry)))
    }
}
