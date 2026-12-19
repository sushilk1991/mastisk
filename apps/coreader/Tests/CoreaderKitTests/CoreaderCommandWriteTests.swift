import Foundation
import Testing
@testable import CoreaderKit

private struct Fixture {
    let library = TestLibrary()
    let dune: BookEntry
    let thinking: BookEntry

    init() throws {
        var dune = try library.add("Dune", authors: ["Frank Herbert"])
        dune.book.pageCount = 101
        try library.store.save(dune.book, in: dune.folder)
        self.dune = dune
        thinking = try library.add("Thinking, Fast and Slow")
    }

    func run(_ arguments: String..., stdin: String? = nil) -> CoreaderCommand.Output {
        CoreaderCommand(
            library: library.store,
            textStore: BookTextStore(cachesRoot: library.temp.url.appendingPathComponent("Caches")),
            timeZone: TimeZone(identifier: "UTC")!,
            readStandardInput: {
                guard let stdin else {
                    Issue.record("standard input was read without `--note -`")
                    return ""
                }
                return stdin
            }).run(arguments)
    }

    func notes(_ entry: BookEntry) throws -> [Annotation] { try NotesStore().load(entry) }

    func books() throws -> [String: Book] {
        Dictionary(uniqueKeysWithValues: try library.store.allBooks().map { ($0.folder.lastPathComponent, $0.book) })
    }

    /// The id printed by `note add`: `added\t<id>\t<link>`.
    func addedID(_ output: CoreaderCommand.Output) -> String {
        String(output.stdout.split(separator: "\t").dropFirst().first ?? "")
    }

    func json(_ output: CoreaderCommand.Output) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
    }
}

@Suite struct NoteAddCommandTests {
    private let f: Fixture
    init() throws { f = try Fixture() }

    @Test func addsAHighlightWithEveryOption() throws {
        let out = f.run(
            "note", "add", "dune", "--quote", "Fear is the mind-killer.", "--note", "Litany against fear.", "--page", "42",
            "--chapter", "Book One", "--tag", "fear", "--tag", "mantra", "--color", "pink")
        #expect(out.exitCode == 0, Comment(rawValue: out.stderr))
        let id = f.addedID(out)
        #expect(out.stdout == "added\t\(id)\tcoreader://open?book=\(f.dune.book.id)&a=\(id)\n")

        let stored = try #require(try f.notes(f.dune).first)
        #expect(stored.id == id)
        #expect(stored.kind == .highlight)
        #expect(stored.quote == "Fear is the mind-killer.")
        #expect(stored.note == "Litany against fear.")
        #expect(stored.color == .pink)
        #expect(stored.chapter == "Book One")
        #expect(stored.tags == ["fear", "mantra"])
        #expect(stored.locator.page == 41)
        #expect(stored.locator.label == "p. 42")
        #expect(stored.locator.fraction == 0.41, "page 42 of 101, the way the PDF reader computes it")
        #expect(stored.updatedAt != nil)
    }

    @Test func withoutAQuoteItIsANoteOnTheWholeBook() throws {
        let out = f.run("note", "add", "dune", "--note", "Reread the appendix.")
        #expect(out.exitCode == 0)
        let stored = try #require(try f.notes(f.dune).first)
        #expect(stored.kind == .note)
        #expect(stored.quote.isEmpty)
        #expect(stored.color == .yellow)
        #expect(stored.locator == Locator())
    }

    @Test func aBookNamedByWordsAndANoteFromStandardInput() throws {
        let out = f.run("note", "add", "Thinking,", "Fast", "and", "Slow", "--note", "-", stdin: "First line.\n\nSecond paragraph.\n\n")
        #expect(out.exitCode == 0, Comment(rawValue: out.stderr))
        #expect(try f.notes(f.thinking).first?.note == "First line.\n\nSecond paragraph.")
    }

