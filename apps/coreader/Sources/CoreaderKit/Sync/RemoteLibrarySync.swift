import Foundation

/// Keeps a local mirror of the reading library in step with the library Mastisk serves
/// (`docs/library-api.md`). The mirror is an ordinary library folder, so every screen and
/// the `LibraryWriter` work on it unchanged; this actor only moves files.
///
/// Per file it remembers the server ETag the local copy is based on and the content hash
/// of that copy, in a JSON file outside the mirror. From that, each `sync()`:
///
/// 1. Asks for the manifest (`If-None-Match` with the last top-level ETag).
/// 2. Downloads files that are new on the server (cover, `book.json`, `notes.md`, the
///    library-wide JSON; the book file, `assets/` and `chats/` only through `ensureLocal`)
///    and files whose ETag moved while the local copy is unchanged.
/// 3. Uploads every local file that differs from what was recorded, with `If-Match` of the
///    recorded ETag (`If-None-Match: *` when the server never had it). On `412` it fetches
///    the server's copy, merges it into the local file inside the writer's turn (notes,
///    book, reading log and review with their merges; any other file: the server's copy
///    wins and the local one is backed up), and sends the merge. After 3 rounds it leaves
///    the file for the next run.
///
/// Nothing is ever deleted: not on the server (the API has no DELETE) and not locally
/// because the server lacks a file. A server that cannot be reached ends the run quietly
/// (`Report.offline`); local changes stay pending and the next run sends them. A change
/// that did arrive although its answer was lost is recognised by the server (`200
/// unchanged`), so a resend never applies it twice.
///
/// One run at a time: a second `sync()` while one is running returns `Report.skipped`.
///
/// `retire()` ends an instance for good (the mirror it fed is about to be wiped or belongs to
/// another server): its run is cancelled and awaited, and from then on it writes no file and
/// no state, whatever its transport still answers.
public actor RemoteLibrarySync {
    public struct Report: Sendable, Equatable {
        /// Files written into the mirror from the server (merges not counted).
        public var downloaded = 0
        /// Files the server now holds because of this run, counting a resend it already had.
        public var uploaded = 0
        /// Files where both sides had changed and the merge was written locally.
        public var merged = 0
        /// Local changes still waiting at the end of the run.
        public var pending = 0
        /// The server could not be reached; nothing was lost.
        public var offline = false
        /// Another run was already going; nothing was done.
        public var skipped = false
        /// Files that failed for another reason, with why. They stay pending.
        public var problems: [String] = []

        /// Files in the mirror changed under the screens: reload.
        public var libraryChanged: Bool { downloaded > 0 || merged > 0 }
    }

    static let maxRounds = 3

    private let transport: any HubTransport
    private let writer: LibraryWriter
    private let stateFile: URL
    private let backupRoot: URL
    private let now: @Sendable () -> Date
    private var state: SyncState
    /// ETags from the last manifest: the freshest the client knows when a download gives none.
    private var serverETags: [String: String] = [:]
    private var running = false
    private var run: Task<Report, Never>?
    private var retired = false
    /// Closed inside the writer's turn by `retire()`, so a write already under way finishes
    /// first and none starts after.
    private let gate = Gate()

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var open = true
        var isOpen: Bool { lock.withLock { open } }
        func close() { lock.withLock { open = false } }
    }

    /// - Parameters:
    ///   - writer: the one the screens write through; the mirror is `writer.library`.
    ///   - stateFile: where the sync remembers ETags and hashes. Outside the mirror.
    ///   - backupRoot: where a local copy goes before the server's replaces it
    ///     (`CompanionStorage.conflictBackups`).
    public init(transport: any HubTransport, writer: LibraryWriter, stateFile: URL, backupRoot: URL,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.transport = transport
        self.writer = writer
        self.stateFile = stateFile
        self.backupRoot = backupRoot
        self.now = now
        // A missing or unreadable state is safe: every file then looks new, and the server
        // answers each upload with `200 unchanged`, a merge or a fresh write.
        state = (try? Data(contentsOf: stateFile)).flatMap { try? JSONDecoder().decode(SyncState.self, from: $0) } ?? SyncState()
    }

    // MARK: - Public

    /// One pass: pull what the server changed, push what changed here. Never throws; what
    /// went wrong is in the report.
    public func sync() async -> Report {
        guard !running, !retired else { return Report(skipped: true) }
        running = true
        let task = Task { await self.pass() }
        run = task
        let report = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        run = nil
        running = false
        return report
    }

    /// Stops this instance for good. Returns once its run has ended and nothing it started can
    /// write any more, so the caller may then wipe the mirror and the state file.
    public func retire() async {
        retired = true
        run?.cancel()
        _ = await run?.value
        let gate = gate
        await writer.perform { _ in gate.close() }
    }

    private func pass() async -> Report {
        var report = Report()
        do {
            try await pull(&report)
            try await push(&report)
        } catch let error as HubError where error.isUnreachable {
            report.offline = true
        } catch is CancellationError {
        } catch {
            report.problems.append("\(error)")
        }
        saveState()
        report.pending = pendingChanges()
        return report
    }

    /// How many local files differ from what the server was last known to hold. For an
    /// offline badge; cheap, since a file is only hashed when its size or time changed.
    public func pendingChanges() -> Int {
        localPaths().count { path in
            if case .changed = inspect(path) { true } else { false }
        }
    }

    /// The local file for a library path, downloading it first when the mirror lacks it
    /// (a book file, a snip, a saved chat). Returns at once when it is already there.
    /// Throws `HubError.unreachable` offline and `HubError.http(404, ...)` when the server
    /// has no such file.
    public func ensureLocal(path: String) async throws -> URL {
        guard LibraryPath.kind(of: path) != nil else {
            throw HubError.http(status: 400, message: "Not a library path: \(path)")
        }
        let url = LibraryPath.url(path, in: writer.library.root)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        _ = try await download(path, etagHint: serverETags[path], replacing: nil)
        saveState()
        return url
    }

    // MARK: - Pull

    private func pull(_ report: inout Report) async throws {
        var headers: [String: String] = [:]
        if let etag = state.manifestETag { headers["If-None-Match"] = etag }
        let response = try await transport.send(HubRequest(.get, "/api/library/manifest", headers: headers))
        if response.status == 304 { return }
        guard response.isSuccess else { throw Self.failure(response) }
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: response.body) else {
            throw HubError.badResponse("The library manifest is not in the expected shape.")
        }
        serverETags = Dictionary(manifest.files.map { ($0.path, $0.etag) }, uniquingKeysWith: { _, last in last })

        var complete = true
        for file in manifest.files {
            guard let kind = LibraryPath.kind(of: file.path) else { continue }
            do {
                let wanted: String?  // hash the local copy must still have; nil = must be absent
                switch inspect(file.path) {
                case .unreadable:
                    complete = false
                    continue
                case .changed:
                    continue  // sent in `push`, which merges if the server moved too
                case .absent:
                    guard !kind.onDemand else { continue }
                    // Deleted here since the last sync and not changed on the server: leave it.
                    if state.files[file.path]?.etag == file.etag { continue }
                    wanted = nil
                case .unchanged:
                    guard let record = state.files[file.path], record.etag != file.etag else { continue }
                    wanted = record.hash
                }
                if try await download(file.path, etagHint: file.etag, replacing: wanted) { report.downloaded += 1 }
            } catch {
                complete = false
                try Self.keepGoing(after: error, path: file.path, &report)
            }
        }
        if complete { state.manifestETag = manifest.etag }
    }

    /// Fetches the file and writes it into the mirror in the writer's turn, unless the local
    /// copy is no longer what the caller saw (`replacing`: its hash, nil for absent). Returns
    /// whether it was written.
    private func download(_ path: String, etagHint: String?, replacing wanted: String?) async throws -> Bool {
        guard let fetched = try await fetch(path, etagHint: etagHint) else {
            throw HubError.http(status: 404, message: "The server has no \(path)")
        }
        let gate = gate
        let stamp = try await writer.perform { library in
            guard gate.isOpen else { throw CancellationError() }
            return try Self.install(fetched.data, at: path, in: library.root, replacing: wanted)
        }
        guard let stamp else { return false }
        state.files[path] = Record(etag: fetched.etag, hash: SHA256.hex(of: fetched.data), stamp: stamp)
        return true
    }

    /// The server's current bytes and their ETag; nil if the server has no such file.
    private func fetch(_ path: String, etagHint: String?) async throws -> (data: Data, etag: String?)? {
        let response = try await transport.send(HubRequest(.get, LibraryPath.route(path), headers: ["Accept": "*/*"], timeout: 120))
        if response.status == 404 { return nil }
        guard response.status == 200 else { throw Self.failure(response) }
        return (response.body, response.header("etag") ?? etagHint)
    }

    /// Runs in the writer's turn. Nil when the local file is not what the caller expected.
    private static func install(_ data: Data, at path: String, in root: URL, replacing wanted: String?) throws -> Stamp? {
        let url = LibraryPath.url(path, in: root)
        let exists = FileManager.default.fileExists(atPath: url.path)
        if let wanted {
            guard exists, (try? SHA256.hex(ofFileAt: url)) == wanted else { return nil }
        } else if exists {
            return nil
        }
        try AtomicFile.write(data, to: url)
        return Stamp.of(url)
    }

    // MARK: - Push

    private func push(_ report: inout Report) async throws {
        for path in localPaths() {
            guard case .changed = inspect(path) else { continue }
            do { try await deliver(path, &report) } catch { try Self.keepGoing(after: error, path: path, &report) }
        }
    }

    /// Sends one local file, merging on `412` for up to `maxRounds` rounds.
    private func deliver(_ path: String, _ report: inout Report) async throws {
        let url = LibraryPath.url(path, in: writer.library.root)
        // Stamp first, then read: a write after this read leaves a different stamp and a
        // different hash, so it is still pending afterwards.
        guard var stamp = Stamp.of(url), var data = try? Data(contentsOf: url) else { return }
        var precondition = state.files[path]?.etag.map { ["If-Match": $0] } ?? ["If-None-Match": "*"]
        var mergedOnce = false

        for _ in 0..<Self.maxRounds {
            try Task.checkCancellation()
            let headers = precondition.merging(["Content-Type": "application/octet-stream", "Accept": "application/json"]) { first, _ in first }
            let response = try await transport.send(HubRequest(.put, LibraryPath.route(path), body: data, headers: headers, timeout: 120))
            switch response.status {
            case 200:
                guard let answer = try? JSONDecoder().decode(PutAnswer.self, from: response.body) else {
                    throw HubError.badResponse("The answer to the upload of \(path) has no ETag.")
                }
                state.files[path] = Record(etag: answer.etag, hash: SHA256.hex(of: data), stamp: stamp)
                report.uploaded += 1
                return
            case 412:
                let hint = (try? JSONDecoder().decode(PutAnswer.self, from: response.body))?.etag
                guard let server = try await fetch(path, etagHint: hint) else {
                    precondition = ["If-None-Match": "*"]  // gone since: create it again
                    continue
                }
                guard let etag = server.etag else { throw HubError.badResponse("No ETag for \(path).") }
                let merge = try await writer.perform { [backupRoot, now, gate] library in
                    guard gate.isOpen else { throw CancellationError() }
                    return try Self.merge(server.data, into: path, in: library.root, backupRoot: backupRoot, now: now())
                }
                if !mergedOnce { report.merged += 1; mergedOnce = true }
                data = merge.data
                stamp = merge.stamp
                if data == server.data {
                    // The server already holds exactly this: nothing to send.
                    state.files[path] = Record(etag: etag, hash: SHA256.hex(of: data), stamp: stamp)
                    return
                }
                precondition = ["If-Match": etag]
            case 500...:
                throw Self.failure(response)
            default:
                report.problems.append("\(path): the server answered \(response.status)")
                return
            }
        }
        report.problems.append("\(path): the server kept changing; will try again next run")
    }

    /// Runs in the writer's turn: reads the local file as it is now, merges the server's
    /// copy into it and writes the result (the server's copy itself, after a backup of the
    /// local one, for files with no merge). Returns what the file now holds.
    private static func merge(_ server: Data, into path: String, in root: URL, backupRoot: URL, now: Date) throws -> (data: Data, stamp: Stamp) {
        let url = LibraryPath.url(path, in: root)
        var result = server
        if let local = try? Data(contentsOf: url) {
            if let merged = RemoteMerge.merge(path: path, local: local, server: server) {
                result = merged
            } else if local != server {
                let area = LibraryPath.book(of: path) ?? ConflictResolver.libraryArea
                _ = try ConflictResolver.writeBackup(local, name: url.lastPathComponent, stamp: ConflictResolver.timestamp(now),
                                                 in: backupRoot.appendingPathComponent(area, isDirectory: true))
            }
            if result == local { return (local, Stamp.of(url) ?? Stamp(size: local.count, mtime: 0)) }
        }
        try AtomicFile.write(result, to: url)
        return (result, Stamp.of(url) ?? Stamp(size: result.count, mtime: 0))
    }

    // MARK: - Local files

    private enum Local {
        case absent
        case unreadable
        case unchanged
        /// Different from the recorded copy, or never recorded.
        case changed
    }

    /// Compares the file with its record. The hash is only computed when size or time
    /// differ from the record, and the record's stamp is refreshed when the hash matches.
    private func inspect(_ path: String) -> Local {
        let url = LibraryPath.url(path, in: writer.library.root)
        guard let stamp = Stamp.of(url) else { return .absent }
        guard let record = state.files[path] else { return .changed }
        if record.stamp == stamp { return .unchanged }
        guard let hash = try? SHA256.hex(ofFileAt: url) else { return .unreadable }
        if hash != record.hash { return .changed }
        state.files[path]?.stamp = stamp
        return .unchanged
    }

    /// Allowed files present in the mirror: metadata first, book files last, so a big
    /// upload never holds back a note.
    private func localPaths() -> [String] {
        let fm = FileManager.default
        let root = writer.library.root
        func names(_ folder: URL) -> [String] {
            (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        }
        var paths = names(root).filter { LibraryPath.kind(of: $0) != nil }
        let books = root.appendingPathComponent("Books", isDirectory: true)
        for slug in names(books) {
            let folder = books.appendingPathComponent(slug, isDirectory: true)
            paths += names(folder).map { "Books/\(slug)/\($0)" }
            for sub in ["assets", "chats"] {
                paths += names(folder.appendingPathComponent(sub, isDirectory: true)).map { "Books/\(slug)/\(sub)/\($0)" }
            }
        }
        return paths.compactMap { path in LibraryPath.kind(of: path).map { (path, $0.rank) } }
            .sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.0)
    }

    // MARK: - Plumbing

    /// Offline and cancellation end the run; anything else is this file's problem.
    private static func keepGoing(after error: Error, path: String, _ report: inout Report) throws {
        if let hub = error as? HubError, hub.isUnreachable { throw hub }
        if error is CancellationError { throw error }
        if let hub = error as? HubError, case .http(let status, _) = hub, status >= 500 { throw hub }
        report.problems.append("\(path): \(error.localizedDescription)")
    }

    private static func failure(_ response: HubResponse) -> HubError {
        .http(status: response.status, message: String(decoding: response.body.prefix(200), as: UTF8.self))
    }

    private func saveState() {
        guard !retired, let data = try? JSONEncoder().encode(state) else { return }
        try? AtomicFile.write(data, to: stateFile)
    }

    // MARK: - Wire and state

    private struct Manifest: Decodable {
        struct File: Decodable { var path: String; var etag: String }
        var etag: String
        var files: [File]
    }

    private struct PutAnswer: Decodable { var etag: String }

    struct Stamp: Codable, Sendable, Equatable {
        var size: Int
        var mtime: Double

        static func of(_ url: URL) -> Stamp? {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = (attributes[.size] as? NSNumber)?.intValue,
                  let modified = attributes[.modificationDate] as? Date else { return nil }
            return Stamp(size: size, mtime: modified.timeIntervalSinceReferenceDate)
        }
    }

    /// What the local copy is based on: the server's ETag for it (nil if unknown) and the
    /// hash and stamp of the local bytes at that moment.
    struct Record: Codable, Sendable, Equatable {
        var etag: String?
        var hash: String
        var stamp: Stamp
    }

    struct SyncState: Codable, Sendable {
        var manifestETag: String?
        var files: [String: Record] = [:]
    }
}

