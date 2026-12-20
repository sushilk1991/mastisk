import CoreaderKit
import Foundation
import Observation
import UIKit

/// What Settings shows after "Test connection".
struct ConnectionResult: Equatable {
    var text: String
    var isOK: Bool
}

/// The phone's app state: the library mirror, the books on the shelf, the Mastisk store,
/// and the syncs that keep both current. Decisions live in CoreaderKit; this holds the
/// results and calls the actors that do the file and network work off the main actor.
@MainActor
@Observable
final class AppModel {
    private enum Keys {
        static let manualAddress = "hub.manualAddress"
        static let hasSynced = "library.hasSynced"
        static let lastLibrarySync = "library.lastSync"
    }

    /// Where the app is. Navigation is held here (not in the views) so a link or the debug
    /// route can set it: the section, and the screens pushed on each section's stack.
    var section: AppSection = .library
    var paths: [AppSection: [AppRoute]] = [:]
    var hubSheet: HubSheet?
    /// Text for the Search screen to start with; it takes it once.
    var searchSeed: String?
    /// The wiki graph and the local books graph, loaded once and shared by Graph, Insights and a book's Related list.
    let graphStore = GraphStore()
    /// An article id another screen wants to see in the Graph; the Graph screen takes it and clears it.
    var graphFocusID: String?
    var graphSource: GraphSource = .wiki
    /// The open book, shown full screen.
    var session: ReaderModel?
    /// The Ask thread shown over the reader (a question about a selection).
    var askSheet = false
    /// Set by the Ask screen while it shows its list and thread side by side, so no thread is pushed.
    var usesSplitLayout = false

    // Library
    private(set) var books: [BookEntry] = []
    private(set) var booksLoaded = false
    private(set) var library: LibraryStore?
    private(set) var writer: LibraryWriter?
    /// Bumped whenever the library on disk was re-read, so lists that keep their own copy
    /// (the notebook, covers) load again.
    private(set) var libraryTick = 0
    /// Books whose file is not in the mirror yet (shown with a cloud glyph; opened by download).
    private(set) var notDownloaded: Set<String> = []
    /// The mirror has been filled from Mastisk at least once, so it works offline from now on.
    private(set) var hasSynced = UserDefaults.standard.bool(forKey: Keys.hasSynced)
    private(set) var lastLibrarySync = UserDefaults.standard.object(forKey: Keys.lastLibrarySync) as? Date
    /// Local changes the server has not received.
    private(set) var pendingChanges = 0
    /// Why the last library sync did not finish; nil after a good one.
    private(set) var libraryProblem: String?
    private(set) var libraryOffline = false
    private(set) var isConnecting = false
    private var remote: RemoteLibrarySync?
    private var remoteURL: URL?
    private var scheduler: SyncScheduler?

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
    private(set) var lastSync: Date?
    /// A link that led nowhere (a book not on this phone yet), said once.
    var linkNotice: String?
    /// A web page opened from a link, shown in the in-app browser.
    var webPage: WebPage?

    private let defaults = UserDefaults.standard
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

    /// Every return to the foreground: sync, and keep syncing every 30 s while it lasts.
    func foregrounded() async {
        if library == nil { openLibrary() }
        await scheduler?.setActive(true)
        await sync()
    }

    func backgrounded() async {
        await scheduler?.setActive(false)
    }

