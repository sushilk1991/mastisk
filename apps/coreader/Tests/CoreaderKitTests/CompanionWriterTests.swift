import Foundation
import Testing
@testable import CoreaderKit

@Suite struct CompanionBookEditTests {
    func book(_ status: ReadingStatus = .toRead) -> Book {
        Book(title: "T", format: .epub, status: status, fileName: "t.epub")
    }
    let now = date("2026-12-15T10:00:00Z")

    @Test func movingThePositionSetsProgressAndStartsTheBook() {
        let moved = book().recordingPosition(Locator(cfi: "epubcfi(/6/4)", fraction: 0.42, label: "Ch 3"), now: now)
        #expect(moved.progress == 0.42 && moved.location?.cfi == "epubcfi(/6/4)" && moved.status == .reading && moved.lastOpenedAt == now)
    }

    @Test func aFinishedBookStaysFinishedWhenReread() {
        #expect(book(.read).recordingPosition(Locator(fraction: 0.1), now: now).status == .read)
    }

    @Test func aPositionThatIsNotANumberDoesNotResetProgressToGarbage() {
        let moved = book().recordingPosition(Locator(fraction: .nan), now: now)
        #expect(moved.progress == 0 && moved.location?.fraction == 0)
        #expect(book().recordingPosition(Locator(fraction: 7), now: now).progress == 1)
    }

    @Test func aPDFPositionRemembersReadingAsText() throws {
        let text = book().recordingPosition(Locator.pdfPage(4, of: 15, reflowed: true), now: now)
        let back = try LibraryJSON.decoder().decode(Book.self, from: try LibraryJSON.encoder().encode(text))
        #expect(back.location?.page == 4 && back.location?.reflowed == true)
        // Pages are the default: nothing extra is written.
        let pages = try String(decoding: LibraryJSON.encoder().encode(book().recordingPosition(Locator.pdfPage(4, of: 15), now: now)), as: UTF8.self)
        #expect(!pages.contains("reflowed"))
    }

    @Test func statusKeepsTheFirstFinishDate() {
        let first = book().settingStatus(.read, now: now)
        #expect(first.finishedAt == now)
        let later = first.settingStatus(.read, now: now.addingTimeInterval(500))
        #expect(later.finishedAt == now)
        #expect(later.settingStatus(.reading, now: now).finishedAt == nil)
    }

    @Test func ratingsOutsideOneToFiveClear() {
        #expect(book().settingRating(4).rating == 4)
        #expect(book().settingRating(0).rating == nil && book().settingRating(6).rating == nil && book().settingRating(nil).rating == nil)
    }

    @Test func pdfPagesMapToFractions() {
        let l = Locator.pdfPage(4, of: 11)
        #expect(l.page == 4 && l.fraction == 0.4 && l.label == "p. 5")
        #expect(Locator.pdfPage(0, of: 1).fraction == 1 && Locator.pdfPage(-3, of: 10).page == 0)
    }
}

@Suite struct CompanionWriterTests {
    let lib = TestLibrary()
    var writer: LibraryWriter { LibraryWriter(library: lib.store) }
    let now = date("2026-12-15T10:00:00Z")

    @Test func aBookEditStartsFromTheFileNotFromTheCopyInTheScreen() async throws {
        let entry = try lib.add("Dune")
        // The screen holds `entry`; meanwhile another device rated the book.
        try lib.store.save(entry.book.settingRating(5), in: entry.folder)
        let updated = try await writer.updateBook(entry) { $0.settingStatus(.reading, now: now) }
        #expect(updated.book.rating == 5 && updated.book.status == .reading)
        let onDisk = try #require(try lib.store.entry(id: entry.id))
        #expect(onDisk.book.rating == 5 && onDisk.book.status == .reading)
    }

    @Test func anEditCannotMoveTheBooksIdentity() async throws {
        let entry = try lib.add("Dune")
        let updated = try await writer.updateBook(entry) { book in
            var b = book
            b.id = "other"
            b.fileName = "other.epub"
            return b
        }
        #expect(updated.book.id == entry.id && updated.book.fileName == entry.book.fileName)
    }

    @Test func positionsAreWrittenToBookJSON() async throws {
        let entry = try lib.add("Dune")
        try await writer.recordPosition(Locator(cfi: "epubcfi(/6/2)", fraction: 0.25), in: entry, now: now)
        let onDisk = try #require(try lib.store.entry(id: entry.id))
        #expect(onDisk.book.progress == 0.25 && onDisk.book.location?.cfi == "epubcfi(/6/2)" && onDisk.book.status == .reading)
    }

    @Test func aBookWhoseMetadataIsGoneIsReportedNotRecreated() async throws {
        let entry = try lib.add("Dune")
        try FileManager.default.removeItem(at: entry.metadataURL)
        await #expect(throws: CompanionError.bookMissing("Dune")) { try await writer.recordPosition(Locator(fraction: 0.1), in: entry) }
        #expect(!FileManager.default.fileExists(atPath: entry.metadataURL.path))
    }

    @Test func aMetadataFileStillInICloudSaysSoInsteadOfOverwriting() async throws {
        let entry = try lib.add("Dune")
        try FileManager.default.removeItem(at: entry.metadataURL)
        FileManager.default.createFile(atPath: entry.folder.appendingPathComponent(".book.json.icloud").path, contents: Data())
        await #expect(throws: CompanionError.metadataNotDownloaded("Dune")) { try await writer.updateBook(entry) { $0 } }
    }

