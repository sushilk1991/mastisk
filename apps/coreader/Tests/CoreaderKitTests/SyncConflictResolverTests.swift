import Foundation
import Testing
@testable import CoreaderKit

/// Stands in for iCloud's `NSFileVersion`. Real conflict versions cannot be produced in a
/// unit test, so these tests prove the resolver's behaviour against this fake and say
/// nothing about `SystemFileVersions`.
private final class FakeFileVersions: FileVersionProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [String: [ConflictVersion]] = [:]
    private var removedVersions: [ConflictVersion] = []
    /// Runs at the start of `markResolvedAndRemove`, to look at the disk at that moment.
    var beforeRemoval: (@Sendable () -> Void)?
    var failRemoval = false

    var removed: [ConflictVersion] { lock.withLock { removedVersions } }

    func add(_ version: ConflictVersion, to file: URL) {
        lock.withLock { pending[file.path, default: []].append(version) }
    }

    func unresolvedConflicts(of file: URL) -> [ConflictVersion] {
        lock.withLock { pending[file.path] ?? [] }
    }

    struct Refused: Error {}

    func markResolvedAndRemove(_ versions: [ConflictVersion], of file: URL) throws {
        beforeRemoval?()
        if failRemoval { throw Refused() }
        lock.withLock {
            removedVersions += versions
            pending[file.path] = (pending[file.path] ?? []).filter { !versions.contains($0) }
        }
    }
}

private final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private struct Fixture {
    let library = TestLibrary()
    let versions = FakeFileVersions()
    var backupRoot: URL { library.temp.url.appendingPathComponent("Backups", isDirectory: true) }
    let now = date("2026-12-15T10:15:30Z")

    func resolver(at time: Date? = nil, keep: Int = 20) -> ConflictResolver {
        let time = time ?? now
        return ConflictResolver(versions: versions, keepBackups: keep, now: { time })
    }

    /// A conflict version's bytes on disk, registered with the fake.
    @discardableResult
    func conflict(of file: URL, _ data: Data, modified: String = "2026-12-14T09:00:00Z", local: Bool = true) -> ConflictVersion {
        let url = library.temp.url.appendingPathComponent("versions/\(UUID().uuidString)/\(file.lastPathComponent)")
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! data.write(to: url)
        let version = ConflictVersion(url: url, modified: date(modified), deviceName: "iPhone", hasLocalContents: local)
        versions.add(version, to: file)
        return version
    }

    @discardableResult
    func conflict(of file: URL, _ text: String, modified: String = "2026-12-14T09:00:00Z", local: Bool = true) -> ConflictVersion {
        conflict(of: file, Data(text.utf8), modified: modified, local: local)
    }

    func backupFiles(_ area: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: backupRoot.appendingPathComponent(area).path)) ?? []).sorted()
    }
}

private func note(_ id: String, _ text: String, updated: String? = nil, fraction: Double = 0.1) -> Annotation {
    Annotation(
        id: id, kind: .note, note: text, locator: Locator(fraction: fraction), createdAt: date("2026-12-01T00:00:00Z"),
        updatedAt: updated.map(date))
}

private func markdown(_ entry: BookEntry, _ annotations: [Annotation]) -> String {
    NotesDocument(bookID: entry.book.id, title: entry.book.title, annotations: annotations).markdown()
}

@Suite struct ConflictResolverTests {
    private let f = Fixture()
    let notes = NotesStore()

    private func setUpConflict() throws -> (entry: BookEntry, version: ConflictVersion, currentBytes: Data, versionBytes: Data) {
        let entry = try f.library.add("Merge Me")
        try notes.upsert(note("a", "mac text", updated: "2026-12-10T10:00:00Z"), in: entry, now: date("2026-12-10T10:00:00Z"))
        let versionText = markdown(entry, [note("a", "phone text", updated: "2026-12-12T10:00:00Z"), note("b", "only on the phone", fraction: 0.5)])
        let version = f.conflict(of: entry.notesURL, versionText)
        return (entry, version, try Data(contentsOf: entry.notesURL), Data(versionText.utf8))
    }

    @Test func noConflictsMeansNothingToReport() throws {
        let entry = try f.library.add("Calm")
        try notes.upsert(note("a", "x"), in: entry)
        #expect(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot) == nil)
        #expect(f.resolver().resolveAll(in: f.library.store, backupRoot: f.backupRoot).isEmpty)
        #expect(f.backupFiles("calm").isEmpty)
    }

    @Test func mergesAVersionIntoTheCurrentFileAndClearsIt() throws {
        let (entry, version, _, _) = try setUpConflict()
        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        #expect(resolution.outcome == .merged)
        #expect(resolution.versionsMerged == 1)
        #expect(resolution.report.added == 1)
        #expect(resolution.report.textConflictsKeptBoth == 1)

        let loaded = Dictionary(uniqueKeysWithValues: try notes.load(entry).map { ($0.id, $0) })
        #expect(Set(loaded.keys) == ["a", "b"])
        #expect(loaded["a"]?.note.hasPrefix("phone text") == true, "the newer edit leads")
        #expect(loaded["a"]?.note.contains("mac text") == true, "the older edit is kept under a marker")
        #expect(loaded["b"]?.note == "only on the phone")
        #expect(f.versions.removed == [version])
        #expect(f.versions.unresolvedConflicts(of: entry.notesURL).isEmpty)
        // A second run finds nothing to do.
        #expect(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot) == nil)
    }