    @Test func jsonShowsTheBookAndTheNoteAsStored() throws {
        let out = f.run("note", "add", "dune", "--quote", "Q", "--tag", "t", "--json")
        let payload = try f.json(out)
        let book = try #require(payload["book"] as? [String: Any])
        let annotation = try #require(payload["annotation"] as? [String: Any])
        #expect(book["slug"] as? String == "dune")
        #expect(annotation["quote"] as? String == "Q")
        #expect(annotation["kind"] as? String == "highlight")
        #expect(annotation["tags"] as? [String] == ["t"])
        #expect(annotation["updatedAt"] as? String != nil)
        #expect((annotation["link"] as? String)?.hasPrefix("coreader://open?book=") == true)
        // `coreader notes --json` reports the same note.
        let listed = try #require(try f.json(f.run("notes", "dune", "--json"))["annotations"] as? [[String: Any]])
        #expect(listed.first?["id"] as? String == annotation["id"] as? String)
    }

    @Test func textTheUserTypedInTheFileSurvivesAnAdd() throws {
        try NotesStore().upsert(Annotation(id: "keep00000000", kind: .note, note: "first", locator: Locator(fraction: 0.1)), in: f.dune)
        var text = try String(contentsOf: f.dune.notesURL, encoding: .utf8)
        text = text.replacingOccurrences(of: "# Dune\n", with: "# Dune\n\nMy own intro, typed in Obsidian.\n")
        text += "\n## My summary\n\nWritten by hand.\n"
        try text.write(to: f.dune.notesURL, atomically: true, encoding: .utf8)

        #expect(f.run("note", "add", "dune", "--note", "second").exitCode == 0)
        let after = try String(contentsOf: f.dune.notesURL, encoding: .utf8)
        #expect(after.contains("My own intro, typed in Obsidian."))
        #expect(after.contains("## My summary\n\nWritten by hand."))
        #expect(try f.notes(f.dune).count == 2)
    }

    @Test func usageErrors() throws {
        func code(_ args: [String], stdin: String? = nil) -> Int32 {
            CoreaderCommand(library: f.library.store, readStandardInput: { stdin ?? "" }).run(args).exitCode
        }
        #expect(code(["note"]) == 2)
        #expect(code(["note", "frobnicate"]) == 2)
        #expect(code(["note", "add"]) == 2, "no book")
        #expect(code(["note", "add", "dune"]) == 2, "nothing to add")
        #expect(code(["note", "add", "dune", "--note", ""]) == 2)
        #expect(code(["note", "add", "dune", "--note", "x", "--page", "0"]) == 2)
        #expect(code(["note", "add", "dune", "--note", "x", "--page", "two"]) == 2)
        #expect(code(["note", "add", "dune", "--note", "x", "--color", "mauve"]) == 2)
        #expect(code(["note", "add", "dune", "--note", "x", "--bogus", "1"]) == 2)
        #expect(code(["note", "add", "dune", "--note", "-"], stdin: "  \n") == 2, "empty stdin")
        let color = f.run("note", "add", "dune", "--note", "x", "--color", "mauve")
        #expect(color.stderr.contains("Use yellow, green, blue, pink or purple."))
        #expect(try f.notes(f.dune).isEmpty, "a refused command writes nothing")
    }

    @Test func anUnknownOrAmbiguousBookFailsWithExitCode1() throws {
        let missing = f.run("note", "add", "no-such-book", "--note", "x")
        #expect(missing.exitCode == 1)
        #expect(missing.stderr.contains("No book matches"))
        let ambiguous = f.run("note", "add", "n", "--note", "x")   // part of both titles
        #expect(ambiguous.exitCode == 1)
        #expect(ambiguous.stderr.contains("matches 2 books"))
        #expect(!FileManager.default.fileExists(atPath: f.dune.notesURL.path))
        #expect(!FileManager.default.fileExists(atPath: f.thinking.notesURL.path))
    }
}

@Suite struct NoteEditAndRemoveCommandTests {
    private let f: Fixture
    let id: String

    init() throws {
        f = try Fixture()
        let out = f.run("note", "add", "dune", "--quote", "Original quote", "--note", "Original note", "--page", "10", "--tag", "a", "--tag", "b")
        id = f.addedID(out)
        try NotesStore().upsert(Annotation(id: "other0000000", kind: .note, note: "untouched", locator: Locator(fraction: 0.9)), in: f.dune)
    }

