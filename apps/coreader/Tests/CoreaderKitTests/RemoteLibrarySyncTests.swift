import Foundation
import Testing
@testable import CoreaderKit

/// The server of `docs/library-api.md` in memory: the same compare-and-swap rules, nothing
/// else. Each client reaches it through its own `Link`, which can go offline, lose the
/// answer to a write, or let another device write just before a request lands.
final class FakeLibraryServer: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: (data: Data, etag: String)] = [:]
    private var counter = 0
    private var requestLog: [String] = []

    var requests: [String] { lock.withLock { requestLog } }
    func count(_ prefix: String) -> Int { requests.filter { $0.hasPrefix(prefix) }.count }
    func data(_ path: String) -> Data? { lock.withLock { files[path]?.data } }
    func etag(_ path: String) -> String? { lock.withLock { files[path]?.etag } }
    var paths: [String] { lock.withLock { files.keys.sorted() } }

    /// A write by someone who is not a client under test.
    func put(_ path: String, _ data: Data) { _ = lock.withLock { write(path, data) } }

    private func write(_ path: String, _ data: Data) -> String {
        counter += 1
        let etag = "\"v\(counter)\""
        files[path] = (data, etag)
        return etag
    }

    private func manifestETag() -> String {
        "\"m-" + SHA256.hex(of: Data(files.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.etag)" }.joined(separator: "\n").utf8)) + "\""
    }

    private func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    func handle(_ request: HubRequest) -> HubResponse {
        lock.withLock {
            let precondition = request.headers.filter { $0.key == "If-Match" || $0.key == "If-None-Match" }
            requestLog.append("\(request.method.rawValue) \(request.path.removingPercentEncoding ?? request.path) \(precondition.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))"
                .trimmingCharacters(in: .whitespaces))
            if request.method == .get, request.path == "/api/library/manifest" {
                let etag = manifestETag()
                if request.headers["If-None-Match"] == etag { return HubResponse(status: 304) }
                let list = files.sorted { $0.key < $1.key }.map { ["path": $0.key, "etag": $0.value.etag, "size": $0.value.data.count] as [String: Any] }
                return HubResponse(status: 200, body: json(["etag": etag, "files": list]))
            }
            let prefix = "/api/library/files/"
            guard request.path.hasPrefix(prefix),
                  let path = String(request.path.dropFirst(prefix.count)).removingPercentEncoding,
                  LibraryPath.kind(of: path) != nil else { return HubResponse(status: 400) }
            switch request.method {
            case .get:
                guard let file = files[path] else { return HubResponse(status: 404) }
                return HubResponse(status: 200, body: file.data, headers: ["etag": file.etag])
            case .put:
                let body = request.body ?? Data()
                let current = files[path]
                if let match = request.headers["If-Match"] {
                    if current?.etag == match { return HubResponse(status: 200, body: json(["etag": write(path, body)])) }
                } else if request.headers["If-None-Match"] == "*" {
                    if current == nil { return HubResponse(status: 200, body: json(["etag": write(path, body)])) }
                } else {
                    return HubResponse(status: 428)
                }
                if let current, current.data == body {
                    return HubResponse(status: 200, body: json(["etag": current.etag, "unchanged": true]))
                }
                return HubResponse(status: 412, body: json(["etag": current?.etag as Any]))
            default:
                return HubResponse(status: 405)
            }
        }
    }
}

/// One client's connection to the fake server.
final class FakeLink: HubTransport, @unchecked Sendable {
    let server: FakeLibraryServer
    private let lock = NSLock()
    private var _offline = false
    private var _dropNextPutAnswer = false
    private var _beforePut: (@Sendable () -> Void)?

    init(_ server: FakeLibraryServer) { self.server = server }

    var offline: Bool {
        get { lock.withLock { _offline } }
        set { lock.withLock { _offline = newValue } }
    }
    /// The next write reaches the server but its answer is lost.
    var dropNextPutAnswer: Bool {
        get { lock.withLock { _dropNextPutAnswer } }
        set { lock.withLock { _dropNextPutAnswer = newValue } }
    }
    /// Runs before every write reaches the server: another device writing in between.
    var beforePut: (@Sendable () -> Void)? {
        get { lock.withLock { _beforePut } }
        set { lock.withLock { _beforePut = newValue } }
    }

    func send(_ request: HubRequest) async throws -> HubResponse {
        if offline { throw HubError.unreachable("offline") }
        if request.method == .put { beforePut?() }
        let response = server.handle(request)
        if request.method == .put, lock.withLock({ let drop = _dropNextPutAnswer; _dropNextPutAnswer = false; return drop }) {
            throw HubError.unreachable("the answer was lost")
        }
        return response
    }
}

