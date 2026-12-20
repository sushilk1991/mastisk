import Foundation

/// The phone's library mirror belongs to one Mastisk. If the address changes to a different
/// server, the mirror (and what the sync remembers about it) is another library's: left in
/// place it would be merged into the new server and push its books and notes there, and the
/// old server's test data would show on the shelf. `decide` says what to do; `AppModel`
/// asks the person when changes were never sent.
public enum MirrorOwner {
    public enum Decision: Equatable, Sendable {
        /// Same server, or the first one: carry on. `remember` is true when the key is to be saved.
        case keep(remember: Bool)
        /// A different server and nothing unsent: clear the mirror.
        case reset
        /// A different server, but `pending` local changes never reached the old one.
        case ask(pending: Int)
    }

    /// Identifies a server: the same Mastisk under `HTTPS://Host:443/` and `https://host` is
    /// one key. Scheme, host (lowercased), port and path.
    public static func key(for url: URL) -> String {
        var parts = URLComponents()
        parts.scheme = url.scheme?.lowercased()
        parts.host = url.host()?.lowercased()
        parts.port = url.port == (url.scheme?.lowercased() == "https" ? 443 : 80) ? nil : url.port
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        parts.path = path
        return parts.string ?? url.absoluteString
    }

    /// - Parameters:
    ///   - stored: the key the mirror was last filled from; nil for a mirror nobody has recorded.
    ///   - pending: local changes the old server never received, asked only for when the keys differ.
    public static func decide(stored: String?, current: String, pending: @Sendable () async -> Int) async -> Decision {
        guard let stored else { return .keep(remember: true) }
        if stored == current { return .keep(remember: false) }
        let waiting = await pending()
        return waiting == 0 ? .reset : .ask(pending: waiting)
    }
}

extension CompanionStorage {
    /// Empties the library mirror and forgets what the sync knew about it. The queue of
    /// unsent Mastisk changes and conflict backups are user data and stay.
    public func resetLibraryMirror(_ fm: FileManager = .default) throws {
        if fm.fileExists(atPath: libraryRoot.path) { try fm.removeItem(at: libraryRoot) }
        try fm.createDirectory(at: libraryRoot.appendingPathComponent("Books", isDirectory: true), withIntermediateDirectories: true)
        if fm.fileExists(atPath: librarySyncState.path) { try fm.removeItem(at: librarySyncState) }
    }
}