/// Which library paths exist (`docs/library-api.md`) and how they are fetched.
enum LibraryPath {
    enum Kind {
        /// `book.json`, `notes.md`, the cover and the library-wide JSON files.
        case metadata
        /// The book itself.
        case bookFile
        /// `assets/` and `chats/` contents.
        case extra

        /// Fetched only when asked for (`ensureLocal`).
        var onDemand: Bool { self != .metadata }
        var rank: Int { switch self { case .metadata: 0; case .extra: 1; case .bookFile: 2 } }
    }

    static let bookExtensions: Set<String> = ["epub", "pdf", "mobi", "azw3", "html"]

    /// nil for a path the library API does not serve.
    static func kind(of path: String) -> Kind? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else { return nil }
        switch parts.count {
        case 1:
            return ["reading-log.json", "review.json"].contains(parts[0]) ? .metadata : nil
        case 3 where parts[0] == "Books":
            let name = parts[2]
            if ["book.json", "notes.md", "cover.jpg", "cover.png"].contains(name) { return .metadata }
            return bookExtensions.contains((name as NSString).pathExtension.lowercased()) ? .bookFile : nil
        case 4 where parts[0] == "Books" && (parts[2] == "assets" || parts[2] == "chats"):
            return .extra
        default:
            return nil
        }
    }

    /// The book folder (slug) a path belongs to.
    static func book(of path: String) -> String? {
        let parts = path.split(separator: "/")
        return parts.count >= 3 && parts[0] == "Books" ? String(parts[1]) : nil
    }

    static func url(_ path: String, in root: URL) -> URL {
        path.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
    }

    static func route(_ path: String) -> String {
        "/api/library/files/" + path.split(separator: "/").map { HubRequest.segment(String($0)) }.joined(separator: "/")
    }
}

