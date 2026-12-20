import Foundation

/// The phone's library mirror belongs to one Mastisk. If the address changes to a different
/// server, the mirror (and what the sync remembers about it) is another library's: left in
/// place it would be merged into the new server and push its books and notes there, and the
/// old server's test data would show on the shelf. `decide` says what to do; `AppModel`
/// asks the person when changes were never sent.
///
/// "The same server" means the same daemon, not the same address: Mastisk reports a stable
/// `instance_id` in `/api/health`, so moving from its tailnet IP to its HTTPS name keeps the
/// mirror. A daemon that gives no id (an older one, or one that cannot be reached right
/// now) is told apart by address alone.
public enum MirrorOwner {
    /// Who the mirror was filled from.
    public struct Owner: Equatable, Sendable {
        /// `id:<instance id>` when the daemon gave one, else the address key.
        public var key: String
        /// The address key of the last address used, to compare when an id is missing.
        public var address: String

        public init(key: String, address: String) {
            self.key = key
            self.address = address
        }

        public init(url: URL, instanceID: String?) {
            let address = MirrorOwner.key(for: url)
            self.init(key: instanceID.map { "id:\($0)" } ?? address, address: address)
        }

        var hasID: Bool { key.hasPrefix("id:") }
    }

    /// What asking the server for its identity returned.
    public enum Lookup: Equatable, Sendable {
        case id(String)
        /// It answered without an id (an older Mastisk).
        case noID
        /// It did not answer.
        case unreachable

        public var instanceID: String? { if case .id(let id) = self { id } else { nil } }
    }

    public enum Decision: Equatable, Sendable {
        /// Same server, or the first one: carry on. `update` is what to record, nil for no change.
        case keep(update: Owner?)
        /// A different server and nothing unsent: clear the mirror.
        case reset
        /// A different server, but `pending` local changes never reached the old one.
        case ask(pending: Int)
        /// A different address that cannot be identified because it did not answer. Nothing is
        /// wiped on a guess; the next sync looks again.
        case later
    }

    /// Normalises an address: the same Mastisk under `HTTPS://Host:443/` and `https://host` is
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
    ///   - stored: who the mirror was last filled from; nil for a mirror nobody has recorded.
    ///   - url: the address now in use, and `lookup` what it said about itself.
    ///   - pending: local changes the old server never received, asked only for when the servers differ.
    public static func decide(stored: Owner?, url: URL, lookup: Lookup, pending: @Sendable () async -> Int) async -> Decision {
        var current = Owner(url: url, instanceID: lookup.instanceID)
        guard let stored else { return .keep(update: current) }
        let same: Bool
        if stored.hasID, current.hasID {
            same = stored.key == current.key
        } else {
            same = stored.address == current.address
        }
        if same {
            // Never trade a known id for an address key when the server just did not say.
            if stored.hasID, !current.hasID { current.key = stored.key }
            return .keep(update: current == stored ? nil : current)
        }
        if lookup == .unreachable { return .later }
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