    private func stored() throws -> Annotation { try #require(try f.notes(f.dune).first { $0.id == id }) }

    @Test func editChangesOnlyWhatIsGiven() throws {
        let before = try stored()
        let out = f.run("note", "edit", "dune", id, "--note", "Better note", "--color", "blue")
        #expect(out.exitCode == 0, Comment(rawValue: out.stderr))
        #expect(out.stdout.hasPrefix("updated\t\(id)\t"))
        let after = try stored()
        #expect(after.note == "Better note")
        #expect(after.color == .blue)
        #expect(after.quote == before.quote)
        #expect(after.locator == before.locator)
        #expect(after.tags == ["a", "b"])
        #expect(after.createdAt == before.createdAt)
        #expect(after.updatedAt != nil)
        #expect(try f.notes(f.dune).first { $0.id == "other0000000" }?.note == "untouched")
    }

    @Test func editQuoteTagsAndStandardInput() throws {
        #expect(f.run("note", "edit", "dune", id, "--quote", "Corrected quote", "--tag", "x", "--tag", "y", "--tag", "x").exitCode == 0)
        var after = try stored()
        #expect(after.quote == "Corrected quote")
        #expect(after.tags == ["x", "y"], "tags are replaced, repeats dropped")

        #expect(f.run("note", "edit", "dune", id, "--note", "-", stdin: "from stdin\n").exitCode == 0)
        after = try stored()
        #expect(after.note == "from stdin")

        #expect(f.run("note", "edit", "dune", id, "--tag", "").exitCode == 0)
        #expect(try stored().tags.isEmpty)
        #expect(f.run("note", "edit", "dune", id, "--note", "").exitCode == 0)
        #expect(try stored().note.isEmpty)
    }

    @Test func editJSONAndABookNamedByWords() throws {
        let out = f.run("note", "edit", "dune", id, "--note", "n2", "--json")
        let annotation = try #require(try f.json(out)["annotation"] as? [String: Any])
        #expect(annotation["note"] as? String == "n2")
        #expect(annotation["id"] as? String == id)
    }

    @Test func editErrors() throws {
        let unknown = f.run("note", "edit", "dune", "nope00000000", "--note", "x")
        #expect(unknown.exitCode == 1)
        #expect(unknown.stderr.contains("No note with id nope00000000"))
        #expect(f.run("note", "edit", "dune", id).exitCode == 2, "nothing to change")
        #expect(f.run("note", "edit", "dune").exitCode == 2, "no id")
        #expect(f.run("note", "edit").exitCode == 2)
        #expect(f.run("note", "edit", "dune", id, "--color", "mauve").exitCode == 2)
        #expect(f.run("note", "edit", "dune", id, "--note", "-", stdin: "").exitCode == 2)
        #expect(f.run("note", "edit", "no-such-book", id, "--note", "x").exitCode == 1)
        #expect(try stored().note == "Original note")
    }

    @Test func removeTakesOutOnlyThatNote() throws {
        let out = f.run("note", "rm", "dune", id)
        #expect(out.exitCode == 0, Comment(rawValue: out.stderr))
        #expect(out.stdout == "removed\t\(id)\n")
        #expect(try f.notes(f.dune).map(\.id) == ["other0000000"])
    }

    @Test func removeJSONAndErrors() throws {
        let missing = f.run("note", "rm", "dune", "nope00000000")
        #expect(missing.exitCode == 1)
        #expect(missing.stderr.contains("No note with id nope00000000"))
        #expect(try f.notes(f.dune).count == 2)
        #expect(f.run("note", "rm", "dune").exitCode == 2)
        #expect(f.run("note", "rm", "dune", id, "--note", "x").exitCode == 2)
        #expect(f.run("note", "rm", "no-such-book", id).exitCode == 1)

        let payload = try f.json(f.run("note", "rm", "dune", id, "--json"))
        #expect(payload["removed"] as? String == id)
        #expect((payload["book"] as? [String: Any])?["slug"] as? String == "dune")
    }
}

@Suite struct BookSetCommandTests {
    private let f: Fixture
    init() throws { f = try Fixture() }

    @Test func setsStatusRatingAndTags() throws {
        let out = f.run("book", "set", "dune", "--status", "reading", "--rating", "4", "--tag", "scifi", "--tag", "classic")
        #expect(out.exitCode == 0, Comment(rawValue: out.stderr))
        #expect(out.stdout == "updated\tdune\treading\t4\tscifi,classic\n")
        let book = try #require(try f.books()["dune"])
        #expect(book.status == .reading)
        #expect(book.rating == 4)
        #expect(book.tags == ["scifi", "classic"])
        #expect(book.id == f.dune.book.id)
        #expect(book.fileName == f.dune.book.fileName)
        #expect(book.pageCount == 101, "everything else in book.json is kept")
        #expect(try f.books()["thinking-fast-and-slow"]?.status == .toRead, "other books are untouched")
    }

