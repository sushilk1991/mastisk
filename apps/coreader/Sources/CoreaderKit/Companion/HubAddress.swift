import Foundation

/// The Mastisk address the phone uses, and where it came from.
public struct HubAddress: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// Typed in onboarding or Settings.
        case manual
        /// Filled in when the app was built (`CoreaderMastiskURL` in Info.plist).
        case buildDefault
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
    /// The typed address first, then the one built into the app, then nothing. A typed
    /// address that does not parse is passed over with a note, so a typo shows why the
    /// built-in one (or none) is in use.
    public static func resolve(manualEntry: String?, buildDefault: String?) -> HubAddressResolution {
        var note: String?
        if let text = manualEntry?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            switch parseManual(text) {
            case .success(let url): return HubAddressResolution(address: HubAddress(url: url, source: .manual), note: nil)
            case .failure(let error): note = error.localizedDescription
            }
        }
        if let text = buildDefault?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
           case .success(let url) = parseManual(text) {
            return HubAddressResolution(address: HubAddress(url: url, source: .buildDefault), note: note)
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
