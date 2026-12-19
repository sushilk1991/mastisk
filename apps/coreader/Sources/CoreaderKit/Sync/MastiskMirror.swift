import Foundation

/// Where the Mac keeps its mirror of the library a Mastisk serves, and what to call that
/// Mastisk in the UI. The mirror is outside iCloud: iCloud must not also sync a folder
/// that `RemoteLibrarySync` keeps in step with a server.
public enum MastiskMirror {
    /// `<support>/Mirror/<host-port>`: one folder per server, so switching servers never
    /// mixes two libraries.
    public static func root(for server: URL, support: URL) -> URL {
        support.appendingPathComponent("Mirror", isDirectory: true).appendingPathComponent(slug(for: server), isDirectory: true)
    }

    /// The sync state (ETags and hashes) sits beside the mirror, not inside it.
    public static func stateFile(for server: URL, support: URL) -> URL {
        support.appendingPathComponent("Mirror", isDirectory: true).appendingPathComponent(slug(for: server) + ".sync.json")
    }

    /// `host-port`, with the scheme's default port spelled out, and nothing but letters,
    /// digits, `.` and `-`.
    public static func slug(for server: URL) -> String {
        let port = server.port ?? (server.scheme == "http" ? 80 : 443)
        let text = "\(server.host ?? "host")-\(port)"
        return String(text.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? $0 : "_" })
    }

    /// The machine's short name for a status line: `anvitis-mac-mini` for
    /// `anvitis-mac-mini.tailnet.ts.net`, "this Mac" for a loopback address.
    public static func displayName(of server: URL) -> String {
        guard let host = server.host else { return "Mastisk" }
        if ["127.0.0.1", "localhost", "::1"].contains(host) { return "this Mac" }
        return host.split(separator: ".").first.map(String.init) ?? host
    }
}