/// Merging two copies of one file, as bytes. nil: this file has no merge, or one side does
/// not parse; the caller then lets the server's copy win.
enum RemoteMerge {
    static func merge(path: String, local: Data, server: Data) -> Data? {
        switch (path.split(separator: "/").last.map(String.init) ?? path) {
        case "notes.md":
            guard let mine = String(data: local, encoding: .utf8), let theirs = String(data: server, encoding: .utf8) else { return nil }
            let merged = NotesMerge.merge(current: NotesDocument.parse(mine), other: NotesDocument.parse(theirs)).merged
            return Data(merged.markdown().utf8)
        case "book.json":
            let decoder = LibraryJSON.decoder()
            guard let mine = try? decoder.decode(Book.self, from: local), let theirs = try? decoder.decode(Book.self, from: server) else { return nil }
            return try? LibraryJSON.encoder().encode(BookMerge.merge(current: mine, other: theirs))
        case "reading-log.json":
            guard let mine = LibraryJSONFile.decode(ReadingLog.self, from: local), let theirs = LibraryJSONFile.decode(ReadingLog.self, from: server) else { return nil }
            return try? LibraryJSONFile.encode(ReadingLogMerge.merge(current: mine, other: theirs))
        case "review.json":
            guard let mine = LibraryJSONFile.decode(ReviewState.self, from: local), let theirs = LibraryJSONFile.decode(ReviewState.self, from: server) else { return nil }
            return try? LibraryJSONFile.encode(ReviewMerge.merge(current: mine, other: theirs))
        default:
            return nil
        }
    }
}