    @Test func backupsAreOnDiskBeforeAnythingIsRemoved() throws {
        let (entry, _, currentBytes, versionBytes) = try setUpConflict()
        struct Seen: Sendable { var backups: [String] = []; var contents: [Data] = []; var currentFile = "" }
        let seen = Box(Seen())
        let folder = f.backupRoot.appendingPathComponent(entry.folder.lastPathComponent)
        let notesURL = entry.notesURL
        f.versions.beforeRemoval = {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
            seen.value = Seen(
                backups: names, contents: names.compactMap { try? Data(contentsOf: folder.appendingPathComponent($0)) },
                currentFile: (try? String(contentsOf: notesURL, encoding: .utf8)) ?? "")
        }
        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))

        // File names: UTC time, a counter, the file name. Counter 0 is the file before the merge.
        #expect(seen.value.backups == ["20261215T101530Z-00-notes.md", "20261215T101530Z-01-notes.md"])
        #expect(seen.value.contents == [currentBytes, versionBytes])
        #expect(seen.value.currentFile.contains("phone text"), "the merged file was written before removal")
        #expect(resolution.backups.map(\.lastPathComponent) == seen.value.backups)
        #expect(f.backupFiles(entry.folder.lastPathComponent) == seen.value.backups)
    }

    @Test func aCurrentFileThatCannotBeReadIsLeftCompletelyAlone() throws {
        let entry = try f.library.add("Broken")
        let garbage = Data([0xFF, 0xFE, 0x00, 0xC3, 0x28])
        try garbage.write(to: entry.notesURL)
        f.conflict(of: entry.notesURL, markdown(entry, [note("b", "theirs")]))

        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        guard case .leftAlone = resolution.outcome else { Issue.record("expected leftAlone, got \(resolution.outcome)"); return }
        #expect(try Data(contentsOf: entry.notesURL) == garbage)
        #expect(f.versions.removed.isEmpty)
        #expect(f.versions.unresolvedConflicts(of: entry.notesURL).count == 1)
        #expect(!FileManager.default.fileExists(atPath: f.backupRoot.path), "not even a backup folder")
    }

    @Test func anUnparseableBookJSONIsLeftAlone() throws {
        let entry = try f.library.add("Bad JSON")
        let garbage = Data("{ not json".utf8)
        try garbage.write(to: entry.metadataURL)
        f.conflict(of: entry.metadataURL, try LibraryJSON.encoder().encode(entry.book))
        let resolution = try #require(f.resolver().resolveMetadata(of: entry, in: f.library.store, backupRoot: f.backupRoot))
        guard case .leftAlone = resolution.outcome else { Issue.record("expected leftAlone"); return }
        #expect(try Data(contentsOf: entry.metadataURL) == garbage)
        #expect(f.versions.removed.isEmpty)
    }

    @Test func aVersionThatCannotBeReadStaysUnresolvedWhileTheOthersAreMerged() throws {
        let entry = try f.library.add("Mixed")
        try notes.upsert(note("a", "mine"), in: entry)
        let bad = f.conflict(of: entry.notesURL, Data([0xFF, 0xFE, 0xC3, 0x28]), modified: "2026-12-13T00:00:00Z")
        let good = f.conflict(of: entry.notesURL, markdown(entry, [note("b", "theirs", fraction: 0.6)]), modified: "2026-12-14T00:00:00Z")

        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        #expect(resolution.outcome == .merged)
        #expect(resolution.versionsMerged == 1)
        #expect(Set(try notes.load(entry).map(\.id)) == ["a", "b"])
        #expect(f.versions.removed == [good])
        #expect(f.versions.unresolvedConflicts(of: entry.notesURL) == [bad])
        #expect(f.backupFiles(entry.folder.lastPathComponent).count == 2, "current and the one merged version")
    }

    @Test func onlyUnreadableVersionsMeansNothingHappens() throws {
        let entry = try f.library.add("All bad")
        try notes.upsert(note("a", "mine"), in: entry)
        let before = try Data(contentsOf: entry.notesURL)
        f.conflict(of: entry.notesURL, Data([0xFF, 0xFE, 0xC3, 0x28]))
        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        guard case .leftAlone = resolution.outcome else { Issue.record("expected leftAlone"); return }
        #expect(try Data(contentsOf: entry.notesURL) == before)
        #expect(f.versions.removed.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.backupRoot.path))
    }

    @Test func aVersionThatAddsNothingIsRemovedWithoutRewritingTheFile() throws {
        let entry = try f.library.add("Same")
        try notes.upsert(note("a", "mine"), in: entry)
        let bytes = try Data(contentsOf: entry.notesURL)
        f.conflict(of: entry.notesURL, bytes)
        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        #expect(resolution.outcome == .merged)
        #expect(try Data(contentsOf: entry.notesURL) == bytes, "no write, so no new sync traffic")
        #expect(f.versions.removed.count == 1)
    }

    @Test func aFileRewrittenWhileMergingIsNotOverwritten() throws {
        let (entry, _, _, _) = try setUpConflict()
        let store = notes
        // `now` is read after the file was read and before it is written.
        let resolver = ConflictResolver(versions: f.versions, now: {
            try? store.upsert(note("c", "typed meanwhile", fraction: 0.9), in: entry)
            return date("2026-12-15T10:15:30Z")
        })
        let resolution = try #require(resolver.resolveNotes(of: entry, backupRoot: f.backupRoot))
        guard case .leftAlone = resolution.outcome else { Issue.record("expected leftAlone"); return }
        #expect(Set(try notes.load(entry).map(\.id)) == ["a", "c"], "the newer write stands; the merge waits for the next run")
        #expect(f.versions.removed.isEmpty)
    }

    @Test func versionsThatWillNotBeRemovedAreReportedAfterTheMergeIsWritten() throws {
        let (entry, _, _, _) = try setUpConflict()
        f.versions.failRemoval = true
        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        guard case .versionsNotCleared = resolution.outcome else { Issue.record("expected versionsNotCleared"); return }
        #expect(Set(try notes.load(entry).map(\.id)) == ["a", "b"])
        // Merging the same version again is harmless.
        f.versions.failRemoval = false
        _ = f.resolver(at: date("2026-12-15T10:16:00Z")).resolveNotes(of: entry, backupRoot: f.backupRoot)
        #expect(Set(try notes.load(entry).map(\.id)) == ["a", "b"])
        #expect(try notes.load(entry).first { $0.id == "a" }?.note.components(separatedBy: "mac text").count == 2, "no duplicated text")
    }

    @Test func backupsArePrunedToTheNewestPerFileName() throws {
        let entry = try f.library.add("Pruned")
        try notes.upsert(note("a", "v0"), in: entry)
        let slug = entry.folder.lastPathComponent
        // One book.json conflict early on: it must not count against the notes.md backups.
        f.conflict(of: entry.metadataURL, try LibraryJSON.encoder().encode(entry.book))
        _ = try #require(f.resolver(at: date("2026-12-15T09:00:00Z"), keep: 3).resolveMetadata(of: entry, in: f.library.store, backupRoot: f.backupRoot))

        var lastRun: [URL] = []
        for run in 1...5 {
            f.conflict(of: entry.notesURL, markdown(entry, [note("a", "v0"), note("n\(run)", "run \(run)", fraction: 0.1 * Double(run))]))
            let time = date("2026-12-15T10:00:0\(run)Z")
            lastRun = try #require(f.resolver(at: time, keep: 3).resolveNotes(of: entry, backupRoot: f.backupRoot)).backups
        }
        let files = f.backupFiles(slug)
        let noteBackups = files.filter { $0.hasSuffix("-notes.md") }
        #expect(noteBackups.count == 3)
        #expect(noteBackups == ["20261215T100004Z-01-notes.md", "20261215T100005Z-00-notes.md", "20261215T100005Z-01-notes.md"])
        #expect(Set(lastRun.map(\.lastPathComponent)).isSubset(of: Set(files)), "this run's own backups are never pruned")
        #expect(files.filter { $0.hasSuffix("-book.json") }.count == 2)
    }

    @Test func twoResolutionsInTheSameSecondDoNotOverwriteEachOthersBackups() throws {
        let entry = try f.library.add("Quick")
        try notes.upsert(note("a", "v0"), in: entry)
        for run in 1...2 {
            f.conflict(of: entry.notesURL, markdown(entry, [note("a", "v0"), note("n\(run)", "x", fraction: 0.1 * Double(run))]))
            _ = f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot)
        }
        #expect(f.backupFiles(entry.folder.lastPathComponent).count == 4)
    }

    // MARK: Versions that are not what they seem

    private func skippedReasons(_ resolution: ConflictResolver.Resolution) -> [String] { resolution.skipped.map(\.reason) }

    @Test func aVersionNotDownloadedYetIsNeitherMergedNorRemoved() throws {
        let entry = try f.library.add("Not here yet")
        try notes.upsert(note("a", "mine"), in: entry)
        let before = try Data(contentsOf: entry.notesURL)
        // iCloud may hand over a stub for a version it has not downloaded: here, valid-looking bytes.
        let stub = f.conflict(of: entry.notesURL, markdown(entry, [note("b", "theirs", fraction: 0.6)]), local: false)

        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        guard case .leftAlone = resolution.outcome else { Issue.record("expected leftAlone"); return }
        #expect(resolution.skipped.map(\.version) == [stub])
        #expect(skippedReasons(resolution).first?.contains("not on this device") == true)
        #expect(try Data(contentsOf: entry.notesURL) == before)
        #expect(f.versions.removed.isEmpty)
        #expect(f.versions.unresolvedConflicts(of: entry.notesURL) == [stub], "still there to retry")
        #expect(!FileManager.default.fileExists(atPath: f.backupRoot.path))
    }

    @Test func emptyAndForeignVersionsAreSkippedWhileAGoodOneStillMerges() throws {
        let entry = try f.library.add("Mixed bag")
        try notes.upsert(note("a", "mine"), in: entry)
        let empty = f.conflict(of: entry.notesURL, Data(), modified: "2026-12-10T00:00:00Z")
        let blank = f.conflict(of: entry.notesURL, "\n  \n", modified: "2026-12-11T00:00:00Z")
        let foreign = f.conflict(of: entry.notesURL, NotesDocument(bookID: "some-other-book", title: "Other", annotations: [note("z", "not ours")]).markdown(), modified: "2026-12-12T00:00:00Z")
        let stub = f.conflict(of: entry.notesURL, markdown(entry, [note("s", "stub")]), modified: "2026-12-13T00:00:00Z", local: false)
        let good = f.conflict(of: entry.notesURL, markdown(entry, [note("b", "theirs", fraction: 0.6)]), modified: "2026-12-14T00:00:00Z")

        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        #expect(resolution.outcome == .merged)
        #expect(resolution.versionsMerged == 1)
        #expect(Set(resolution.skipped.map(\.version)) == [empty, blank, foreign, stub])
        #expect(Set(try notes.load(entry).map(\.id)) == ["a", "b"], "nothing from the skipped versions")
        #expect(f.versions.removed == [good])
        #expect(Set(f.versions.unresolvedConflicts(of: entry.notesURL)) == [empty, blank, foreign, stub])
        #expect(f.backupFiles(entry.folder.lastPathComponent).count == 2, "backups only for what was merged")
    }

    @Test func aVersionWithOurFrontMatterButNoNotesIsARealEmptyDocumentAndMerges() throws {
        // The other device deleted every note: that is an edit, not a stub.
        let entry = try f.library.add("Cleared")
        try notes.upsert(note("a", "mine"), in: entry)
        f.conflict(of: entry.notesURL, markdown(entry, []))
        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        #expect(resolution.outcome == .merged)
        #expect(resolution.skipped.isEmpty)
        #expect(try notes.load(entry).map(\.id) == ["a"], "without a common ancestor a deletion cannot be told, so nothing is lost")
        #expect(f.versions.removed.count == 1)
    }

    @Test func aVersionWithoutFrontMatterButWithNotesIsAccepted() throws {
        let entry = try f.library.add("Bare")
        try notes.upsert(note("a", "mine"), in: entry)
        let bare = markdown(entry, [note("b", "typed in a plain editor", fraction: 0.5)])
        let body = bare.components(separatedBy: "\n---\n").last ?? bare   // drop the front matter
        f.conflict(of: entry.notesURL, body)
        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        #expect(resolution.outcome == .merged)
        #expect(Set(try notes.load(entry).map(\.id)) == ["a", "b"])
    }

    @Test func anEmptyBookJSONVersionIsSkippedToo() throws {
        let entry = try f.library.add("Meta")
        let before = try Data(contentsOf: entry.metadataURL)
        f.conflict(of: entry.metadataURL, Data())
        let resolution = try #require(f.resolver().resolveMetadata(of: entry, in: f.library.store, backupRoot: f.backupRoot))
        guard case .leftAlone = resolution.outcome else { Issue.record("expected leftAlone"); return }
        #expect(resolution.skipped.count == 1)
        #expect(try Data(contentsOf: entry.metadataURL) == before)
        #expect(f.versions.removed.isEmpty)
    }

    @Test func aOneSidedEditAcrossDevicesMergesWithoutAMarker() throws {
        let entry = try f.library.add("Lineage")
        // This Mac still has the original; the phone's version descends from it.
        try notes.upsert(note("a", "original"), in: entry)
        let original = try #require(try notes.load(entry).first)
        var phone = original
        phone.note = "edited on the phone"
        phone.recordAncestor(original)
        // The phone's stamp is OLDER than the Mac's: clocks must not decide.
        phone.updatedAt = date("2026-01-01T00:00:00Z")
        f.conflict(of: entry.notesURL, markdown(entry, [phone]))

        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        #expect(resolution.outcome == .merged)
        #expect(resolution.report.textConflictsKeptBoth == 0 && resolution.report.fieldConflicts == 0)
        #expect(try notes.load(entry).first?.note == "edited on the phone")

        // And the other way round: the Mac is ahead, the phone's version is the stale one.
        f.conflict(of: entry.notesURL, markdown(entry, [original]))
        _ = f.resolver(at: date("2026-12-15T10:16:00Z")).resolveNotes(of: entry, backupRoot: f.backupRoot)
        #expect(try notes.load(entry).first?.note == "edited on the phone", "a stale copy never wins back")
    }

    @Test func resolveAllCoversNotesBookJSONAndTheLibraryFiles() throws {
        let one = try f.library.add("First Book")
        let two = try f.library.add("Second Book", contents: "other")
        let calm = try f.library.add("Calm Book", contents: "calm")
        _ = calm
        try notes.upsert(note("a", "mine"), in: one)
        f.conflict(of: one.notesURL, markdown(one, [note("b", "theirs", fraction: 0.7)]))

        var newer = two.book
        newer.lastOpenedAt = date("2026-12-14T00:00:00Z")
        newer.secondsRead = 5_000
        newer.status = .read
        f.conflict(of: two.metadataURL, try LibraryJSON.encoder().encode(newer))

        let root = f.library.store.root
        let reviewStore = ReviewStore(libraryRoot: root)
        try reviewStore.save(ReviewState(items: ["x": .init(interval: 1, due: date("2026-12-10T00:00:00Z"), reviews: 1, lastReviewed: date("2026-12-09T00:00:00Z"))]))
        let theirReview = f.library.temp.url.appendingPathComponent("their-review.json")
        try LibraryJSONFile.save(ReviewState(items: ["y": .init(interval: 3, due: date("2026-12-20T00:00:00Z"), reviews: 1, lastReviewed: date("2026-12-12T00:00:00Z"))]), to: theirReview)
        f.conflict(of: reviewStore.fileURL, try Data(contentsOf: theirReview))

        let logStore = ReadingLogStore(libraryRoot: root)
        try logStore.save(ReadingLog(days: ["2026-12-01": .init(seconds: 100, books: ["a"])]))
        let theirLog = f.library.temp.url.appendingPathComponent("their-log.json")
        try LibraryJSONFile.save(ReadingLog(days: ["2026-12-02": .init(seconds: 200, books: ["b"])]), to: theirLog)
        f.conflict(of: logStore.fileURL, try Data(contentsOf: theirLog))

        let resolutions = f.resolver().resolveAll(in: f.library.store, backupRoot: f.backupRoot)
        #expect(Set(resolutions.map(\.file.lastPathComponent)) == ["notes.md", "book.json", "review.json", "reading-log.json"])
        #expect(resolutions.allSatisfy { $0.outcome == .merged })

        #expect(Set(try notes.load(one).map(\.id)) == ["a", "b"])
        let books = Dictionary(uniqueKeysWithValues: try f.library.store.allBooks().map { ($0.book.title, $0.book) })
        #expect(books["Second Book"]?.status == .read)
        #expect(books["Second Book"]?.secondsRead == 5_000)
        #expect(books["Second Book"]?.id == two.book.id)
        #expect(Set(reviewStore.load().items.keys) == ["x", "y"])
        #expect(Set(logStore.load().days.keys) == ["2026-12-01", "2026-12-02"])

        #expect(f.backupFiles("first-book").count == 2)
        #expect(f.backupFiles("second-book").count == 2)
        #expect(f.backupFiles("calm-book").isEmpty)
        #expect(f.backupFiles("_library").count == 4)
    }
}

