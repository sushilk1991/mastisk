import CoreaderKit
import Foundation
import Observation
import UIKit

enum AppTab: Hashable {
    case library, notebook, mastisk, settings
}

/// What Settings shows after "Test connection".
struct ConnectionResult: Equatable {
    var text: String
    var isOK: Bool
}

/// The phone's app state: where the library is, the books on the shelf, the Mastisk store,
/// and the sync that keeps both current. Decisions live in CoreaderKit; this holds the
/// results and calls the actors that do the file and network work off the main actor.
@MainActor
@Observable
final class AppModel {
    private enum Keys {
        static let bookmark = "library.folderBookmark"
        static let manualAddress = "hub.manualAddress"
    }

    var tab: AppTab = .library
    /// Navigation held here (not in the views) so a link or the debug route can set it.
    var libraryPath: [String] = []
    var hubSection: HubSection = .today
    var hubPath: [ArticleRoute] = []
    var hubSheet: HubSheet?
    /// The open book, shown full screen.
    var session: ReaderModel?

    // Library
    private(set) var libraryState: LibraryAccessState = .notChosen
    private(set) var books: [BookEntry] = []
    private(set) var booksLoaded = false
    private(set) var library: LibraryStore?
    private(set) var writer: LibraryWriter?
    var folderError: String?
    /// Bumped whenever the library on disk was re-read, so lists that keep their own copy
    /// (the notebook, covers) load again.
    private(set) var libraryTick = 0

    // Mastisk
    private(set) var hub: HubStore?
    private(set) var screens: HubScreens?
    private(set) var hubAddress = HubAddressResolution(address: nil, note: nil)
    private(set) var hubProblem: String?
    var hubStatus: HubStatus?
    private var hubURL: URL?

    #if DEBUG
    /// How the debug route resolved ("ok" or why not); nil until tried.
    var debugRouteResult: String?
    #endif

    private(set) var isSyncing = false
    /// When the phone last tried to reach Mastisk (a sync), whether or not it answered.
    private(set) var lastHubAttempt: Date?
    /// Notes another device removed, said once after a sync until the person dismisses it.
    var removalNotice: String?
    private(set) var lastSync: Date?

    private let defaults = UserDefaults.standard
    private let access = LibraryFolderAccess()
    private let syncer = CompanionSync()
    private let storage = CompanionStorage.standard()

    var manualAddress: String { defaults.string(forKey: Keys.manualAddress) ?? "" }

    // MARK: Launch and foreground

    func start() async {
        openLibrary()
        await configureHub()
        await reloadBooks()
        #if DEBUG
        await debugBeforeSync()
        #endif
        await sync()
        #if DEBUG
        await debugAfterSync()
        #endif
    }

    /// Every return to the foreground: merge sync conflicts, send what is queued, refresh.
    func foregrounded() async {
        if library == nil { openLibrary() }
        await sync()
    }