/// A device: its own mirror folder, state file and connection.
struct SyncClient {
    let library = TestLibrary()
    let link: FakeLink
    let writer: LibraryWriter
    let sync: RemoteLibrarySync
    let backups: URL

    init(_ server: FakeLibraryServer) {
        link = FakeLink(server)
        writer = LibraryWriter(library: library.store)
        backups = library.temp.url.appendingPathComponent("backups", isDirectory: true)
        sync = RemoteLibrarySync(transport: link, writer: writer,
                                 stateFile: library.temp.url.appendingPathComponent("state/remote-sync.json"), backupRoot: backups)
    }

    var books: [BookEntry] { (try? library.store.allBooks()) ?? [] }
    func entry(_ title: String) throws -> BookEntry { try #require(books.first { $0.book.title == title }) }
    func annotations(_ title: String) async throws -> [Annotation] { try await writer.annotations(of: entry(title)) }

    @discardableResult
    func highlight(_ text: String, at fraction: Double, in title: String) async throws -> Annotation {
        try await writer.highlight(SelectionDraft(text: text, locator: Locator(cfi: "epubcfi(/6/\(Int(fraction * 100)))", fraction: fraction)),
                                   color: .yellow, in: entry(title))
    }
}

func serverAnnotations(_ server: FakeLibraryServer, _ path: String) -> [Annotation] {
    guard let data = server.data(path) else { return [] }
    return NotesDocument.parse(String(decoding: data, as: UTF8.self)).annotations
}

@Suite struct RemoteLibrarySyncTests {
    let server = FakeLibraryServer()
    let a: SyncClient
    let b: SyncClient

    init() {
        a = SyncClient(server)
        b = SyncClient(server)
    }

    /// Dune on both devices, in step with the server.
    func seedDune() async throws -> BookEntry {
        let entry = try a.library.add("Dune", authors: ["Frank Herbert"])
        _ = try a.library.store.setCover(Data("png".utf8), fileExtension: "png", generated: false, forBookID: entry.id)
        try await a.highlight("The spice must flow", at: 0.1, in: "Dune")
        let report = await a.sync.sync()
        #expect(report.problems.isEmpty && !report.offline)
        let pulled = await b.sync.sync()
        #expect(pulled.problems.isEmpty && pulled.downloaded == 3)
        return entry
    }

    @Test func aFreshMirrorPullsMetadataNotesAndCoverButNotTheBookFile() async throws {
        let entry = try a.library.add("Dune")
        _ = try a.library.store.setCover(Data("png".utf8), fileExtension: "png", generated: false, forBookID: entry.id)
        try await a.highlight("The spice must flow", at: 0.1, in: "Dune")
        let slug = entry.folder.lastPathComponent
        let first = await a.sync.sync()
        #expect(first.uploaded == 4 && first.pending == 0)  // book.json, notes.md, cover, the book

        let report = await b.sync.sync()
        #expect(report.downloaded == 3 && report.pending == 0 && report.libraryChanged)
        let mirror = try b.entry("Dune").folder
        #expect(FileManager.default.fileExists(atPath: mirror.appendingPathComponent("book.json").path))
        #expect(FileManager.default.fileExists(atPath: mirror.appendingPathComponent("notes.md").path))
        #expect(FileManager.default.fileExists(atPath: mirror.appendingPathComponent("cover.png").path))
        let bookFile = "Books/\(slug)/\(entry.book.fileName)"
        #expect(!FileManager.default.fileExists(atPath: mirror.appendingPathComponent(entry.book.fileName).path))
        #expect(server.count("GET /api/library/files/\(bookFile)") == 0)

        let local = try await b.sync.ensureLocal(path: bookFile)
        #expect(try Data(contentsOf: local) == Data(contentsOf: entry.folder.appendingPathComponent(entry.book.fileName)))
        #expect(server.count("GET /api/library/files/\(bookFile)") == 1)
        // Already there: no second download, and the file is not mistaken for a local change.
        _ = try await b.sync.ensureLocal(path: bookFile)
        #expect(server.count("GET /api/library/files/\(bookFile)") == 1)
        #expect(await b.sync.pendingChanges() == 0)
        let again = await b.sync.sync()
        #expect(again.uploaded == 0 && again.downloaded == 0)
    }

