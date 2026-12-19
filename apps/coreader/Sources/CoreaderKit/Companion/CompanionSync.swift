import Foundation

/// Where the phone keeps its own files. User data (the library mirror, the queue of unsent
/// changes, conflict backups) is in Application Support; what can be rebuilt (the Mastisk
/// cache) is in Caches.
public struct CompanionStorage: Sendable, Equatable {
    public var applicationSupport: URL
    public var caches: URL

    public init(applicationSupport: URL, caches: URL) {
        self.applicationSupport = applicationSupport
        self.caches = caches
    }

    public static func standard(_ fm: FileManager = .default) -> CompanionStorage {
        CompanionStorage(
            applicationSupport: fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
            caches: fm.urls(for: .cachesDirectory, in: .userDomainMask)[0])
    }

    private var support: URL { applicationSupport.appendingPathComponent("Coreader", isDirectory: true) }

    /// One queue for the phone. If Mastisk's address changes, what was waiting still goes
    /// out, to the same person's Mastisk under its new name.
    public var outboxFile: URL { support.appendingPathComponent("hub-outbox.json") }

    /// The phone's copy of the reading library, kept in step with Mastisk by `RemoteLibrarySync`.
    public var libraryRoot: URL { support.appendingPathComponent("Library", isDirectory: true) }

    /// What `RemoteLibrarySync` remembers (server ETags, hashes); outside the mirror.
    public var librarySyncState: URL { support.appendingPathComponent("library-sync.json") }

    /// Copies of files before a sync conflict was merged into them.
    public var conflictBackups: URL { support.appendingPathComponent("Conflict backups", isDirectory: true) }

    /// One cache per server, so a changed address never shows another server's data.
    public func hubCache(for server: URL) -> URL {
        let port = server.port.map { "-\($0)" } ?? ""
        let name = Slug.make((server.host ?? "server") + port + server.path, fallback: "server")
        return caches.appendingPathComponent("Coreader", isDirectory: true)
            .appendingPathComponent("hub", isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }
}

/// Sends what is queued for Mastisk and refreshes it. Runs on this actor, not the main one.
/// A second request while one is running is dropped, since the running one already covers
/// it. The library has its own sync (`RemoteLibrarySync`).
public actor CompanionSync {
    public struct Report: Sendable, Equatable {
        /// Set when the hub synced.
        public var hub: HubStatus?
        /// Another run was already going; nothing was done.
        public var skipped = false
    }

    private var running = false

    public init() {}

    public func run(hub: HubStore?) async -> Report {
        guard !running else { return Report(skipped: true) }
        running = true
        defer { running = false }
        var report = Report()
        if let hub { report.hub = await hub.syncNow() }
        return report
    }
}
