import Foundation

/// Where the phone stands with the Coreader folder in iCloud Drive.
public enum LibraryAccessState: Sendable, Equatable {
    /// Nothing chosen yet: show the folder picker.
    case notChosen
    /// Something was chosen but cannot be used now. The text says why and is shown as is;
    /// the person's way out is always to choose the folder again.
    case notReachable(String)
    case ready(URL)

    public var root: URL? {
        if case .ready(let url) = self { url } else { nil }
    }
}

/// Turns a folder the person picked into bookmark data and back. A seam, so stale and
/// broken bookmarks can be tested without a real iCloud Drive.
public protocol BookmarkCodec: Sendable {
    func makeBookmark(for url: URL) throws -> Data
    func resolve(_ data: Data) throws -> (url: URL, isStale: Bool)
}

/// iOS bookmarks to a picked folder need no option; macOS-only `.withSecurityScope` is
/// deliberately not used, since this runs on iOS and in tests.
public struct SystemBookmarkCodec: BookmarkCodec {
    public init() {}

    public func makeBookmark(for url: URL) throws -> Data {
        try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    public func resolve(_ data: Data) throws -> (url: URL, isStale: Bool) {
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        return (url, stale)
    }
}

/// `startAccessingSecurityScopedResource` and its pair, as a seam so tests can check the
/// calls balance.
public protocol SecurityScoping: Sendable {
    func start(_ url: URL) -> Bool
    func stop(_ url: URL)
}

public struct SystemSecurityScope: SecurityScoping {
    public init() {}
    public func start(_ url: URL) -> Bool { url.startAccessingSecurityScopedResource() }
    public func stop(_ url: URL) { url.stopAccessingSecurityScopedResource() }
}

/// Owns the security-scoped access to the library folder for as long as it is open, so the
/// rest of the app reads and writes plain files. Open once at launch; `close()` (or
/// opening again) ends the access it started, and only that.
@MainActor
public final class LibraryFolderAccess {
    /// What the caller should do with the saved bookmark after `open`.
    public struct Outcome: Sendable, Equatable {
        /// The saved bookmark was stale but the folder is fine: save this one instead.
        public var renewedBookmark: Data?
        /// The saved bookmark is useless: forget it.
        public var discardBookmark = false
    }

    public private(set) var state: LibraryAccessState = .notChosen

    private let codec: any BookmarkCodec
    private let scope: any SecurityScoping
    private var scoped: URL?

    public init(codec: any BookmarkCodec = SystemBookmarkCodec(), scope: any SecurityScoping = SystemSecurityScope()) {
        self.codec = codec
        self.scope = scope
    }

    /// Debug override first (an absolute path, for running against a fixture library), then
    /// the saved bookmark. A stale bookmark that still leads to the folder is renewed.
    @discardableResult
    public func open(override: String?, bookmark: Data?) -> Outcome {
        close()
        if let path = override?.trimmingCharacters(in: .whitespaces), path.hasPrefix("/") {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            state = Self.reachable(folder, lenient: true)
            return Outcome()
        }
        guard let bookmark else {
            state = .notChosen
            return Outcome()
        }
        let resolved: (url: URL, isStale: Bool)
        do {
            resolved = try codec.resolve(bookmark)
        } catch {
            state = .notReachable("The Coreader folder you chose can no longer be found. Choose it again.")
            return Outcome(discardBookmark: true)
        }
        begin(resolved.url)
        state = Self.reachable(resolved.url, lenient: true)
        guard case .ready = state else {
            if resolved.isStale {
                end()
                state = .notReachable("The Coreader folder you chose is no longer available. Choose it again.")
                return Outcome(discardBookmark: true)
            }
            return Outcome()
        }
        // The scope has to be open to make a bookmark of the folder; if that fails the old
        // one still works and renewal is tried again next launch.
        return Outcome(renewedBookmark: resolved.isStale ? try? codec.makeBookmark(for: resolved.url) : nil)
    }

    /// Takes a folder fresh from the picker (already security-scoped). Strict: it has to
    /// look like a Coreader library. Returns the bookmark to save, or throws with a message
    /// fit to show; the previous state is kept on failure.
    public func adopt(picked: URL) throws -> Data {
        let opened = scope.start(picked)
        let root: URL
        switch Self.reachable(picked, lenient: false) {
        case .ready(let found): root = found
        case .notReachable(let why):
            if opened { scope.stop(picked) }
            throw LibraryFolderError.rejected(why)
        case .notChosen:
            if opened { scope.stop(picked) }
            throw LibraryFolderError.rejected("No folder was chosen.")
        }
        let bookmark: Data
        do {
            bookmark = try codec.makeBookmark(for: picked)
        } catch {
            if opened { scope.stop(picked) }
            throw LibraryFolderError.noBookmark(error.localizedDescription)
        }
        close()
        scoped = opened ? picked : nil
        state = .ready(root)
        return bookmark
    }

    public func close() {
        end()
        state = .notChosen
    }

    private func begin(_ url: URL) {
        if scope.start(url) { scoped = url }
    }

    private func end() {
        if let scoped { scope.stop(scoped) }
        scoped = nil
    }

    /// `picked` may be the library itself or the folder that holds it (iCloud Drive, with
    /// `Coreader` inside), since people choose either. Lenient mode accepts any readable
    /// folder as is: a library that was fine before does not become unusable because a
    /// sync has not delivered `Books` yet.
    static func reachable(_ picked: URL, lenient: Bool) -> LibraryAccessState {
        let fm = FileManager.default
        guard (try? fm.contentsOfDirectory(atPath: picked.path)) != nil else {
            return .notReachable("The Coreader folder is not available right now. Is iCloud Drive on?")
        }
        func hasBooks(_ folder: URL) -> Bool {
            var isDirectory: ObjCBool = false
            return fm.fileExists(atPath: folder.appendingPathComponent("Books").path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        if hasBooks(picked) { return .ready(picked) }
        let inner = picked.appendingPathComponent("Coreader", isDirectory: true)
        if hasBooks(inner) { return .ready(inner) }
        return lenient ? .ready(picked) : .notReachable(LibraryFolderError.notALibraryText)
    }
}

public enum LibraryFolderError: LocalizedError, Equatable {
    /// The picked folder cannot be used; the text says why.
    case rejected(String)
    case noBookmark(String)

    static let notALibraryText = "That folder does not look like a Coreader library (it has no Books folder). Choose the Coreader folder in iCloud Drive."

    public var errorDescription: String? {
        switch self {
        case .rejected(let why):
            why
        case .noBookmark(let why):
            "Could not remember that folder: \(why)"
        }
    }
}