    @Test func aHighlightOnOneDeviceReachesTheOther() async throws {
        _ = try await seedDune()
        let made = try await a.highlight("Fear is the mind-killer", at: 0.4, in: "Dune")
        #expect(await a.sync.pendingChanges() == 1)
        let sent = await a.sync.sync()
        #expect(sent.uploaded == 1 && sent.pending == 0)
        #expect(serverAnnotations(server, "Books/\(try a.entry("Dune").folder.lastPathComponent)/notes.md").contains { $0.id == made.id })

        let got = await b.sync.sync()
        #expect(got.downloaded == 1 && got.uploaded == 0)
        #expect(try await b.annotations("Dune").filter { $0.id == made.id }.count == 1)
    }

    @Test func offlineChangesWaitAndAreSentOnceWhenTheServerIsBack() async throws {
        _ = try await seedDune()
        let notesPath = "Books/\(try a.entry("Dune").folder.lastPathComponent)/notes.md"
        a.link.offline = true
        let note = try await a.writer.addNote("remember the water of life", to: a.entry("Dune"))
        let offline = await a.sync.sync()
        #expect(offline.offline && offline.pending == 1 && offline.uploaded == 0)
        #expect(await a.sync.pendingChanges() == 1)

        a.link.offline = false
        let back = await a.sync.sync()
        #expect(!back.offline && back.uploaded == 1 && back.pending == 0)
        let putsAfterUpload = server.count("PUT ")
        let quiet = await a.sync.sync()
        #expect(quiet.uploaded == 0 && quiet.downloaded == 0 && quiet.pending == 0)
        #expect(server.count("PUT ") == putsAfterUpload)
        #expect(serverAnnotations(server, notesPath).filter { $0.id == note.id }.count == 1)
        #expect(String(decoding: try #require(server.data(notesPath)), as: UTF8.self).components(separatedBy: "remember the water of life").count == 2)
    }

    @Test func anAnswerLostAfterTheServerWroteDoesNotApplyTheChangeTwice() async throws {
        _ = try await seedDune()
        let notesPath = "Books/\(try a.entry("Dune").folder.lastPathComponent)/notes.md"
        let note = try await a.writer.addNote("only once please", to: a.entry("Dune"))
        a.link.dropNextPutAnswer = true
        let lost = await a.sync.sync()
        #expect(lost.offline && lost.pending == 1)
        #expect(serverAnnotations(server, notesPath).contains { $0.id == note.id })  // it did arrive

        let retried = await a.sync.sync()
        #expect(!retried.offline && retried.pending == 0 && retried.uploaded == 1 && retried.merged == 0)
        #expect(serverAnnotations(server, notesPath).filter { $0.id == note.id }.count == 1)
        #expect(try await a.annotations("Dune").filter { $0.id == note.id }.count == 1)
    }

    @Test func twoDevicesHighlightingOfflineEndWithBothHighlightsOnceEach() async throws {
        _ = try await seedDune()
        let notesPath = "Books/\(try a.entry("Dune").folder.lastPathComponent)/notes.md"
        a.link.offline = true
        b.link.offline = true
        let fromA = try await a.highlight("A's passage", at: 0.3, in: "Dune")
        let fromB = try await b.highlight("B's passage", at: 0.6, in: "Dune")
        let (offlineA, offlineB) = (await a.sync.sync().offline, await b.sync.sync().offline)
        #expect(offlineA && offlineB)
        a.link.offline = false
        b.link.offline = false

        let first = await a.sync.sync()
        #expect(first.uploaded == 1 && first.merged == 0)
        let second = await b.sync.sync()
        #expect(second.merged == 1 && second.uploaded == 1 && second.pending == 0)
        let third = await a.sync.sync()
        #expect(third.downloaded == 1 && third.uploaded == 0)

        for annotations in [try await a.annotations("Dune"), try await b.annotations("Dune"), serverAnnotations(server, notesPath)] {
            #expect(annotations.filter { $0.id == fromA.id }.count == 1)
            #expect(annotations.filter { $0.id == fromB.id }.count == 1)
            #expect(annotations.count == 3)  // the seeded highlight and these two
        }
    }

