import CoreaderKit
import Foundation

/// The Mastisk library mode: keeps this Mac's mirror of the library in step with the
/// Mastisk it was set up against, and says how that is going.
///
/// The engine (`RemoteLibrarySync`) applies downloads and merges inside `writer.perform`.
/// `WriteQueue` runs the app's own writes inside the same writer (`WriteQueue.writer`), so
/// the two never touch a file in the same moment.
@MainActor
@Observable
final class MirrorSync {
    enum Phase: Equatable { case starting, synced, offline }

    let server: URL
    let host: String
    let writer: LibraryWriter
    private(set) var phase = Phase.starting
    /// Local changes the server does not have yet.
    private(set) var pending = 0
    private(set) var lastSynced: Date?
    /// Files the last run could not move, for the debug log and Settings.
    private(set) var problems: [String] = []

    /// Called after a run changed files under the screens: reload them.
    @ObservationIgnored var onChanged: (@MainActor () async -> Void)?

    @ObservationIgnored private let engine: RemoteLibrarySync
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var soon: Task<Void, Never>?

    /// Every 30 s while the app runs; after a write, 2 s of quiet.
    static let interval = Duration.seconds(30)
    static let debounce = Duration.seconds(2)

    init(server: URL, library: LibraryStore, support: URL, transport: (any HubTransport)? = nil) {
        self.server = server
        host = MastiskMirror.displayName(of: server)
        writer = LibraryWriter(library: library)
        engine = RemoteLibrarySync(
            transport: transport ?? Self.defaultTransport(for: server), writer: writer,
            stateFile: MastiskMirror.stateFile(for: server, support: support),
            backupRoot: support.appendingPathComponent("ConflictBackups", isDirectory: true))
    }

    private static func defaultTransport(for server: URL) -> any HubTransport {
        let real = URLSessionHubTransport(baseURL: server)
        #if DEBUG
        let cut = CuttableTransport(real)
        cuttable = cut
        return cut
        #else
        return real
        #endif
    }

    #if DEBUG
    /// Development: the transport the `offline` command cuts (same address, same mirror folder).
    nonisolated(unsafe) static var cuttable: CuttableTransport?
    #endif

    /// First run now, then one every 30 s until `stop()`.
    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncNow()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        loop?.cancel()
        soon?.cancel()
        loop = nil
        soon = nil
    }

    func syncNow() async {
        let report = await engine.sync()
        if report.skipped {
            // A run that started before the last write cannot have sent it.
            syncSoon()
            return
        }
        pending = report.pending
        problems = report.problems
        if report.offline {
            phase = .offline
        } else {
            phase = .synced
            lastSynced = Date()
        }
        for problem in report.problems { DebugHooks.log("sync problem: \(problem)") }
        DebugHooks.log("sync: downloaded \(report.downloaded) uploaded \(report.uploaded) merged \(report.merged) pending \(report.pending) offline \(report.offline)")
        if report.libraryChanged { await onChanged?() }
    }

    /// A write finished: send it in a moment, once a burst of writes is over.
    func syncSoon() {
        soon?.cancel()
        soon = Task { [weak self] in
            if let engine = self?.engine {
                let count = await engine.pendingChanges()
                self?.pending = count
            }
            try? await Task.sleep(for: Self.debounce)
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    /// The book's file, fetched from the server first when the mirror lacks it.
    func ensureLocal(_ entry: BookEntry) async throws {
        _ = try await engine.ensureLocal(path: "Books/\(entry.folder.lastPathComponent)/\(entry.fileURL.lastPathComponent)")
    }

    /// One line for the shelf and Settings.
    var statusLine: String {
        switch phase {
        case .offline: "Offline · changes will send when connected"
        case .starting: "Syncing with \(host)…"
        case .synced:
            pending > 0 ? "Synced with \(host) · \(pending) \(pending == 1 ? "change" : "changes") waiting" : "Synced with \(host)"
        }
    }

    /// What to tell the reader when a book cannot be fetched.
    func describe(_ error: Error, title: String) -> String {
        if let hub = error as? HubError, hub.isUnreachable {
            return "“\(title)” is not on this Mac yet, and \(host) cannot be reached. Connect to your network and open it again."
        }
        if let hub = error as? HubError, case .http(404, _) = hub {
            return "\(host) does not have the file for “\(title)”."
        }
        return "Could not download “\(title)” from \(host): \(error.localizedDescription)"
    }
}

#if DEBUG
/// Development: a connection that can be cut without changing the address, so the same mirror
/// can be seen offline. `COREADER_MASTISK_OFFLINE=1` starts it cut; the `offline on|off`
/// command flips it.
final class CuttableTransport: HubTransport, @unchecked Sendable {
    private let real: any HubTransport
    private let lock = NSLock()
    private var cut = ProcessInfo.processInfo.environment["COREADER_MASTISK_OFFLINE"] == "1"

    init(_ real: any HubTransport) { self.real = real }

    func setCut(_ value: Bool) { lock.withLock { cut = value } }

    func send(_ request: HubRequest) async throws -> HubResponse {
        if lock.withLock({ cut }) { throw HubError.unreachable("connection cut for testing") }
        return try await real.send(request)
    }
}
#endif