// MARK: - Removals through the resolver

@Suite struct ResolverRemovalTests {
    private let f = Fixture()
    private let notes = NotesStore()
    private let t0 = date("2026-12-01T08:00:00Z")

    private func seed(_ title: String) throws -> BookEntry {
        let entry = try f.library.add(title)
        for (n, id) in ["x", "y", "z", "w"].enumerated() {
            try notes.upsert(note(id, "note \(id)", fraction: 0.2 * Double(n)), in: entry, now: t0)
        }
        return entry
    }

    private func versionText(_ entry: BookEntry, _ document: NotesDocument) -> String {
        var document = document
        document.bookID = entry.book.id
        document.title = entry.book.title
        return document.markdown()
    }

    private func backupText(_ entry: BookEntry) -> String {
        let folder = f.backupRoot.appendingPathComponent(entry.folder.lastPathComponent)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        return names.map { (try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8)) ?? "" }.joined(separator: "\n=====\n")
    }

    // 1. Stale version
    @Test func aStaleVersionDoesNotBringBackARemovedNoteAndASecondRunChangesNothing() throws {
        let entry = try seed("Stale")
        let stale = try String(contentsOf: entry.notesURL, encoding: .utf8)
        try notes.remove(id: "x", from: entry, now: date("2026-12-10T10:00:00Z"))
        f.conflict(of: entry.notesURL, stale)
        f.versions.failRemoval = true          // iCloud refuses to drop the version this time

        let first = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        guard case .versionsNotCleared = first.outcome else { Issue.record("expected versionsNotCleared"); return }
        #expect(first.removedNoteIDs == ["x"])
        #expect(first.report.deletionsApplied == 1)
        #expect(try notes.load(entry).map(\.id) == ["y", "z", "w"])
        #expect(try notes.document(for: entry).removals.map(\.id) == ["x"])
        let written = try Data(contentsOf: entry.notesURL)

        f.versions.failRemoval = false
        let second = try #require(f.resolver(at: date("2026-12-15T10:16:00Z")).resolveNotes(of: entry, backupRoot: f.backupRoot))
        #expect(second.outcome == .merged)
        #expect(try Data(contentsOf: entry.notesURL) == written, "the same version merged again changes nothing")
        #expect(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot) == nil)
    }

    @Test func theDroppedNoteIsInABackupWrittenInTheSameRun() throws {
        let entry = try seed("Recoverable")
        let stale = try String(contentsOf: entry.notesURL, encoding: .utf8)
        try notes.remove(id: "x", from: entry)
        f.conflict(of: entry.notesURL, stale)
        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        #expect(resolution.removedNoteIDs == ["x"])
        #expect(try notes.load(entry).allSatisfy { $0.id != "x" })

        let backups = try resolution.backups.map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(backups.count == 2)
        #expect(backups[1].contains("note x"), "the version that still had it")
        #expect(!backups[0].contains("note x"), "the file as it was before the merge had already lost it")
        #expect(backups.allSatisfy { !$0.isEmpty })
    }

    // 3. Offline: several pending versions in one run
    @Test func aChainOfPendingVersionsEachFollowsItsRule() throws {
        let entry = try seed("Offline")
        let s0 = try notes.document(for: entry)
        try notes.remove(id: "x", from: entry, now: date("2026-12-10T10:00:00Z"))      // this device removed x

        // B, offline for a while: (1) a stale copy, (2) an edit of y, (3) its own removal of z.
        var edit = s0
        let y = try #require(edit.annotations.first { $0.id == "y" })
        edit.annotations[edit.annotations.firstIndex { $0.id == "y" }!] = {
            var next = y
            next.note = "y, edited by B"
            next.updatedAt = date("2026-12-11T00:00:00Z")
            next.recordAncestor(y)
            return next
        }()
        var removedZ = s0
        let z = try #require(removedZ.annotations.first { $0.id == "z" })
        removedZ.annotations.removeAll { $0.id == "z" }
        removedZ.removals.append(RemovalRecord(id: "z", at: date("2026-12-12T00:00:00Z"), hash: z.contentHash, lineage: z.lineage))

        f.conflict(of: entry.notesURL, versionText(entry, s0), modified: "2026-12-11T00:00:00Z")
        f.conflict(of: entry.notesURL, versionText(entry, edit), modified: "2026-12-12T00:00:00Z")
        f.conflict(of: entry.notesURL, versionText(entry, removedZ), modified: "2026-12-13T00:00:00Z")

        let resolutions = f.resolver().resolveAll(in: f.library.store, backupRoot: f.backupRoot)
        let resolution = try #require(resolutions.first)
        #expect(resolutions.count == 1 && resolution.outcome == .merged && resolution.versionsMerged == 3)

        let final = try notes.document(for: entry)
        #expect(final.annotations.map(\.id).sorted() == ["w", "y"])
        #expect(final.annotations.first { $0.id == "y" }?.note == "y, edited by B")
        #expect(final.annotations.first { $0.id == "w" } == s0.annotations.first { $0.id == "w" }, "an untouched note is untouched")
        #expect(Set(final.removals.map(\.id)) == ["x", "z"])
        #expect(Set(resolution.removedNoteIDs) == ["x", "z"])
        #expect(resolution.report.deletionsKeptEdited == 0)

        // Every dropped note is in a backup of this run.
        let backups = backupText(entry)
        #expect(backups.contains("note x") && backups.contains("note z"))
        #expect(f.versions.removed.count == 3)
    }

    @Test func aVersionWithAnEditedCopyOfARemovedNoteKeepsTheEdit() throws {
        let entry = try seed("Edited")
        let s0 = try notes.document(for: entry)
        try notes.remove(id: "x", from: entry, now: date("2026-12-10T10:00:00Z"))
        var theirs = s0
        let index = try #require(theirs.annotations.firstIndex { $0.id == "x" })
        let before = theirs.annotations[index]
        theirs.annotations[index].note = "x, worth keeping after all"
        theirs.annotations[index].updatedAt = date("2026-12-11T00:00:00Z")
        theirs.annotations[index].recordAncestor(before)
        f.conflict(of: entry.notesURL, versionText(entry, theirs))

        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        #expect(resolution.report.deletionsKeptEdited == 1 && resolution.removedNoteIDs.isEmpty)
        #expect(try notes.load(entry).first { $0.id == "x" }?.note == "x, worth keeping after all")
        #expect(try notes.document(for: entry).removals.isEmpty)
    }

    // 4. Restart
    @Test func aWriteThatFailsLeavesVersionsAndFileAloneAndTheRerunCompletes() throws {
        let entry = try seed("Interrupted")
        var theirs = try notes.document(for: entry)      // still has x; also has a note only it has
        try notes.remove(id: "x", from: entry, now: date("2026-12-10T10:00:00Z"))
        theirs.annotations.append(note("extra", "added on the other device", fraction: 0.95))
        let version = f.conflict(of: entry.notesURL, versionText(entry, theirs))
        let before = try Data(contentsOf: entry.notesURL)

        // A folder that cannot be written to makes the atomic write fail, after the backups.
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: entry.folder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.folder.path) }
        let failed = try #require(f.resolver(at: date("2026-12-15T11:00:00Z")).resolveNotes(of: entry, backupRoot: f.backupRoot))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.folder.path)

        guard case .leftAlone(let reason) = failed.outcome else { Issue.record("expected leftAlone, got \(failed.outcome)"); return }
        #expect(reason.contains("write"), "\(reason)")
        #expect(failed.backups.count == 2, "the backups were made before the failed write")
        #expect(try Data(contentsOf: entry.notesURL) == before, "the file is untouched")
        #expect(f.versions.unresolvedConflicts(of: entry.notesURL) == [version], "the version is still there")
        #expect(f.versions.removed.isEmpty)

        let rerun = try #require(f.resolver(at: date("2026-12-15T11:05:00Z")).resolveNotes(of: entry, backupRoot: f.backupRoot))
        #expect(rerun.outcome == .merged)
        #expect(rerun.removedNoteIDs == ["x"])
        #expect(Set(try notes.load(entry).map(\.id)) == ["y", "z", "w", "extra"])
        #expect(try notes.document(for: entry).removals.map(\.id) == ["x"])
        #expect(f.versions.unresolvedConflicts(of: entry.notesURL).isEmpty)
    }

    @Test func aRecordWithNoLineageErrsTowardKeepingTheNote() throws {
        let entry = try f.library.add("Old format")
        // Written by hand or by an app that did not know lineage: record present, no lineage.
        let removedVersion = note("x", "the version that was removed")
        let record = RemovalRecord(id: "x", at: date("2026-12-10T00:00:00Z"), hash: removedVersion.contentHash)
        let current = NotesDocument(bookID: entry.book.id, title: entry.book.title, annotations: [note("y", "note y")], removals: [record])
        try NotesStore().write(current, for: entry, now: date("2026-12-11T00:00:00Z"))
        f.conflict(of: entry.notesURL, markdown(entry, [note("x", "an older version of x"), note("y", "note y")]))

        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        #expect(resolution.report.deletionsKeptEdited == 1 && resolution.report.deletionsApplied == 0)
        #expect(try notes.load(entry).map(\.id).sorted() == ["x", "y"])
    }
}