    @Test func aMovedPositionAndAFinishedBookMergeInBookJSON() async throws {
        _ = try await seedDune()
        let path = "Books/\(try a.entry("Dune").folder.lastPathComponent)/book.json"
        a.link.offline = true
        b.link.offline = true
        let early = date("2026-12-15T10:00:00Z")
        try await a.writer.recordPosition(Locator(cfi: "epubcfi(/6/20)", fraction: 0.5), in: a.entry("Dune"), now: early)
        try await b.writer.updateBook(b.entry("Dune")) { var book = $0.settingStatus(.read, now: early.addingTimeInterval(600)); book.lastOpenedAt = early.addingTimeInterval(600); return book }
        let mineA = try a.entry("Dune").book, mineB = try b.entry("Dune").book
        a.link.offline = false
        b.link.offline = false

        _ = await a.sync.sync()
        let report = await b.sync.sync()
        #expect(report.merged == 1 && report.pending == 0)
        _ = await a.sync.sync()

        let onServer = try LibraryJSON.decoder().decode(Book.self, from: try #require(server.data(path)))
        #expect(onServer == BookMerge.merge(current: mineB, other: mineA))
        #expect(try a.entry("Dune").book == onServer && b.entry("Dune").book == onServer)
        #expect(onServer.status == .read)
    }

    @Test func aFileWithNoMergeGoesToTheServerCopyAndKeepsTheLocalOneInBackups() async throws {
        let entry = try await seedDune()
        let slug = entry.folder.lastPathComponent
        let path = "Books/\(slug)/assets/snip.png"
        server.put(path, Data("from the server".utf8))
        try AtomicFile.write(Data("made on the phone".utf8), to: a.entry("Dune").folder.appendingPathComponent("assets/snip.png"))
        let report = await a.sync.sync()
        #expect(report.merged == 1 && report.pending == 0)
        #expect(try Data(contentsOf: a.entry("Dune").folder.appendingPathComponent("assets/snip.png")) == Data("from the server".utf8))
        let saved = try FileManager.default.contentsOfDirectory(at: a.backups.appendingPathComponent(slug), includingPropertiesForKeys: nil)
        #expect(saved.count == 1 && (try? Data(contentsOf: saved[0])) == Data("made on the phone".utf8))
        // On-demand: a snip the phone never had is not downloaded by a sync.
        #expect(!FileManager.default.fileExists(atPath: b.library.store.root.appendingPathComponent(path).path))
    }

    @Test func aServerThatKeepsChangingStopsAfterThreeRoundsAndLosesNothing() async throws {
        _ = try await seedDune()
        let notesPath = "Books/\(try a.entry("Dune").folder.lastPathComponent)/notes.md"
        let mine = try await a.writer.addNote("mine, written here", to: a.entry("Dune"))

        // Another device writes just before each of our uploads lands.
        let counter = SyncCounter()
        let server = self.server
        a.link.beforePut = {
            let n = counter.next()
            var document = NotesDocument.parse(String(decoding: server.data(notesPath) ?? Data(), as: UTF8.self))
            document.annotations.append(Annotation(id: "other-\(n)", kind: .note, note: "elsewhere \(n)", locator: Locator(fraction: 0.5),
                                                   createdAt: date("2026-12-15T10:00:00Z")))
            server.put(notesPath, Data(document.markdown().utf8))
        }
        let before = server.count("PUT ")
        let stormy = await a.sync.sync()
        #expect(server.count("PUT ") - before == RemoteLibrarySync.maxRounds)
        #expect(stormy.uploaded == 0 && stormy.pending == 1 && stormy.problems.count == 1 && !stormy.offline)
        let kept = try await a.annotations("Dune").map(\.id)
        #expect(kept.contains(mine.id) && kept.contains("other-1") && kept.contains("other-2"))
        #expect(serverAnnotations(server, notesPath).map(\.id).contains("other-3"))

        // The storm passes: the next run delivers everything, each note once.
        a.link.beforePut = nil
        let calm = await a.sync.sync()
        #expect(calm.uploaded == 1 && calm.pending == 0 && calm.problems.isEmpty)
        let ids = serverAnnotations(server, notesPath).map(\.id)
        for id in [mine.id, "other-1", "other-2", "other-3"] { #expect(ids.filter { $0 == id }.count == 1) }
    }

    @Test func aMirrorKeepsFilesTheServerLacksAndDoesNotBringBackWhatWasDeletedHere() async throws {
        let entry = try await seedDune()
        let slug = entry.folder.lastPathComponent
        // Only here, never sent because the phone is offline for it.
        let extra = try b.entry("Dune").folder.appendingPathComponent("chats/c1.json")
        try AtomicFile.write(Data("{}".utf8), to: extra)
        b.link.offline = true
        #expect(await b.sync.sync().pending == 1)
        b.link.offline = false

        try FileManager.default.removeItem(at: b.entry("Dune").folder.appendingPathComponent("cover.png"))
        let report = await b.sync.sync()
        #expect(report.downloaded == 0 && report.uploaded == 1)  // the chat; the cover is not re-fetched
        #expect(FileManager.default.fileExists(atPath: extra.path))
        #expect(server.data("Books/\(slug)/cover.png") != nil)
    }

    @Test func pathsOutsideTheLibraryApiAreIgnoredAndRefused() async throws {
        let entry = try await seedDune()
        try AtomicFile.write(Data("x".utf8), to: b.library.store.root.appendingPathComponent("README.md"))
        try AtomicFile.write(Data("x".utf8), to: entry.folder.appendingPathComponent(".hidden.epub"))
        #expect(await b.sync.pendingChanges() == 0)
        await #expect(throws: HubError.self) { try await b.sync.ensureLocal(path: "Books/../secret.epub") }
        await #expect(throws: HubError.self) { try await b.sync.ensureLocal(path: "Books/\(entry.folder.lastPathComponent)/missing.epub") }
    }
}

/// A connection whose file downloads wait until the test lets them through, and that
/// ignores cancellation, as the worst real transport would.
final class HoldLink: HubTransport, @unchecked Sendable {
    let inner: FakeLink
    private let lock = NSLock()
    private var held: [CheckedContinuation<Void, Never>] = []
    private var open = false
    private var arrivedCount = 0

    init(_ server: FakeLibraryServer) { inner = FakeLink(server) }

    var arrived: Int { lock.withLock { arrivedCount } }

    func release() {
        let waiting = lock.withLock { open = true; defer { held = [] }; return held }
        waiting.forEach { $0.resume() }
    }

    func send(_ request: HubRequest) async throws -> HubResponse {
        if request.method == .get, request.path.hasPrefix("/api/library/files/") {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let pass = lock.withLock { () -> Bool in
                    arrivedCount += 1
                    if !open { held.append(continuation) }
                    return open
                }
                if pass { continuation.resume() }
            }
        }
        return try await inner.send(request)
    }
}

@Suite struct RetiredSyncTests {
    let server = FakeLibraryServer()

