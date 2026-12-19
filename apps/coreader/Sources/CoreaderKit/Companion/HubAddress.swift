import Foundation

/// The Mastisk address the phone uses, and where it came from.
public struct HubAddress: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// `hub.json` in the library, written by the Mac.
        case hubFile
        /// Typed in Settings.
        case manual
    }
    public var url: URL
    public var source: Source

    public init(url: URL, source: Source) {
        self.url = url
        self.source = source
    }
}

public struct HubAddressResolution: Sendable, Equatable {
    /// nil: no usable address, so the Hub screens say so instead of trying.
    public var address: HubAddress?
    /// Why a candidate was passed over, to show in Settings.
    public var note: String?

    public init(address: HubAddress?, note: String?) {
        self.address = address
        self.note = note
    }
}

public enum ManualAddressError: Error, Equatable, LocalizedError {
    case empty
    case notHTTPS
    case invalid
    case thisPhone
    case hasCredentials

    public var errorDescription: String? {
        switch self {
        case .empty: "Enter the address of your Mastisk, such as https://my-mac.example.ts.net:8443."
        case .notHTTPS: "Only https:// addresses work. Mastisk on your tailnet is served over https."
        case .invalid: "That does not look like an address."
        case .thisPhone: "localhost points at this phone, not at your Mastisk. Use the tailnet address."
        case .hasCredentials: "Leave the user name and password out of the address."
        }
    }
}

public enum HubAddressing {
    /// `hub.json` first, then the typed address, then nothing. The file wins because the
    /// Mac keeps it current when Mastisk moves; a typed address is for a library without one.
    public static func resolve(libraryRoot: URL?, manualEntry: String?) -> HubAddressResolution {
        var note: String?
        if let root = libraryRoot, let link = HubLink.read(fromLibrary: root) {
            if link.mastiskURL.scheme?.lowercased() == "https" {
                return HubAddressResolution(address: HubAddress(url: link.mastiskURL, source: .hubFile), note: nil)
            }
            note = "hub.json holds an http:// address. This app connects over https only."
        }
        if let text = manualEntry?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            switch parseManual(text) {
            case .success(let url): return HubAddressResolution(address: HubAddress(url: url, source: .manual), note: note)
            case .failure(let error): note = note ?? error.localizedDescription
            }
        }
        return HubAddressResolution(address: nil, note: note)
    }

    /// Accepts `host`, `host:port` and full https URLs. Query and fragment are dropped; a
    /// path is kept (a reverse proxy may serve Mastisk under one).
    public static func parseManual(_ text: String) -> Result<URL, ManualAddressError> {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.empty) }
        if let range = text.range(of: "://") {
            guard text[..<range.lowerBound].lowercased() == "https" else { return .failure(.notHTTPS) }
        } else {
            text = "https://" + text
        }
        guard var parts = URLComponents(string: text), let host = parts.host, !host.isEmpty else { return .failure(.invalid) }
        if parts.user != nil || parts.password != nil { return .failure(.hasCredentials) }
        parts.scheme = "https"
        parts.query = nil
        parts.fragment = nil
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard let url = parts.url else { return .failure(.invalid) }
        // Reuses the Mac's rule for what is worth sharing: not this machine.
        guard HubLink.isShareable(url) else { return .failure(.thisPhone) }
        return .success(url)
    }
}