// MARK: - Long offline

/// A device that was offline for a year or five. Removal records never expire, so none of
/// these depend on how old the conflict version is.
@Suite struct ResolverLongOfflineTests {
    private let f = Fixture()
    private let notes = NotesStore()
    private let t0 = date("2026-12-01T08:00:00Z")
    private let removedAt = date("2026-12-10T10:00:00Z")

    private func seed(_ title: String) throws -> BookEntry {
        let entry = try f.library.add(title)
        for (n, id) in ["x", "y", "w"].enumerated() {
            try notes.upsert(note(id, "note \(id)", fraction: 0.3 * Double(n)), in: entry, now: t0)
        }
        return entry
    }

    /// Resolves with a conflict version last written `days` before the run.
    private func run(_ entry: BookEntry, version text: String, offline days: Double) throws -> ConflictResolver.Resolution {
        let runAt = removedAt.addingTimeInterval(days * 86_400)
        f.conflict(of: entry.notesURL, text, modified: ISODate.string(runAt.addingTimeInterval(-days * 86_400)))
        return try #require(f.resolver(at: runAt).resolveNotes(of: entry, backupRoot: f.backupRoot))
    }

    private func backups(_ resolution: ConflictResolver.Resolution) throws -> [String] {
        try resolution.backups.map { try String(contentsOf: $0, encoding: .utf8) }
    }