    @Test func readRecordsTheFinishDateLikeTheApp() throws {
        #expect(f.run("book", "set", "dune", "--status", "read").exitCode == 0)
        let finished = try #require(try f.books()["dune"]?.finishedAt)
        #expect(abs(finished.timeIntervalSinceNow) < 60)
        // Setting read again keeps the first date; leaving read clears it.
        #expect(f.run("book", "set", "dune", "--status=finished").exitCode == 0)
        #expect(try f.books()["dune"]?.finishedAt == finished)
        #expect(f.run("book", "set", "dune", "--status", "to-read").exitCode == 0)
        #expect(try f.books()["dune"]?.finishedAt == nil)
    }

    @Test func ratingNoneClearsAndTagsCanBeCleared() throws {
        _ = f.run("book", "set", "dune", "--rating", "5", "--tag", "x")
        #expect(f.run("book", "set", "dune", "--rating", "none", "--tag", "").exitCode == 0)
        let book = try #require(try f.books()["dune"])
        #expect(book.rating == nil)
        #expect(book.tags.isEmpty)
    }

    @Test func jsonIsTheSameRecordAsBooks() throws {
        let set = try f.json(f.run("book", "set", "dune", "--rating", "3", "--json"))
        #expect(set["slug"] as? String == "dune")
        #expect(set["rating"] as? Int == 3)
        let listed = try #require(try JSONSerialization.jsonObject(with: Data(f.run("books", "--json").stdout.utf8)) as? [[String: Any]])
        #expect(listed.first { $0["slug"] as? String == "dune" }?["rating"] as? Int == 3)
    }

    @Test func usageErrorsChangeNothing() throws {
        for args in [
            ["book"], ["book", "frobnicate"], ["book", "set"], ["book", "set", "dune"],
            ["book", "set", "dune", "--status", "sideways"], ["book", "set", "dune", "--rating", "9"],
            ["book", "set", "dune", "--rating", "0"], ["book", "set", "dune", "--rating", "high"],
            ["book", "set", "dune", "--rating"], ["book", "set", "dune", "--colour", "x"],
        ] {
            let out = CoreaderCommand(library: f.library.store).run(args)
            #expect(out.exitCode == 2, Comment(rawValue: "\(args)"))
        }
        let unknown = f.run("book", "set", "no-such-book", "--rating", "3")
        #expect(unknown.exitCode == 1)
        #expect(try f.books()["dune"]?.rating == nil)
        #expect(f.run("book", "set", "dune", "--status", "sideways").stderr.contains("Use to-read, reading or read."))
    }

    @Test func helpAndOverviewListTheWriteCommands() {
        let overview = f.run().stdout
        for line in ["  note ", "  book "] { #expect(overview.contains(line)) }
        #expect(f.run("note", "--help").stdout.hasPrefix("Usage: coreader note add"))
        #expect(f.run("book", "--help").stdout.hasPrefix("Usage: coreader book set"))
        #expect(f.run("help", "note").exitCode == 0)
    }
}

@Suite struct NoteRemovedCommandTests {
    private let f: Fixture
    init() throws { f = try Fixture() }

    @Test func removalLeavesARecordThatNoteRemovedLists() throws {
        let id = f.addedID(f.run("note", "add", "dune", "--note", "to be removed"))
        let keep = f.addedID(f.run("note", "add", "dune", "--note", "stays"))
        #expect(f.run("note", "removed", "dune").stderr.contains("No removed notes"))

        #expect(f.run("note", "rm", "dune", id).exitCode == 0)
        let listed = f.run("note", "removed", "dune")
        #expect(listed.exitCode == 0)
        let columns = listed.stdout.trimmingCharacters(in: .newlines).split(separator: "\t").map(String.init)
        #expect(columns.count == 2 && columns[0] == id)
        #expect(ISODate.parse(columns[1]) != nil)

        let object = try JSONSerialization.jsonObject(with: Data(f.run("note", "removed", "dune", "--json").stdout.utf8)) as? [String: Any]
        let json = object?["removed"] as? [[String: Any]]
        #expect(object?["removalCount"] as? Int == 1 && object?["growthWarning"] == nil)
        #expect(json?.count == 1 && json?.first?["id"] as? String == id && json?.first?["removedAt"] as? String == columns[1])
        #expect(try f.notes(f.dune).map(\.id) == [keep])
    }

