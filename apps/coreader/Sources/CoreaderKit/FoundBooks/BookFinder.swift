#if os(macOS)
import Foundation

/// A book file somewhere outside the library: in a Downloads folder or in iCloud Drive.
public struct FoundBook: Sendable, Equatable, Identifiable {
    /// Absolute, on the Mac it was found on.
    public var path: String
    public var format: BookFormat
    public var size: Int64
    public var modified: Date
    /// False when iCloud holds the bytes and that Mac does not.
    public var downloaded: Bool
    /// The folder it is in, below the one searched; empty at the top.
    public var folder: String

    public var id: String { path }
    public var fileName: String { (path as NSString).lastPathComponent }
    public var name: String { (fileName as NSString).deletingPathExtension }
}

/// Another Mac on the person's Tailscale network.
public struct OtherMac: Sendable, Equatable, Hashable, Identifiable {
    public var name: String
    /// What ssh connects to: the Tailscale name, or the person's own ssh alias for that machine.
    public var host: String
    public var id: String { host }

    public init(name: String, host: String) {
        self.name = name
        self.host = host
    }

    /// The other Macs that are online, from `tailscale status --json`. When the person's ssh
    /// config has an entry for one, its alias is used, so its user name and key are too.
    public static func online(tailscaleStatus data: Data?, sshConfig: String = "") -> [OtherMac] {
        guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let peers = json["Peer"] as? [String: Any] else { return [] }
        let aliases = aliases(inSSHConfig: sshConfig)
        var macs: [OtherMac] = []
        for case let peer as [String: Any] in peers.values {
            guard peer["Online"] as? Bool == true, peer["OS"] as? String == "macOS",
                  let dns = (peer["DNSName"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased(),
                  isHostName(dns) else { continue }
            let known = [dns, String(dns.prefix { $0 != "." })] + (peer["TailscaleIPs"] as? [String] ?? [])
            let name = (peer["HostName"] as? String)?.nonEmpty ?? dns
            macs.append(OtherMac(name: name, host: known.lazy.compactMap { aliases[$0] }.first ?? dns))
        }
        return macs.sorted { ($0.name, $0.host) < ($1.name, $1.host) }
    }

    /// `HostName` to the first plain `Host` alias that names it.
    static func aliases(inSSHConfig text: String) -> [String: String] {
        var found: [String: String] = [:]
        var alias: String?
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).map(String.init)
            guard words.count > 1 else { continue }
            switch words[0].lowercased() {
            case "host": alias = words.dropFirst().first(where: isHostName)
            case "match": alias = nil
            case "hostname": if let alias, found[words[1].lowercased()] == nil { found[words[1].lowercased()] = alias }
            default: break
            }
        }
        return found
    }

    /// Letters, digits, dots, dashes, underscores, and no leading dash: nothing ssh could take for an option.
    static func isHostName(_ text: String) -> Bool {
        text.range(of: #"^[A-Za-z0-9_][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil
    }
}

public enum BookFinderError: Error, LocalizedError, Equatable {
    /// ssh reached the Mac and was turned away.
    case signIn
    case unreachable
    case noFolder
    case notAllowed
    case notDownloaded(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .signIn: "That Mac did not accept the sign-in."
        case .unreachable: "That Mac did not answer. Check that it is awake and that Remote Login is on in System Settings > General > Sharing."
        case .noFolder: "That folder is not on this Mac."
        case .notAllowed: "macOS did not allow it. For this Mac, allow Coreader in System Settings > Privacy & Security > Files and Folders. For another Mac, turn on “Allow full disk access for remote users” there, in General > Sharing > Remote Login."
        case .notDownloaded(let name): "iCloud has not delivered “\(name)” yet. Try again in a minute."
        case .failed(let detail): detail.isEmpty ? "The search did not finish." : detail
        }
    }
}

/// Finds book files on this Mac or on another one, and brings them here. Both go through the
/// same small shell script: run directly, or by ssh with the keys the person already uses. It
/// only ever reads, and nothing has to be installed on the other Mac.
public struct BookFinder: Sendable {
    public enum Place: String, Sendable, CaseIterable {
        case downloads = "Downloads"
        case iCloudDrive = "Library/Mobile Documents/com~apple~CloudDocs"
    }

