import Foundation

/// What the Hub last heard from Mastisk, one JSON file per key, so a screen can show
/// something while offline. It is only a cache: anything in it may be deleted at any time
/// (the OS may even do it), so nothing depends on it, and a file that cannot be read is
/// treated as never having been there.
public struct HubCache: Sendable {
    public struct Entry: Sendable, Equatable {
        public var body: Data
        public var fetchedAt: Date
    }

    private struct File: Codable {
        var fetchedAt: Date
        /// The body as text, so the file can be read by a person debugging it. Mastisk
        /// answers JSON, which is always valid UTF-8.
        var body: String
    }

    public let directory: URL
    private let now: @Sendable () -> Date

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.now = now
    }

    public func read(_ key: String) -> Entry? {
        let url = fileURL(key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let file = try? LibraryJSON.decoder().decode(File.self, from: data) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return Entry(body: Data(file.body.utf8), fetchedAt: file.fetchedAt)
    }

    /// Failing to write is not an error worth surfacing: the next refresh tries again.
    public func write(_ key: String, body: Data) {
        guard let text = String(data: body, encoding: .utf8),
              let data = try? LibraryJSON.encoder(pretty: false).encode(File(fetchedAt: now(), body: text)) else { return }
        try? AtomicFile.write(data, to: fileURL(key))
    }

    public func remove(_ key: String) {
        try? FileManager.default.removeItem(at: fileURL(key))
    }

    /// Deletes this cache's files only; anything else in the folder is left alone.
    public func removeAll() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" { try? FileManager.default.removeItem(at: file) }
    }

    /// Keeps only the `count` most recently fetched entries whose key starts with `prefix`
    /// (all entries when it is empty); older ones are deleted, as are unreadable ones. This is
    /// the size guard for keys that grow without bound, such as one entry per article.
    public func prune(keepingNewest count: Int, keysWithPrefix prefix: String = "") {
        // Escaping is per character, so the escaped prefix is a prefix of every escaped key.
        let escaped = HubRequest.segment(prefix)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var entries: [(file: URL, fetchedAt: Date)] = []
        for file in files where file.pathExtension == "json" && file.lastPathComponent.hasPrefix(escaped) {
            if let data = try? Data(contentsOf: file), let stored = try? LibraryJSON.decoder().decode(File.self, from: data) {
                entries.append((file, stored.fetchedAt))
            } else {
                try? FileManager.default.removeItem(at: file)
            }
        }
        // Name breaks ties so the same entries survive every time.
        entries.sort { ($0.fetchedAt, $1.file.lastPathComponent) > ($1.fetchedAt, $0.file.lastPathComponent) }
        for entry in entries.dropFirst(max(count, 0)) { try? FileManager.default.removeItem(at: entry.file) }
    }

    private func fileURL(_ key: String) -> URL {
        directory.appendingPathComponent(HubRequest.segment(key) + ".json")
    }
}