    @Test(arguments: [400.0, 1825.0]) func anUnchangedStaleCopyStaysRemoved(days: Double) throws {
        let entry = try seed("Unchanged \(Int(days)) days")
        let stale = try String(contentsOf: entry.notesURL, encoding: .utf8)
        try notes.remove(id: "x", from: entry, now: removedAt)

        let resolution = try run(entry, version: stale, offline: days)
        #expect(resolution.outcome == .merged)
        #expect(resolution.report.deletionsApplied == 1 && resolution.removedNoteIDs == ["x"])
        #expect(try notes.load(entry).map(\.id) == ["y", "w"])
        #expect(try notes.document(for: entry).removals.map(\.id) == ["x"], "and it still stops the next one")
        let saved = try backups(resolution)
        #expect(saved.count == 2 && saved[1].contains("note x"), "the dropped note's text is in this run's backup")
    }

    @Test(arguments: [400.0, 1825.0]) func anOlderAncestorOfTheRemovedVersionStaysRemoved(days: Double) throws {
        let entry = try seed("Ancestor \(Int(days)) days")
        let stale = try String(contentsOf: entry.notesURL, encoding: .utf8)      // v1
        try notes.update(id: "x", in: entry, now: date("2026-12-05T00:00:00Z")) { $0.note = "note x, edited" }   // v2
        try notes.remove(id: "x", from: entry, now: removedAt)

        let resolution = try run(entry, version: stale, offline: days)
        #expect(resolution.report.deletionsApplied == 1 && resolution.report.deletionsKeptEdited == 0)
        #expect(try notes.load(entry).map(\.id) == ["y", "w"])
        #expect(try backups(resolution).last?.contains("note x") == true)
    }