    @Test func removedSaysHowManyAndForgetIsExplicit() throws {
        let first = f.addedID(f.run("note", "add", "dune", "--note", "one"))
        let second = f.addedID(f.run("note", "add", "dune", "--note", "two"))
        let removal = f.run("note", "rm", "dune", first)
        #expect(removal.stderr.isEmpty, "no warning below the threshold")
        _ = f.run("note", "rm", "dune", second)
        let listed = f.run("note", "removed", "dune")
        #expect(listed.stderr.contains("2 removed notes recorded") && !listed.stderr.contains("growing"))
        #expect(listed.stdout.split(separator: "\n").count == 2)

        #expect(f.run("note", "forget", "dune").exitCode == 2)
        #expect(f.run("note", "forget", "dune", "--before", "not-a-date").exitCode == 2)

        // A dry run says what would happen and changes nothing.
        let dry = f.run("note", "forget", "dune", "--before", "2999-01-01", "--dry-run")
        #expect(dry.exitCode == 0 && dry.stdout.split(separator: "\n").count == 2 && dry.stdout.hasPrefix("would forget\t"))
        #expect(dry.stderr.contains("Would forget 2 removal records") && dry.stderr.contains("can bring them back"))
        #expect(f.run("note", "removed", "dune").stdout == listed.stdout)

        let one = f.run("note", "forget", "dune", first)
        #expect(one.exitCode == 0 && one.stdout == "forgot\t\(first)\n")
        #expect(one.stderr.contains("Forgot 1 removal record") && one.stderr.contains("can bring them back"))
        #expect(f.run("note", "forget", "dune", first).stderr.contains("No matching"))
        let all = f.run("note", "forget", "dune", "--before", "2999-01-01", "--json")
        let object = try JSONSerialization.jsonObject(with: Data(all.stdout.utf8)) as? [String: Any]
        #expect(object?["forgotten"] as? [String] == [second] && object?["count"] as? Int == 1 && object?["dryRun"] as? Bool == false)
        #expect(f.run("note", "removed", "dune").stderr.contains("No removed notes"))
    }

    @Test func aBookWithManyRecordsIsWarnedOnRmAndRemovedAndNothingIsDropped() throws {
        let id = f.addedID(f.run("note", "add", "dune", "--note", "last straw"))
        let records = (0..<RemovalRecord.growthWarningCount).map {
            RemovalRecord(id: "r\($0)", at: date("2026-01-01T00:00:00Z").addingTimeInterval(Double($0)), hash: "aaaaaaaaaa", lineage: ["bbbbbbbbbb"])
        }
        var document = try NotesStore().document(for: f.dune)
        document.removals = records
        try NotesStore().write(document, for: f.dune)

        let removal = f.run("note", "rm", "dune", id)
        #expect(removal.exitCode == 0 && removal.stdout == "removed\t\(id)\n", "stdout and status are as always")
        #expect(removal.stderr.contains("5,001 removal records") && removal.stderr.contains("coreader note forget dune --before <date>"))
        let json = try JSONSerialization.jsonObject(with: Data(f.run("note", "removed", "dune", "--json").stdout.utf8)) as? [String: Any]
        #expect(json?["removalCount"] as? Int == 5_001 && (json?["growthWarning"] as? String)?.contains("5,001") == true)
        #expect(f.run("note", "removed", "dune").stderr.contains("coreader note forget"))
        #expect(try NotesStore().document(for: f.dune).removals.count == 5_001)
    }

    @Test func usageAndErrors() {
        #expect(f.run("note", "removed").exitCode == 2)
        #expect(f.run("note", "removed", "dune", "--bogus").exitCode == 2)
        #expect(f.run("note", "removed", "no-such-book").exitCode == 1)
        #expect(f.run("note", "--help").stdout.contains("coreader note removed <book>"))
    }
}