    @Test func highlightingWritesQuoteAndLocatorToNotesMarkdown() async throws {
        let entry = try lib.add("Dune")
        let selection = SelectionDraft(text: "Fear is\n the   mind-killer.", locator: Locator(cfi: "epubcfi(/6/8)", fraction: 0.3), chapter: "Litany")
        let made = try await writer.highlight(selection, color: .green, in: entry, now: now)
        #expect(made.quote == "Fear is the mind-killer." && made.color == .green && made.chapter == "Litany")
        let loaded = try await writer.annotations(of: entry)
        #expect(loaded.map(\.id) == [made.id] && loaded[0].locator.cfi == "epubcfi(/6/8)")
        let markdown = try String(contentsOf: entry.notesURL, encoding: .utf8)
        #expect(markdown.contains("> Fear is the mind-killer."))
    }

    @Test func highlightingTheSamePassageAgainRecoloursIt() async throws {
        let entry = try lib.add("Dune")
        let selection = SelectionDraft(text: "Fear", locator: Locator(cfi: "epubcfi(/6/8)", fraction: 0.3))
        let first = try await writer.highlight(selection, color: .yellow, in: entry, now: now)
        let second = try await writer.highlight(selection, color: .pink, note: "litany", in: entry, now: now.addingTimeInterval(60))
        #expect(second.id == first.id && second.color == .pink && second.note == "litany")
        let stored = try await writer.annotations(of: entry)
        #expect(stored.count == 1)
    }

    @Test func pdfHighlightsOnTheSamePageAndTextAreTheSameHighlight() async throws {
        let entry = try lib.add("Paper", ext: "pdf")
        let draft = SelectionDraft(text: "a claim", locator: Locator(page: 3, rects: [[1, 2, 3, 4]], fraction: 0.3, label: "p. 4"))
        let a = try await writer.highlight(draft, color: .yellow, in: entry, now: now)
        let b = try await writer.highlight(draft, color: .blue, in: entry, now: now)
        let elsewhere = SelectionDraft(text: "a claim", locator: Locator(page: 4, fraction: 0.4))
        let c = try await writer.highlight(elsewhere, color: .blue, in: entry, now: now)
        #expect(a.id == b.id && c.id != a.id)
    }

    @Test func aNoteEditKeepsTextAddedElsewhereSinceTheListLoaded() async throws {
        let entry = try lib.add("Dune")
        let made = try await writer.highlight(SelectionDraft(text: "Fear", locator: Locator(cfi: "c1", fraction: 0.1)), color: .yellow, in: entry, now: now)
        // Someone adds a note by hand in Obsidian after the phone loaded its list.
        var markdown = try String(contentsOf: entry.notesURL, encoding: .utf8)
        markdown += "\nMy own paragraph below.\n"
        try markdown.write(to: entry.notesURL, atomically: true, encoding: .utf8)
        let changed = try await writer.change(made.id, in: entry, .note("a thought"), now: now.addingTimeInterval(5))
        #expect(changed?.note == "a thought")
        #expect(try String(contentsOf: entry.notesURL, encoding: .utf8).contains("My own paragraph below."))
    }

    @Test func changingAnAnnotationRemovedElsewhereReportsNil() async throws {
        let entry = try lib.add("Dune")
        let changed = try await writer.change("nope", in: entry, .color(.blue))
        #expect(changed == nil)
    }

    @Test func deleteThenUndoBringsTheNoteBackAsItWas() async throws {
        let entry = try lib.add("Dune")
        let made = try await writer.highlight(SelectionDraft(text: "Fear", locator: Locator(cfi: "c1", fraction: 0.1)), color: .purple, note: "keep", in: entry, now: now)
        let removedOrNil = try await writer.remove(made.id, from: entry)
        let removed = try #require(removedOrNil)
        let afterRemoval = try await writer.annotations(of: entry)
        #expect(removed.note == "keep" && afterRemoval.isEmpty)
        try await writer.restore(removed, in: entry, now: now)
        let restored = try await writer.annotations(of: entry)
        let back = try #require(restored.first)
        #expect(back.id == made.id && back.note == "keep" && back.color == .purple && back.quote == "Fear")
        let missing = try await writer.remove("missing", from: entry)
        #expect(missing == nil)
    }

    @Test func aFreeNoteSitsAtTheBooksCurrentPlaceFromTheFile() async throws {
        let entry = try lib.add("Dune")
        try await writer.recordPosition(Locator(cfi: "epubcfi(/6/10)", fraction: 0.6), in: entry, now: now)
        // `entry` still carries the old, empty position.
        let note = try await writer.addNote("check this later", to: entry, now: now)
        #expect(note.kind == .note && note.note == "check this later" && note.locator.cfi == "epubcfi(/6/10)" && note.locator.fraction == 0.6)
    }

    @Test func theNotebookSeesEveryBooksNotesAndNoteQueryCanFilterThem() async throws {
        let dune = try lib.add("Dune"), emma = try lib.add("Emma")
        try await writer.addNote("spice", to: dune, now: now)
        try await writer.highlight(SelectionDraft(text: "Emma Woodhouse", locator: Locator(cfi: "c", fraction: 0.1)), color: .yellow, in: emma, now: now)
        let all = try await writer.allNotes()
        #expect(all.count == 2)
        var query = NotebookQuery()
        query.text = "spice"
        #expect(query.apply(to: all).map(\.entry.book.title) == ["Dune"])
    }

    @Test func writesFromManyTasksNeverLoseOne() async throws {
        let entry = try lib.add("Dune")
        let writer = writer
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<12 {
                group.addTask { _ = try await writer.addNote("note \(i)", to: entry, now: Date()) }
            }
            try await group.waitForAll()
        }
        let all = try await writer.annotations(of: entry)
        #expect(all.count == 12)
    }
}