    @Test(arguments: [400.0, 1825.0]) func aCopyEditedBeforeGoingQuietWins(days: Double) throws {
        let entry = try seed("Edited \(Int(days)) days")
        var theirs = try notes.document(for: entry)
        try notes.remove(id: "x", from: entry, now: removedAt)
        let index = try #require(theirs.annotations.firstIndex { $0.id == "x" })
        let before = theirs.annotations[index]
        theirs.annotations[index].note = "x, edited on the old device"
        theirs.annotations[index].updatedAt = date("2026-12-09T00:00:00Z")
        theirs.annotations[index].recordAncestor(before)
        theirs.bookID = entry.book.id
        theirs.title = entry.book.title

        let resolution = try run(entry, version: theirs.markdown(), offline: days)
        #expect(resolution.report.deletionsKeptEdited == 1 && resolution.report.deletionsApplied == 0)
        #expect(try notes.load(entry).first { $0.id == "x" }?.note == "x, edited on the old device")
        #expect(try notes.document(for: entry).removals.isEmpty, "the record goes with the removal it undid")
        #expect(try backups(resolution).count == 2, "both versions are in backups")
    }

    @Test(arguments: [400.0, 1825.0]) func aNoteWrittenOfflineThatCurrentNeverSawIsKept(days: Double) throws {
        // This is why a time horizon would be unsafe. A note found only in a stale version
        // is either "removed long ago" or "written offline and never synced", and nothing
        // in the file tells which. With no record for it, it must be kept.
        let entry = try seed("Offline write \(Int(days)) days")
        var theirs = try notes.document(for: entry)
        theirs.annotations.append(note("lonely", "written on a plane, never synced", fraction: 0.95))
        try notes.remove(id: "x", from: entry, now: removedAt)

        let resolution = try run(entry, version: theirs.markdown(), offline: days)
        #expect(try notes.load(entry).map(\.id).sorted() == ["lonely", "w", "y"])
        #expect(resolution.removedNoteIDs == ["x"], "the removed note is still dropped; the unseen one is not")
        #expect(resolution.report.deletionsKeptEdited == 0)
    }
}