    func sync() async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        await configureHub()
        await syncLibrary()
        let report = await syncer.run(hub: hub)
        if let status = report.hub { hubStatus = status }
        if report.hub != nil, !report.skipped { lastHubAttempt = Date() }
        if !report.skipped { lastSync = Date() }
        if let hub, report.hub?.isReachable == true {
            await hub.prefetchDigestArticles()
        }
        await screens?.showCurrent()
    }

    // MARK: Library mirror

    /// True only in a Debug build launched with `COREADER_LIBRARY` (the UI tests): the
    /// library is that fixture folder and is not synced.
    var libraryIsPinned: Bool {
        #if DEBUG
        DebugEnvironment.current.library != nil
        #else
        false
        #endif
    }

    /// The Library and Notebook tabs show the connect prompt until the first sync worked.
    var needsConnection: Bool { !hasSynced && !libraryIsPinned }

    private func openLibrary() {
        #if DEBUG
        let pinned = DebugEnvironment.current.library.map { URL(fileURLWithPath: $0, isDirectory: true) }
        #else
        let pinned: URL? = nil
        #endif
        let root = pinned ?? storage.libraryRoot
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("Books", isDirectory: true), withIntermediateDirectories: true)
        let scheduler = SyncScheduler { [weak self] in await self?.syncLibrary() }
        self.scheduler = scheduler
        let store = LibraryStore(root: root)
        library = store
        // A local write is sent about 2 s later.
        writer = LibraryWriter(library: store, didWrite: { Task { await scheduler.touch() } })
    }

    /// One pass of the library sync: what Mastisk changed comes in, what changed here goes out.
    func syncLibrary() async {
        guard let remote else { return }
        let report = await remote.sync()
        guard !report.skipped else { return }
        pendingChanges = report.pending
        libraryOffline = report.offline
        if report.offline {
            libraryProblem = nil
        } else {
            libraryProblem = report.problems.first
            if report.problems.isEmpty || report.downloaded > 0 {
                let now = Date()
                lastLibrarySync = now
                defaults.set(now, forKey: Keys.lastLibrarySync)
                if !hasSynced {
                    hasSynced = true
                    defaults.set(true, forKey: Keys.hasSynced)
                }
            }
        }
        if report.libraryChanged || !booksLoaded { await reloadBooks() }
        if report.libraryChanged { await session?.libraryChanged() }
    }

    func refreshPending() async {
        if let remote { pendingChanges = await remote.pendingChanges() }
    }

    /// Onboarding: take the typed address and fill the mirror from it. Leaves the reason in
    /// `libraryProblem` when it does not work.
    func connect(_ typed: String) async -> String? {
        switch HubAddressing.parseManual(typed) {
        case .failure(let error): return error.localizedDescription
        case .success(let url):
            isConnecting = true
            defer { isConnecting = false }
            await saveManualAddress(typed)
            await sync()
            if hasSynced { return nil }
            if libraryOffline { return "Could not reach \(url.host() ?? "Mastisk"). Is Tailscale on, and is Mastisk running?" }
            return libraryProblem ?? "Mastisk did not answer as expected."
        }
    }

    /// The book file in the mirror, downloaded first if needed.
    func localFile(for entry: BookEntry) async throws -> URL {
        let path = "Books/\(entry.folder.lastPathComponent)/\(entry.book.fileName)"
        if FileManager.default.fileExists(atPath: entry.fileURL.path) { return entry.fileURL }
        guard let remote else { throw HubError.unreachable("No Mastisk address.") }
        let url = try await remote.ensureLocal(path: path)
        notDownloaded.remove(entry.id)
        return url
    }

    func reloadBooks() async {
        guard let writer else { return }
        if let loaded = try? await writer.books() {
            books = loaded
            notDownloaded = Set(loaded.filter { !FileManager.default.fileExists(atPath: $0.fileURL.path) }.map(\.id))
        }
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
        session = ReaderModel(entry: entry, link: link, writer: writer,
                              fetchFile: { [weak self] in
                                  guard let self else { throw CancellationError() }
                                  return try await self.localFile(for: entry)
                              },
                              onBookChanged: { [weak self] updated in self?.replace(updated) })
        session?.onAsk = { [weak self] text in self?.ask(scope: .book(entry), selection: text) }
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
        guard let entry = entry(id: id) else {
            linkNotice = "That book is not in your library on this phone yet."
            return
        }
        open(entry, link: link)
    }

    /// Follows a link from an Ask answer or one of its sources; only the destinations
    /// `LinkTarget` knows. Returns false for anything else.
    @discardableResult
    func follow(_ target: LinkTarget) -> Bool {
        switch target {
        case .book(let url): handle(url: url)
        case .web(let url): webPage = WebPage(url: url)
        case .mail(let url): UIApplication.shared.open(url)
        case .article(let id):
            show(.articles, pushing: [.article(ArticleRoute(id: id, title: id))])
        }
        return true
    }

    /// "Ask about this": opens the Ask thread for `scope` (the newest one about it when there is
    /// one, with a button for a new thread; else an empty thread with the scope chip) and shows
    /// it. `selection` is a passage the question is about; it goes with the next question.
    /// `scope` nil is a thread about the whole library. Callable from anywhere, including the
    /// reader: over an open book the thread slides up as a sheet, so the reading place stays.
    func ask(scope: HubAskScope?, selection: String? = nil) {
        guard let ask = screens?.ask else {
            linkNotice = "Ask needs Mastisk. Set its address in Settings."
            return
        }
        Task { await ask.open(scope: scope, selection: selection) }
        if session != nil {
            askSheet = true
        } else {
            askSheet = false
            show(.ask)
            // A stack that is only now being built drops a destination pushed in the same
            // moment; once the Ask screen is up it also knows whether it shows two columns.
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                if !usesSplitLayout, section == .ask { paths[.ask] = [.askThread] }
            }
        }
    }

    /// Opens a section with `routes` pushed on its stack (none: its root).
    func show(_ section: AppSection, pushing routes: [AppRoute] = []) {
        self.section = section
        paths[section] = routes
    }

    // MARK: Mastisk

    /// Builds the Hub store for the address in use, when there is one. The address can change
    /// under it (the Mac rewrites `hub.json`; a download lands), so this runs on each sync.
    func configureHub() async {
        let resolved = HubAddressing.resolve(manualEntry: manualAddress,
                                             buildDefault: Bundle.main.object(forInfoDictionaryKey: "CoreaderMastiskURL") as? String)
        #if DEBUG
        let resolution = DebugEnvironment.current.mastiskURL.map {
            HubAddressResolution(address: HubAddress(url: $0, source: .manual), note: "Address set by COREADER_MASTISK_URL (debug build).")
        } ?? resolved
        #else
        let resolution = resolved
        #endif
        hubAddress = resolution
        configureRemote(resolution.address?.url)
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

    /// The library sync talks to the same address as the Hub store.
    private func configureRemote(_ url: URL?) {
        guard url != remoteURL || remote == nil else { return }
        remoteURL = url
        guard let url, let writer, !libraryIsPinned else { remote = nil; return }
        remote = RemoteLibrarySync(transport: URLSessionHubTransport(baseURL: url), writer: writer,
                                   stateFile: storage.librarySyncState, backupRoot: storage.conflictBackups)
    }

    func saveManualAddress(_ text: String) async {
        defaults.set(text.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.manualAddress)
        await configureHub()
    }

    func refreshStatus() async {
        if let hub { hubStatus = await hub.status() }
    }

    /// Calls `health` on the address the app would use: the resolved one, else what is typed.
    func testConnection(typed: String) async -> ConnectionResult {
        let url: URL
        #if DEBUG
        let pinnedURL = DebugEnvironment.current.mastiskURL
        #else
        let pinnedURL: URL? = nil
        #endif
        if let pinnedURL {
            url = pinnedURL
        } else if let resolved = hubAddress.address?.url, typed.trimmingCharacters(in: .whitespaces).isEmpty {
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