    func sync() async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        await configureHub()
        let report = await syncer.run(library: library, writer: writer, backupRoot: storage.conflictBackups, hub: hub)
        if let status = report.hub { hubStatus = status }
        if report.hub != nil, !report.skipped { lastHubAttempt = Date() }
        if !report.skipped { lastSync = Date() }
        if let notice = report.notice { removalNotice = notice }
        if report.libraryChanged { await reloadBooks() }
        if report.downloadsRequested > 0 {
            // Metadata iCloud was asked for lands a moment later.
            Task { try? await Task.sleep(for: .seconds(4)); await reloadBooks() }
        }
        if let hub, report.hub?.isReachable == true {
            await hub.prefetchDigestArticles()
        }
        await screens?.showCurrent()
    }

    // MARK: Library folder

    /// True only in a Debug build launched with `COREADER_LIBRARY`: the folder is fixed, the
    /// picker is hidden and no saved bookmark is read or written.
    var libraryIsPinned: Bool {
        #if DEBUG
        DebugEnvironment.current.library != nil
        #else
        false
        #endif
    }

    private func openLibrary() {
        #if DEBUG
        let override = DebugEnvironment.current.library
        #else
        let override: String? = nil
        #endif
        let pinned = libraryIsPinned
        let outcome = access.open(override: override, bookmark: pinned ? nil : defaults.data(forKey: Keys.bookmark))
        if !pinned {
            if let renewed = outcome.renewedBookmark { defaults.set(renewed, forKey: Keys.bookmark) }
            if outcome.discardBookmark { defaults.removeObject(forKey: Keys.bookmark) }
        }
        apply(access.state)
    }

    private func apply(_ state: LibraryAccessState) {
        libraryState = state
        if let root = state.root {
            let store = LibraryStore(root: root)
            library = store
            writer = LibraryWriter(library: store)
        } else {
            library = nil
            writer = nil
            books = []
            booksLoaded = false
        }
    }

    /// Result of the folder picker.
    func folderPicked(_ result: Result<[URL], Error>) {
        guard !libraryIsPinned else { return }
        switch result {
        case .failure(let error):
            folderError = error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            do {
                let bookmark = try access.adopt(picked: url)
                defaults.set(bookmark, forKey: Keys.bookmark)
                folderError = nil
                apply(access.state)
                Task {
                    await configureHub()
                    await reloadBooks()
                    await sync()
                }
            } catch {
                folderError = error.localizedDescription
            }
        }
    }

    func reloadBooks() async {
        guard let writer else { return }
        if let loaded = try? await writer.books() { books = loaded }
        booksLoaded = true
        libraryTick += 1
    }

    func entry(id: String) -> BookEntry? { books.first { $0.id == id } }

    func replace(_ entry: BookEntry) {
        if let index = books.firstIndex(where: { $0.id == entry.id }) { books[index] = entry }
    }

    /// Edits `book.json` as it is on disk now. Returns an error text to show, or nil.
    @discardableResult
    func updateBook(_ entry: BookEntry, _ change: @escaping @Sendable (Book) -> Book) async -> String? {
        guard let writer else { return "The library is not open." }
        do {
            replace(try await writer.updateBook(entry, change))
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Reading

    func open(_ entry: BookEntry, link: DeepLink? = nil) {
        guard let writer, session == nil else { return }
        session = ReaderModel(entry: entry, link: link, writer: writer) { [weak self] updated in self?.replace(updated) }
    }

    func closeReader() {
        session = nil
    }

    /// `coreader://open?book=…` from a note, the Mac or an agent.
    func handle(url: URL) {
        guard let link = DeepLink(url: url) else { return }
        let id: String
        switch link {
        case .book(let bookID), .annotation(let bookID, _), .location(let bookID, _): id = bookID
        }
        guard let entry = entry(id: id) else { return }
        open(entry, link: link)
    }

    // MARK: Mastisk

    /// Builds the Hub store for the address in use, when there is one. The address can change
    /// under it (the Mac rewrites `hub.json`; a download lands), so this runs on each sync.
    func configureHub() async {
        // `hub.json` can be an iCloud file that is not here yet; reading it is not done on
        // the main actor.
        let resolved = await Self.resolveAddress(root: libraryState.root, manual: manualAddress)
        #if DEBUG
        let resolution = DebugEnvironment.current.mastiskURL.map {
            HubAddressResolution(address: HubAddress(url: $0, source: .manual), note: "Address set by COREADER_MASTISK_URL (debug build).")
        } ?? resolved
        #else
        let resolution = resolved
        #endif
        hubAddress = resolution
        guard let url = resolution.address?.url else {
            hub = nil
            screens = nil
            hubURL = nil
            hubProblem = nil
            return
        }
        guard url != hubURL || hub == nil else { return }
        do {
            let store = try HubStore(transport: URLSessionHubTransport(baseURL: url),
                                     cacheDirectory: storage.hubCache(for: url), outboxFile: storage.outboxFile)
            hub = store
            screens = HubScreens(hub: store)
            hubURL = url
            hubProblem = nil
            Task {
                await screens?.showCurrent()
                hubStatus = await store.status()
            }
        } catch {
            hub = nil
            screens = nil
            hubURL = nil
            hubProblem = "The list of changes waiting for Mastisk could not be opened, so nothing was started to avoid overwriting it: \(error.localizedDescription)"
        }
    }

    private nonisolated static func resolveAddress(root: URL?, manual: String) async -> HubAddressResolution {
        HubAddressing.resolve(libraryRoot: root, manualEntry: manual)
    }

    func saveManualAddress(_ text: String) async {
        defaults.set(text.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.manualAddress)
        await configureHub()
    }

    func refreshStatus() async {
        if let hub { hubStatus = await hub.status() }
    }

    /// Calls `health` on the address the app would use: the typed one when `hub.json` has
    /// none, else the resolved one.
    func testConnection(typed: String) async -> ConnectionResult {
        let url: URL
        #if DEBUG
        let pinnedURL = DebugEnvironment.current.mastiskURL
        #else
        let pinnedURL: URL? = nil
        #endif
        if let pinnedURL {
            url = pinnedURL
        } else if hubAddress.address?.source == .hubFile, let resolved = hubAddress.address?.url {
            url = resolved
        } else {
            switch HubAddressing.parseManual(typed) {
            case .success(let parsed): url = parsed
            case .failure(let error): return ConnectionResult(text: error.localizedDescription, isOK: false)
            }
        }
        do {
            let health = try await MastiskAPI(transport: URLSessionHubTransport(baseURL: url)).health()
            return health.ok ? ConnectionResult(text: "Connected to \(url.host() ?? "Mastisk").", isOK: true)
                             : ConnectionResult(text: "Mastisk answered, but reports it is not healthy.", isOK: false)
        } catch {
            return ConnectionResult(text: HubErrorText.message(for: error), isOK: false)
        }
    }
}