// MARK: - Cap crossing through the resolver

@Suite struct ResolverCapCrossingTests {
    private let f = Fixture()
    private let notes = NotesStore()

    private func filler(_ count: Int) -> [RemovalRecord] {
        (0..<count).map {
            RemovalRecord(id: String(format: "n%05d", $0), at: date("2026-01-01T00:00:00Z").addingTimeInterval(Double($0) * 60), hash: "cccccccccc", lineage: ["1111111111"])
        }
    }

    /// A book whose file holds 5,001 records, the removed note's being the oldest.
    private func book(_ title: String, removed record: RemovalRecord, keeping y: Annotation) throws -> BookEntry {
        let entry = try f.library.add(title)
        let document = NotesDocument(bookID: entry.book.id, title: entry.book.title, annotations: [y], removals: [record] + filler(5_000))
        try notes.write(document, for: entry, now: date("2026-12-01T00:00:00Z"))
        return entry
    }

    private func version(_ entry: BookEntry, _ annotations: [Annotation]) -> String {
        NotesDocument(bookID: entry.book.id, title: entry.book.title, annotations: annotations).markdown()
    }

    @Test func anUnchangedAndAnAncestorCopyStayRemovedWith5001RecordsAndAllRecordsStay() throws {
        let v1 = note("x", "note x")
        var v2 = v1
        v2.note = "note x, edited"
        v2.updatedAt = date("2026-12-05T00:00:00Z")
        v2.recordAncestor(v1)
        let y = note("y", "note y", fraction: 0.5)
        let record = RemovalRecord(id: "x", at: date("2020-01-01T00:00:00Z"), hash: v2.contentHash, lineage: v2.lineage)

        for (n, stale) in [v2, v1].enumerated() {
            let entry = try book("Over \(n)", removed: record, keeping: y)
            f.conflict(of: entry.notesURL, version(entry, [stale, y]))
            let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
            #expect(resolution.outcome == .merged)
            #expect(resolution.report.deletionsApplied == 1 && resolution.report.deletionsKeptEdited == 0)
            #expect(try notes.load(entry).map(\.id) == ["y"])
            #expect(resolution.removalCount == 5_001 && resolution.growthWarning?.contains("5,001") == true)
            #expect(resolution.growthWarning?.contains("coreader note forget \(entry.folder.lastPathComponent)") == true)
            let kept = try notes.document(for: entry).removals
            #expect(kept.count == 5_001 && kept.contains { $0.id == "x" && $0.lineage == v2.lineage })
            let backups = try resolution.backups.map { try String(contentsOf: $0, encoding: .utf8) }
            #expect(backups.count == 2 && backups[1].contains(stale.note), "the dropped text is in this run's backup")
        }
    }