    /// nil for this Mac, else what ssh connects to: `host` or `user@host`.
    var target: String?
    var home: URL
    private var ssh: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
        ssh = URL(fileURLWithPath: "/usr/bin/ssh")
    }

    /// Nil when the user name could not be one.
    public init?(mac: OtherMac, user: String = "", ssh: URL = URL(fileURLWithPath: "/usr/bin/ssh")) {
        self.init()
        let user = user.trimmingCharacters(in: .whitespaces)
        guard OtherMac.isHostName(mac.host), user.isEmpty || OtherMac.isHostName(user) else { return nil }
        target = user.isEmpty ? mac.host : "\(user)@\(mac.host)"
        self.ssh = ssh
    }

    // MARK: Find

    /// Every book file in the place, newest first.
    public func find(in place: Place) async throws -> [FoundBook] {
        let listing = FileManager.default.temporaryDirectory.appendingPathComponent("coreader-find-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: listing) }
        // iCloud Drive can take a minute: macOS fetches folders it has not listed before.
        try await run(Self.findScript(place), output: listing, timeout: place == .iCloudDrive ? 300 : 90)
        return Self.parse(try Data(contentsOf: listing))
    }

    /// Coreader's own folder is left out: those books are in the library.
    static func findScript(_ place: Place) -> String {
        """
        cd "$HOME" || exit 66
        d=\(quoted(place.rawValue))
        [ -d "$d" ] || exit 66
        /bin/ls "$d" >/dev/null 2>&1 || exit 77
        printf '%s\\n' "$HOME/$d"
        /usr/bin/find "$HOME/$d" -maxdepth 8 \\( -name '.?*' -o -name CoReader -o -name node_modules -o -name '*.app' -o -name '*.epub' -type d \\) -prune -o \
        -type f \\( \(extensions.map { "-iname '*.\($0)'" }.joined(separator: " -o ")) \\) -print0 2>/dev/null \
        | /usr/bin/xargs -0 /usr/bin/stat -f '%z%t%m%t%f%t%N'
        exit 0
        """
    }

    static let extensions = ["epub", "pdf", "mobi", "prc", "azw3", "azw"]

    /// The first line is the folder searched; each other line is size, time, flags and path.
    static func parse(_ data: Data) -> [FoundBook] {
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        guard let root = lines.first else { return [] }
        return lines.dropFirst().compactMap { line -> FoundBook? in
            let parts = line.split(separator: "\t", maxSplits: 3).map(String.init)
            guard parts.count == 4, let size = Int64(parts[0]), let time = TimeInterval(parts[1]), let flags = UInt32(parts[2]),
                  parts[3].hasPrefix(root + "/"), let format = BookFormat(fileExtension: (parts[3] as NSString).pathExtension) else { return nil }
            let folder = (String(parts[3].dropFirst(root.count + 1)) as NSString).deletingLastPathComponent
            // SF_DATALESS: the file is listed, its bytes are in iCloud.
            return FoundBook(path: parts[3], format: format, size: size, modified: Date(timeIntervalSince1970: time),
                             downloaded: flags & 0x4000_0000 == 0, folder: folder)
        }
        .sorted { ($1.modified, $0.path) < ($0.modified, $1.path) }
    }

    // MARK: Fetch

    /// A readable copy of the book in `directory`, under its own name. On another Mac, and in
    /// iCloud, the file is first asked for and waited on.
    public func fetch(_ book: FoundBook, to directory: URL) async throws -> URL {
        let file = directory.appendingPathComponent(book.fileName)
        try await run(Self.fetchScript(book.path), output: file, timeout: 900)
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
        // A connection that drops part-way must not leave half a book in the library.
        guard size == book.size else { throw BookFinderError.failed("Only part of “\(book.fileName)” arrived. Try again.") }
        return file
    }

    static func fetchScript(_ path: String) -> String {
        """
        f=\(quoted(path))
        [ -e "$f" ] || { echo "The file is no longer there." >&2; exit 1; }
        ready() { /usr/bin/head -c 1 "$f" >/dev/null 2>&1; }
        if ! ready; then
          /usr/bin/brctl download "$f" >/dev/null 2>&1
          n=0
          until ready; do n=$((n+1)); [ $n -gt 180 ] && exit 75; sleep 1; done
        fi
        exec /bin/cat "$f"
        """
    }

    static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

    // MARK: Run

    private func run(_ script: String, output: URL, timeout: TimeInterval) async throws {
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "en_US.UTF-8"
        if target == nil { environment["HOME"] = home.path }
        // BatchMode: never stop to ask for a password nobody can see being asked for.
        let arguments = target.map {
            ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=15", "-o", "StrictHostKeyChecking=accept-new",
             "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes", "--", $0, "/bin/sh -s"]
        } ?? ["-s"]
        let command = CoverCommand(executable: target == nil ? URL(fileURLWithPath: "/bin/sh") : ssh, arguments: arguments, environment: environment,
                                   workingDirectory: FileManager.default.temporaryDirectory, timeout: timeout,
                                   input: Data(script.utf8), outputFile: output)
        let result: CoverCommandResult
        do { result = try await CoverProcessRunner().run(command) } catch is CancellationError { throw CancellationError() } catch {
            throw BookFinderError.failed(error.localizedDescription)
        }
        if result.timedOut { throw BookFinderError.failed("It took too long and was stopped.") }
        switch result.status {
        case 0: return
        case 66: throw BookFinderError.noFolder
        case 77: throw BookFinderError.notAllowed
        case 75: throw BookFinderError.notDownloaded(output.deletingPathExtension().lastPathComponent)
        case 255 where target != nil:
            throw result.output.contains("Permission denied") || result.output.contains("Too many authentication failures")
                ? BookFinderError.signIn : BookFinderError.unreachable
        default: throw BookFinderError.failed(String(result.output.suffix(200)).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
#endif