    /// The old server's library, on the server.
    func seededServer() async throws {
        let a = SyncClient(server)
        let entry = try a.library.add("Dune")
        _ = try a.library.store.setCover(Data("png".utf8), fileExtension: "png", generated: false, forBookID: entry.id)
        #expect(await a.sync.sync().problems.isEmpty)
    }

    func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test func aRunStillGoingWhenTheMirrorIsWipedDoesNotRefillItOrRewriteTheState() async throws {
        try await seededServer()
        let library = TestLibrary()
        let stateFile = library.temp.url.appendingPathComponent("state/remote-sync.json")
        let link = HoldLink(server)
        let sync = RemoteLibrarySync(transport: link, writer: LibraryWriter(library: library.store), stateFile: stateFile,
                                     backupRoot: library.temp.url.appendingPathComponent("backups", isDirectory: true))
        let run = Task { await sync.sync() }
        try await waitFor { link.arrived > 0 }  // the first download is in flight
        Task { try await Task.sleep(for: .milliseconds(100)); link.release() }

        // What AppModel does when the server changes: retire, then wipe.
        await sync.retire()
        let fm = FileManager.default
        try fm.removeItem(at: library.store.root)
        try fm.createDirectory(at: library.store.root.appendingPathComponent("Books"), withIntermediateDirectories: true)
        try? fm.removeItem(at: stateFile)

        link.release()
        _ = await run.value
        #expect(((try? library.store.allBooks()) ?? []).isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: library.store.root.appendingPathComponent("Books").path).isEmpty)
        #expect(!fm.fileExists(atPath: stateFile.path))

        // And it stays dead: nothing more to send, nothing to download.
        #expect(await sync.sync().skipped)
        await #expect(throws: (any Error).self) { try await sync.ensureLocal(path: "Books/dune/dune.epub") }
        #expect(try fm.contentsOfDirectory(atPath: library.store.root.appendingPathComponent("Books").path).isEmpty)
    }

    @Test func aRetiredInstanceNeverUploadsWhatIsInTheNewMirror() async throws {
        let library = TestLibrary()
        let sync = RemoteLibrarySync(transport: FakeLink(server), writer: LibraryWriter(library: library.store),
                                     stateFile: library.temp.url.appendingPathComponent("state/remote-sync.json"),
                                     backupRoot: library.temp.url.appendingPathComponent("backups", isDirectory: true))
        await sync.retire()
        _ = try library.add("Emma")
        let report = await sync.sync()
        #expect(report.skipped)
        #expect(server.paths.isEmpty)
    }
}

final class SyncCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}
