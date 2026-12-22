import CoreaderKit
import CoreaderUI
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
        /// Which server the library mirror was filled from (`MirrorOwner.key`) and the address typed for it.
        static let mirrorServer = "library.mirrorServer"
        static let mirrorAddress = "library.mirrorAddress"
    }

    /// The address now in use is a different Mastisk from the one this phone's library copy came from,
    /// and `pending` changes on the phone never reached the old one: the person decides.
    struct ServerSwitch: Equatable {
        var pending: Int
        var oldAddress: String
        var newAddress: String

        /// "host" or "host:port" of the server the library came from.
        var oldHost: String {
            guard let url = URL(string: oldAddress), let host = url.host() else { return "another Mastisk" }
            return url.port.map { "\(host):\($0)" } ?? host
        }
    }

    /// Whether the Mac that hosts Mastisk can show its Apple Books library: found by asking once per server.
    enum AppleBooksOffer: Equatable {
        case unknown
        case available(mac: String)
        case unavailable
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
    /// Bumped by every `open`: a sheet that keeps its own state (a note being read, a Guru chat)
    /// closes itself when it changes, so the page opened from it is not hidden behind it.
    private(set) var navigationTick = 0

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
    private(set) var serverSwitch: ServerSwitch?
    /// A batch of books being added from Files, or sent here from another app.
    var importSession: BookImportSession?
    private(set) var appleBooks = AppleBooksOffer.unknown
    /// What the probe found, so the Apple Books sheet opens with a list.
    private(set) var appleBookList: [HubAppleBook] = []
    private var appleBooksProbedFor: URL?
    private var isProbingAppleBooks = false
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
        Task { await probeAppleBooks() }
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
        // A run that ended because its server was replaced must not report into the new one.
        guard !report.skipped, remote === self.remote else { return }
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

    /// Follows a link from an Ask answer, an article, a note or one of their sources; only the
    /// destinations `LinkTarget` knows. Returns false for anything else.
    @discardableResult
    func follow(_ target: LinkTarget) -> Bool {
        switch target {
        case .book(let url):
            if session != nil {
                // A link in the Ask sheet over a book: that book is closed first, then this one opens.
                dismissOverlays()
                Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    handle(url: url)
                }
            } else {
                handle(url: url)
            }
        case .web(let url): webPage = WebPage(url: url)
        case .mail(let url): UIApplication.shared.open(url)
        case .article(let id, let title): open(.article(ArticleRoute(id: id, title: title ?? id)))
        case .note(let id): open(.note(id), fallback: .notes)
        }
        return true
    }

    /// The one way a link, a row or a card opens a page: pushed on the screen being read, in the
    /// tab or pane that is showing, so Back returns to it. Anything covering that screen (the
    /// Ask sheet over a book, the Capture sheet, a note or chat sheet) is closed first, or the
    /// page would open behind it. Where no stack is showing (the More list), the page opens in
    /// `fallback` instead. Opening the page that is already on top does nothing.
    func open(_ route: AppRoute, fallback: AppSection = .articles) {
        // A lookup that finishes after Capture opened must not close it and lose the draft.
        if hubSheet == .capture { return }
        let covered = session != nil
        dismissOverlays()
        if section == .more || section.isSheet {
            show(fallback, pushing: [route])
        } else if covered {
            // The stack beneath a closing full-screen cover takes the push once the cover is gone.
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                if paths[section]?.last != route { paths[section, default: []].append(route) }
            }
        } else if paths[section]?.last != route {
            paths[section, default: []].append(route)
        }
    }

    /// Closes what sits over the sections: the open book and its Ask sheet, the Capture and Sync
    /// sheets, and any sheet that listens for `navigationTick`.
    private func dismissOverlays() {
        navigationTick += 1
        hubSheet = nil
        askSheet = false
        // Same as the Close button: the reader's pending position save must still land.
        if let reader = session { Task { await reader.finish() } }
        session = nil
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
        await configureRemote(resolution.address?.url)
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
            appleBooks = .unknown
            appleBookList = []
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

    /// The library sync talks to the same address as the Hub store. A different server than the
    /// one the mirror came from clears the mirror first (`MirrorOwner`), or asks when changes
    /// on this phone were never sent.
    private func configureRemote(_ url: URL?) async {
        guard url != remoteURL || remote == nil else { return }
        remoteURL = url
        // The old instance must stop before anything below wipes the mirror: a run still going
        // would refill it and rewrite the state file with the old server's library.
        let old = remote
        remote = nil
        await old?.retire()
        guard let url, let writer, !libraryIsPinned else { return }
        func make() -> RemoteLibrarySync {
            RemoteLibrarySync(transport: URLSessionHubTransport(baseURL: url), writer: writer,
                              stateFile: storage.librarySyncState, backupRoot: storage.conflictBackups)
        }
        let first = make()
        var candidate = first
        let lookup = await Self.lookup(url)
        switch await MirrorOwner.decide(stored: storedOwner(), url: url, lookup: lookup, pending: { await first.pendingChanges() }) {
        case .keep(let update):
            if let update { rememberMirror(update, url: url) }
            serverSwitch = nil
        case .reset:
            await clearMirror(for: url, owner: MirrorOwner.Owner(url: url, instanceID: lookup.instanceID))
            candidate = make()
        case .ask(let pending):
            // Nothing syncs until the person chooses; the next sync asks again if they have not.
            serverSwitch = ServerSwitch(pending: pending, oldAddress: defaults.string(forKey: Keys.mirrorAddress) ?? "the old server",
                                        newAddress: url.port.map { "\(url.host() ?? ""):\($0)" } ?? url.host() ?? url.absoluteString)
            return
        case .later:
            // Not told apart yet: look again on the next sync instead of wiping on a guess.
            remoteURL = nil
            libraryOffline = true
            return
        }
        remote = candidate
    }

    /// Asks the server who it is. Reaching it without an id is not an error.
    private static func lookup(_ url: URL) async -> MirrorOwner.Lookup {
        do {
            let health = try await MastiskAPI(transport: URLSessionHubTransport(baseURL: url)).health()
            return health.instanceID.map { .id($0) } ?? .noID
        } catch {
            return .unreachable
        }
    }

    private func storedOwner() -> MirrorOwner.Owner? {
        guard let key = defaults.string(forKey: Keys.mirrorServer) else { return nil }
        let address = defaults.string(forKey: Keys.mirrorAddress).flatMap(URL.init(string:)).map(MirrorOwner.key(for:)) ?? key
        return MirrorOwner.Owner(key: key, address: address)
    }

    private func rememberMirror(_ owner: MirrorOwner.Owner, url: URL) {
        defaults.set(owner.key, forKey: Keys.mirrorServer)
        defaults.set(url.absoluteString, forKey: Keys.mirrorAddress)
    }

    /// Empties this phone's library copy: it belongs to another server.
    private func clearMirror(for url: URL, owner: MirrorOwner.Owner) async {
        session = nil
        try? storage.resetLibraryMirror()
        rememberMirror(owner, url: url)
        hasSynced = false
        lastLibrarySync = nil
        pendingChanges = 0
        libraryProblem = nil
        defaults.removeObject(forKey: Keys.hasSynced)
        defaults.removeObject(forKey: Keys.lastLibrarySync)
        books = []
        notDownloaded = []
        serverSwitch = nil
        await reloadBooks()
    }

    /// The alert's "Discard and switch": the unsent changes are given up.
    func discardChangesAndSwitch() async {
        guard let url = remoteURL else { return }
        await clearMirror(for: url, owner: MirrorOwner.Owner(url: url, instanceID: await Self.lookup(url).instanceID))
        remoteURL = nil
        await sync()
    }

    /// The alert's "Keep the old server": the address goes back to where the library came from.
    func keepOldServer() async {
        let old = defaults.string(forKey: Keys.mirrorAddress) ?? ""
        serverSwitch = nil
        await saveManualAddress(old)
        await sync()
    }

    // MARK: Apple Books on the Mac

    /// Asks the Mac that hosts Mastisk for its Apple Books library, once per server. An iPhone
    /// cannot read Apple Books itself (its sandbox), so the entry shows only when the server
    /// can: 404 (a Mastisk without the route) and 503 (no Apple Books, no `coreader` command)
    /// hide it. No answer at all is not an answer: it is asked again on the next sync.
    func probeAppleBooks() async {
        guard let api = hub?.api, let url = hubURL, appleBooksProbedFor != url, !isProbingAppleBooks else { return }
        isProbingAppleBooks = true
        defer { isProbingAppleBooks = false }
        do {
            let list = try await api.appleBooks()
            guard url == hubURL else { return }
            appleBookList = list.books
            appleBooks = .available(mac: Self.macName(list.mac, server: url))
            appleBooksProbedFor = url
        } catch HubError.http(let status, _) where status == 404 || status == 503 {
            guard url == hubURL else { return }
            appleBooks = .unavailable
            appleBooksProbedFor = url
        } catch {
            // Unreachable or an odd answer: leave it unknown and ask again later.
        }
    }

    /// "Studio Mac": what the Apple Books entry calls the Mac that hosts Mastisk.
    var appleBooksMac: String {
        if case .available(let mac) = appleBooks { return mac }
        return hubURL.map { Self.macName(nil, server: $0) } ?? "your Mac"
    }

    /// The Mac's own name when Mastisk gives it, else the server's host name.
    static func macName(_ name: String?, server: URL) -> String {
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        return (server.host() ?? "your Mac").split(separator: ".").first.map(String.init) ?? "your Mac"
    }

    /// The sheet refreshed the list: keep it for the next time.
    func updateAppleBookList(_ list: [HubAppleBook]) { appleBookList = list }

    // MARK: Adding books

    /// Books picked in Files, or handed over by another app ("Open in Coreader"): copied into the
    /// library, then sent to Mastisk by the next sync, which this starts at once.
    func importBooks(from urls: [URL]) {
        guard !urls.isEmpty else { return }
        if library == nil { openLibrary() }
        if let running = importSession, !running.isFinished {
            linkNotice = "Books are still being added. Try again in a moment."
            return
        }
        let batch = BookImportSession(urls: urls)
        importSession = batch
        Task { await batch.run(app: self) }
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
