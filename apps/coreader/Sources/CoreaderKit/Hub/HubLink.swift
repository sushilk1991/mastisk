import Foundation

/// Where this person's Mastisk can be reached from their other devices, kept as
/// `hub.json` at the top of the library. The Mac writes it when it finds Mastisk; the
/// phone reads it, so nobody types a tailnet address. It travels with the library through
/// iCloud Drive and holds nothing but that address: no token, no content.
public struct HubLink: Sendable, Equatable, Codable {
    public static let fileName = "hub.json"

    /// An address that works from any device on the tailnet, such as
    /// `https://my-mac.example.ts.net:8443`.
    public var mastiskURL: URL
    public var updated: Date

    public init(mastiskURL: URL, updated: Date = Date()) {
        self.mastiskURL = mastiskURL
        self.updated = updated
    }

    public static func fileURL(inLibrary root: URL) -> URL {
        root.appendingPathComponent(fileName)
    }

    /// nil when the file is absent, not downloaded yet, or not something this app wrote.
    public static func read(fromLibrary root: URL) -> HubLink? {
        guard let data = try? Data(contentsOf: fileURL(inLibrary: root)),
              let link = try? LibraryJSON.decoder().decode(HubLink.self, from: data),
              isShareable(link.mastiskURL) else { return nil }
        return link
    }

    /// Writes the file only when the address changed, so an unchanged library is not
    /// touched (every write is a sync to every device). Returns whether it wrote.
    @discardableResult
    public static func write(_ url: URL, toLibrary root: URL, now: Date = Date()) throws -> Bool {
        guard isShareable(url) else { return false }
        if read(fromLibrary: root)?.mastiskURL == url { return false }
        let data = try LibraryJSON.encoder().encode(HubLink(mastiskURL: url, updated: now))
        try AtomicFile.write(data, to: fileURL(inLibrary: root))
        return true
    }

    /// Only an address another device could use is worth sharing: http(s), with a host
    /// that is not this machine. A loopback address would point the phone at itself.
    public static func isShareable(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        return !["localhost", "127.0.0.1", "::1", "0.0.0.0"].contains(host) && url.user == nil && url.password == nil
    }
}