    @Test func anEditWinsAndBothVersionsAreBackedUp() throws {
        let v1 = note("x", "note x")
        var edit = v1
        edit.note = "x, edited elsewhere"
        edit.updatedAt = date("2026-12-11T00:00:00Z")
        edit.recordAncestor(v1)
        let y = note("y", "note y", fraction: 0.5)
        let entry = try book("Edit over", removed: RemovalRecord(id: "x", at: date("2020-01-01T00:00:00Z"), hash: v1.contentHash), keeping: y)
        f.conflict(of: entry.notesURL, version(entry, [edit, y]))
        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        #expect(resolution.report.deletionsKeptEdited == 1 && resolution.report.deletionsApplied == 0)
        #expect(try notes.load(entry).first { $0.id == "x" }?.note == "x, edited elsewhere")
        #expect(try notes.document(for: entry).removals.count == 5_000)
        #expect(resolution.removalCount == 5_000)
        #expect(resolution.backups.count == 2)
    }

    @Test func smallBooksAndOtherFilesGetNoWarning() throws {
        let entry = try f.library.add("Small")
        try notes.upsert(note("y", "note y"), in: entry)
        try notes.upsert(note("x", "note x", fraction: 0.9), in: entry)
        let stale = try String(contentsOf: entry.notesURL, encoding: .utf8)
        try notes.remove(id: "x", from: entry)
        f.conflict(of: entry.notesURL, stale)
        let resolution = try #require(f.resolver().resolveNotes(of: entry, backupRoot: f.backupRoot))
        #expect(resolution.removalCount == 1 && resolution.growthWarning == nil)
    }
}
