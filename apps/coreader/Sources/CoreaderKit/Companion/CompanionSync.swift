import Foundation

/// Where the phone keeps its own files. User data (the queue of unsent changes, conflict
/// backups) is in Application Support; what can be rebuilt (the Mastisk cache) is in Caches.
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

/// The work done on launch and each return to the foreground: merge iCloud conflicts in the
/// library, then send what is queued for Mastisk and refresh it. Runs on this actor, not
/// the main one. A second request while one is running is dropped, since the running one
/// already covers it.
public actor CompanionSync {
    public struct Report: Sendable, Equatable {
        /// Files whose conflict versions were merged into them.
        public var conflictsMerged = 0
        /// Notes removed on another device that were removed here, and ones kept because they
        /// were edited here after.
        public var notesRemoved = 0
        public var notesKeptEdited = 0
        /// The core's own sentence when a book's removal records have grown large; shown as
        /// it is. One per run, however many books.
        public var growthWarning: String?
        /// Book metadata files iCloud was asked to download.
        public var downloadsRequested = 0
        /// Set when the hub synced.
        public var hub: HubStatus?
        /// Another run was already going; nothing was done.
        public var skipped = false

        /// The library on disk may differ from what the screens loaded.
        public var libraryChanged: Bool { conflictsMerged > 0 || downloadsRequested > 0 }

        /// What to tell the person about removals; nil when there were none.
        public var notice: String? {
            let lines = [RemovalNotice.text(removed: notesRemoved, kept: notesKeptEdited), growthWarning].compactMap { $0 }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }
    }

    private var running = false
    private let resolver: ConflictResolver

    public init(resolver: ConflictResolver = ConflictResolver()) {
        self.resolver = resolver
    }

    /// `writer` is the one the screens write through. The merge rewrites the same files, so it
    /// runs on that writer, in turn with its writes, and cannot overwrite one it did not read.
    public func run(library: LibraryStore?, writer: LibraryWriter? = nil, backupRoot: URL, hub: HubStore?) async -> Report {
        guard !running else { return Report(skipped: true) }
        running = true
        defer { running = false }
        var report = Report()
        if let library {
            report.downloadsRequested = library.requestEvictedMetadata()
            let resolutions = await (writer ?? LibraryWriter(library: library)).resolveConflicts(with: resolver, backupRoot: backupRoot)
            report.notesRemoved = resolutions.reduce(0) { $0 + $1.report.deletionsApplied }
            report.notesKeptEdited = resolutions.reduce(0) { $0 + $1.report.deletionsKeptEdited }
            report.growthWarning = resolutions.lazy.compactMap(\.growthWarning).first
            report.conflictsMerged = resolutions.count { resolution in
                switch resolution.outcome {
                case .merged, .versionsNotCleared: true
                case .leftAlone: false
                }
            }
        }
        if let hub { report.hub = await hub.syncNow() }
        return report
    }
}

/// The same sentences as the Mac, for notes another device removed.
public enum RemovalNotice {
    public static func text(removed: Int, kept: Int) -> String? {
        var lines: [String] = []
        if removed > 0 {
            lines.append(removed == 1 ? "1 note removed on another device was removed here."
                                      : "\(removed) notes removed on another device were removed here.")
        }
        if kept > 0 {
            lines.append(kept == 1 ? "1 note removed on another device was kept because it was edited here."
                                   : "\(kept) notes removed on another device were kept because they were edited here.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }
}
