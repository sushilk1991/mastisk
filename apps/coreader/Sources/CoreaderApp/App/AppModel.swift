import AppKit
import CoreaderKit
import CoreaderUI
import SwiftUI

/// Runs blocking library work off the main actor.
func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await Task.detached(priority: .userInitiated) { try work() }.value
}

enum Route: Equatable {
    case shelf
    case notebook
    case hub
    case reader(bookID: String)
}

enum ShelfOverlay: String, Identifiable {
    case review, graph, settings, addLink, appleBooks
    var id: String { rawValue }
}

/// App-wide state: the library, the route, settings, detected agents.
@MainActor
@Observable
final class AppModel {
    private(set) var library: LibraryStore
    /// Set in the Mastisk library mode: `library` is then this Mac's mirror of what the server holds.
    private(set) var mirror: MirrorSync?
    let notes = NotesStore()
    let updater = Updater()
    let textStore = BookTextStore()

    var books: [BookEntry] = []
    var route: Route = .shelf
    var overlay: ShelfOverlay?
    var reader: ReaderModel?
    var notice: Notice?
    var confirmDelete: BookEntry?
    var skillJob: SkillJob?
    var isLoaded = false

    var settings = ReaderSettings.load() { didSet { settings.save() } }
    var systemIsDark = false

    var agents: [DetectedAgent] = []
    var agentsChecked = false
    var preferredAgent: AgentKind? {
        didSet { AppPaths.defaults.set(preferredAgent?.rawValue, forKey: "agent.preferred") }
    }

    var hasOnboarded: Bool = AppPaths.defaults.bool(forKey: "onboarding.done") {
        didSet { AppPaths.defaults.set(hasOnboarded, forKey: "onboarding.done") }
    }
    var generatesCovers: Bool = AppPaths.defaults.object(forKey: "covers.generate") as? Bool ?? true {
        didSet { AppPaths.defaults.set(generatesCovers, forKey: "covers.generate") }
    }

    /// Book ids with an import step still running (metadata lookup, cover generation).
    var busyBooks: [String: String] = [:]
    /// Bumped when a cover file changes so views reload the image.
    var coverVersion: [String: Int] = [:]

    let review: ReviewModel
    let notebook = NotebookModel()
    let hub = HubModel()
    private var announcedSkips: Set<URL> = []
    /// Notes the last merge dropped as removed on another device; the open reader drops them too, without a second notice.
    private var mergeRemovedIDs: Set<String> = []
    private var isResolvingConflicts = false
    /// Closing the reader goes back to where it was opened from.
    private(set) var readerOpenedFromNotebook = false
    private(set) var importer: ImportService!
    private var pendingLinks: [URL] = []

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var isError = false
        /// A way back, such as "Undo", offered while the notice is up.
        var actionTitle: String?
        var action: (@MainActor () -> Void)?

        static func == (l: Notice, r: Notice) -> Bool { l.id == r.id }
    }

    init() {
        let config = LibraryConfig.load()
        let server = Self.mastiskServer(config)
        let root = server.map { MastiskMirror.root(for: $0, support: AppPaths.support) } ?? config.libraryRoot
        library = LibraryStore(root: root)
        review = ReviewModel(libraryRoot: root)
        preferredAgent = AppPaths.defaults.string(forKey: "agent.preferred").flatMap(AgentKind.init(rawValue:))
        importer = ImportService(app: self)
        hub.notify = { [weak self] text, isError in self?.show(text, isError: isError) }
        updater.prepareToQuit = { [weak self] in await self?.prepareToQuit() }
        if let server { attachMirror(to: server) }
    }

    /// The Mastisk whose library is in use: the debug launch variable first, else the saved choice.
    private static func mastiskServer(_ config: LibraryConfig) -> URL? {
        #if DEBUG
        if let text = ProcessInfo.processInfo.environment["COREADER_MASTISK_LIBRARY"], let url = URL(string: text), url.host != nil { return url }
        #endif
        return config.mastiskLibrary
    }

    private func attachMirror(to server: URL) {
        let mirror = MirrorSync(server: server, library: library, support: AppPaths.support)
        mirror.onChanged = { [weak self] in
            guard let self else { return }
            await self.reloadBooks()
            await self.reader?.reloadAnnotations(alreadyAnnounced: self.mergeRemovedIDs)
            self.reader?.followSyncedPosition()
            self.review.reload(app: self)
        }
        self.mirror = mirror
        hub.fixedServer = server
        WriteQueue.shared.writer = mirror.writer
        WriteQueue.shared.onWriteFinished = { [weak mirror] in mirror?.syncSoon() }
    }

    /// The first sync of a mirror that has nothing yet: the shelf says so instead of "no books".
    var isFirstSync: Bool { mirror.map { $0.lastSynced == nil && $0.phase == .starting } ?? false }

    /// Before the app ends: the open book saves its place, and queued writes get a few
    /// seconds to land. A write that iCloud holds up past that is lost rather than
    /// keeping the app alive with nothing on screen to say why.
    func prepareToQuit() async {
        reader?.close()
        if !(await WriteQueue.shared.drain(within: .seconds(8))) {
            DebugHooks.log("quit: writes still pending after 8 s")
        }
    }

    // MARK: Theme

    var theme: ReaderTheme {
        guard settings.followsSystemAppearance else { return settings.theme }
        if systemIsDark { return settings.theme.isDark ? settings.theme : .dusk }
        return settings.theme.isDark ? .paper : settings.theme
    }

    var palette: Palette { theme.palette }

    // MARK: Lifecycle

    func start() async {
        let library = library
        do {
            books = try await offMain {
                try library.prepare()
                return try library.allBooks()
            }
        } catch {
            show("Could not open the library: \(error.localizedDescription)", isError: true)
        }
        isLoaded = true
        mirror?.start()
        // Books whose metadata iCloud has not downloaded yet appear once it arrives.
        if ((try? await offMain { library.requestEvictedMetadata() }) ?? 0) > 0 {
            Task {
                for delay in [3, 10, 30] {
                    try? await Task.sleep(for: .seconds(delay))
                    await reloadBooks()
                }
            }
        }
        review.reload(app: self)
        Task { await resolveConflicts() }
        updater.checkAtLaunch()
        Task.detached(priority: .utility) { Updater.removeLeftovers() }
        let links = pendingLinks
        pendingLinks = []
        for url in links { handle(url: url) }
        Task {
            agents = await AgentDetector().detect()
            agentsChecked = true
            if preferredAgent == nil || !agents.contains(where: { $0.kind == preferredAgent }) {
                preferredAgent = agents.first?.kind
            }
        }
    }

    var activeAgent: DetectedAgent? {
        agents.first { $0.kind == preferredAgent } ?? agents.first
    }

    /// Re-reads the shelf from disk, where `coreader`, iCloud or another device may have
    /// changed a book. Waits for this app's own queued writes first and drops the result
    /// if new ones were queued meanwhile, so it never shows an older state than the app has.
    func reloadBooks() async {
        await WriteQueue.shared.drain()
        let library = library
        guard let all = try? await offMain({ try library.allBooks() }), !WriteQueue.shared.hasPendingWrites else { return }
        if all != books { books = all }
    }

    /// The window came to the front: take in what other tools changed, merge iCloud
    /// conflicts, and bring the hub up to date if it is showing.
    func didBecomeActive() {
        guard isLoaded else { return }
        Task {
            await mirror?.syncNow()
            await resolveConflicts()
            await reloadBooks()
            await reader?.reloadAnnotations(alreadyAnnounced: mergeRemovedIDs)
            reader?.followSyncedPosition()
            review.reload(app: self)
        }
        if route == .hub { Task { await hub.refresh(libraryRoot: library.root) } }
    }

    /// Merges the versions iCloud keeps when two devices edit the same file, never running
    /// twice at once. Each file is merged in its own write queue slot, so a merge cannot
    /// interleave with a save of that book that is already in flight.
    func resolveConflicts() async {
        guard !isResolvingConflicts else { return }
        isResolvingConflicts = true
        defer { isResolvingConflicts = false }
        let library = library
        let backups = AppPaths.support.appendingPathComponent("ConflictBackups", isDirectory: true)
        let resolver = ConflictResolver()
        var results: [ConflictResolver.Resolution] = []
        let entries = (try? await offMain { try library.allBooks() }) ?? []
        for entry in entries {
            if let merged = try? await WriteQueue.shared.perform(WriteQueue.notes(entry.id), { resolver.resolveNotes(of: entry, backupRoot: backups) }) { results.append(merged) }
            if let merged = try? await WriteQueue.shared.perform(WriteQueue.book(entry.id), { resolver.resolveMetadata(of: entry, in: library, backupRoot: backups) }) { results.append(merged) }
        }
        // The two library-level files are written by the review and reading-log code, not through the queue.
        if let merged = try? await offMain({ resolver.resolveReview(in: library, backupRoot: backups) }) { results.append(merged) }
        if let merged = try? await offMain({ resolver.resolveReadingLog(in: library, backupRoot: backups) }) { results.append(merged) }
        let mergedResults = results.filter { $0.outcome == .merged }
        let skipped = results.filter { !$0.skipped.isEmpty }
        DebugHooks.log("conflicts: checked \(entries.count) books, \(results.count) with versions, \(mergedResults.count) merged, \(skipped.count) with skipped versions")
        // Said once per file per run: the same unreadable version would otherwise be announced at every activation.
        let newlySkipped = skipped.filter { announcedSkips.insert($0.file).inserted }
        if !mergedResults.isEmpty {
            await reloadBooks()
            review.reload(app: self)
        }
        let removedHere = mergedResults.reduce(0) { $0 + $1.report.deletionsApplied }
        let keptEdited = mergedResults.reduce(0) { $0 + $1.report.deletionsKeptEdited }
        mergeRemovedIDs = Set(mergedResults.flatMap(\.removedNoteIDs))
        var lines: [String] = []
        if removedHere > 0 { lines.append("\(removedHere) \(removedHere == 1 ? "note" : "notes") removed on another device \(removedHere == 1 ? "was" : "were") removed here.") }
        if keptEdited > 0 { lines.append("\(keptEdited) \(keptEdited == 1 ? "note" : "notes") removed on another device \(keptEdited == 1 ? "was" : "were") kept because \(keptEdited == 1 ? "it was" : "they were") edited here.") }
        // Shown as the core words it, at most once per activation.
        if let warning = results.lazy.compactMap(\.growthWarning).first { lines.append(warning) }
        if !mergedResults.isEmpty { lines.insert("Merged changes from another device: \(Self.describeMerged(mergedResults)).", at: 0) }
        if !newlySkipped.isEmpty { lines.append("Some changes from another device are not ready to merge (still downloading, or unreadable); they are kept and tried again later.") }
        if !lines.isEmpty { show(lines.joined(separator: " ")) }
    }

    /// "notes in 2 books, review progress": what was merged, by kind of file.
    private static func describeMerged(_ results: [ConflictResolver.Resolution]) -> String {
        func count(_ name: String) -> Int { results.filter { $0.file.lastPathComponent == name }.count }
        let notes = count("notes.md"), details = count("book.json")
        var parts: [String] = []
        if notes > 0 { parts.append("notes in \(notes) \(notes == 1 ? "book" : "books")") }
        if details > 0 { parts.append("details of \(details) \(details == 1 ? "book" : "books")") }
        if count("review.json") > 0 { parts.append("review progress") }
        if count("reading-log.json") > 0 { parts.append("reading log") }
        return parts.isEmpty ? "\(results.count) \(results.count == 1 ? "file" : "files")" : parts.joined(separator: ", ")
    }

    /// Moves the library to another folder (onboarding and Settings). Existing books are
    /// not moved; the new folder is opened as it is. This is "This Mac" mode.
    func useLibrary(at root: URL) async {
        await switchLibrary(folder: root, server: nil)
    }

    /// "Use the library on <host>": the mirror of that Mastisk's library becomes the library.
    func useMastiskLibrary(_ server: URL) async {
        await switchLibrary(folder: LibraryConfig.load().libraryRoot, server: server)
    }

    /// Back to the folder on this Mac that was in use before.
    func useThisMac() async {
        await switchLibrary(folder: LibraryConfig.load().libraryRoot, server: nil)
    }

    /// `folder` is the This Mac folder (kept in the config either way); with a `server` the
    /// library in use is that server's mirror.
    private func switchLibrary(folder: URL, server: URL?) async {
        let root = server.map { MastiskMirror.root(for: $0, support: AppPaths.support) } ?? folder
        // Prove the folder works before remembering it: a saved root that cannot be
        // prepared would greet every later launch with an error.
        let candidate = LibraryStore(root: root)
        do {
            try await offMain { try candidate.prepare() }
            // With COREADER_LIBRARY set the variable decides on every launch; saving would only
            // rewrite the installed app's config.
            if ProcessInfo.processInfo.environment[LibraryConfig.libraryEnvironmentKey] == nil {
                var config = LibraryConfig.load()
                config.libraryRoot = folder
                config.mastiskLibrary = server
                try config.save()
            }
        } catch {
            show("That folder cannot be used as the library: \(error.localizedDescription)", isError: true)
            return
        }
        if case .reader = route { closeReader() }
        // The old library's queued writes and sync end before the new one starts.
        await WriteQueue.shared.drain()
        mirror?.stop()
        mirror = nil
        WriteQueue.shared.writer = nil
        WriteQueue.shared.onWriteFinished = nil
        hub.fixedServer = nil
        books = []
        library = candidate
        review.libraryRoot = root
        if let server { attachMirror(to: server) }
        await start()
    }

    func entry(_ id: String) -> BookEntry? { books.first { $0.id == id } }

    func show(_ text: String, isError: Bool = false, actionTitle: String? = nil, action: (@MainActor () -> Void)? = nil) {
        let notice = Notice(text: text, isError: isError, actionTitle: actionTitle, action: action)
        self.notice = notice
        Task {
            // Long enough to read it and reach the button.
            try? await Task.sleep(for: .seconds(isError || action != nil ? 7 : 3.5))
            if self.notice == notice { self.notice = nil }
        }
    }

    // MARK: Books

    /// Applies a change to a book and writes `book.json`. Writes for one book run in
    /// order, and each is a read-modify-write of the file, so the last change wins per
    /// field and nothing else in the file is disturbed.
    func update(_ id: String, _ change: @escaping @Sendable (inout Book) -> Void) {
        guard let index = books.firstIndex(where: { $0.id == id }) else { return }
        change(&books[index].book)
        let entry = books[index]
        let library = library
        // The change is applied again to the file's own copy: `coreader book set` or another
        // device may have changed other fields since this app read it, and saving the
        // in-memory struct would put them back.
        WriteQueue.shared.enqueue(WriteQueue.book(id), {
            var onDisk = try LibraryJSON.decoder().decode(Book.self, from: Data(contentsOf: entry.metadataURL))
            change(&onDisk)
            try library.save(onDisk, in: entry.folder)
        }) { [weak self] _ in
            self?.show("Could not save changes to “\(entry.book.title)”.", isError: true)
        }
    }

    func replace(_ entry: BookEntry) {
        if let index = books.firstIndex(where: { $0.id == entry.id }) { books[index] = entry } else { books.append(entry) }
        coverVersion[entry.id, default: 0] += 1
    }

    func setStatus(_ status: ReadingStatus, for id: String) {
        update(id) { book in
            book.status = status
            if status == .read {
                book.finishedAt = book.finishedAt ?? Date()
            } else {
                book.finishedAt = nil
            }
        }
    }

    func setRating(_ rating: Int?, for id: String) {
        update(id) { $0.rating = rating }
    }

    func delete(_ id: String) {
        guard let entry = entry(id) else { return }
        if case .reader(let open) = route, open == id { closeReader() }
        let library = library
        Task {
            do {
                // Behind any writes still queued for this book, and only then off the shelf.
                try await WriteQueue.shared.perform(WriteQueue.notes(id)) {}
                try await WriteQueue.shared.perform(WriteQueue.book(id)) { try library.delete(id: id) }
                books.removeAll { $0.id == id }
                show("Moved “\(entry.book.title)” to the Trash.")
            } catch {
                show("Could not move “\(entry.book.title)” to the Trash: \(error.localizedDescription)", isError: true)
            }
        }
    }

    func makeSkill(from id: String) {
        guard let entry = entry(id) else { return }
        skillJob = SkillJob(entry: entry)
    }

    func revealInFinder(_ id: String) {
        guard let entry = entry(id) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([entry.notesURLIfPresent ?? entry.fileURL])
    }

    // MARK: Reader

    func open(_ id: String, at link: DeepLink? = nil) {
        guard let entry = entry(id) else { return }
        if reader?.entry.id != id {
            reader?.close()
            reader = ReaderModel(entry: entry, app: self)
        }
        if route == .notebook { readerOpenedFromNotebook = true } else if route == .shelf { readerOpenedFromNotebook = false }
        withAnimation(.easeInOut(duration: 0.28)) { route = .reader(bookID: id) }
        if let link { reader?.follow(link) }
    }

    /// Opens the book a link points into, at the place it names.
    func open(link: DeepLink) {
        guard entry(link.bookID) != nil else { return show("That book is not in this library.", isError: true) }
        open(link.bookID, at: link)
    }

    /// Where a link in an Ask answer, or one of its sources, leads. The hub is left behind
    /// when a book opens. Answer text is untrusted: only the destinations `LinkTarget` knows.
    func follow(_ target: LinkTarget) {
        switch target {
        case .book(let url): if let link = DeepLink(url: url) { open(link: link) }
        case .web(let url), .mail(let url): NSWorkspace.shared.open(url)
        case .article(let id, _): Task { await hub.open(article: id) }
        case .note: break  // the Mac has no screen for a single note
        }
    }

    func closeReader() {
        reader?.close()
        withAnimation(.easeInOut(duration: 0.28)) { route = readerOpenedFromNotebook ? .notebook : .shelf }
        readerOpenedFromNotebook = false
        reader = nil
        review.reload(app: self)
    }

    // MARK: Notebook

    func openNotebook(book id: String? = nil) {
        if case .reader = route { closeReader() }
        if let id { notebook.query.bookID = id }
        overlay = nil
        withAnimation(.easeInOut(duration: 0.22)) { route = .notebook }
    }

    func closeNotebook() {
        notebook.editing = nil
        withAnimation(.easeInOut(duration: 0.22)) { route = .shelf }
        // The shelf's note count and the daily review read the same files.
        review.reload(app: self)
    }

    // MARK: Hub

    func openHub(_ section: HubModel.Section? = nil) {
        if case .reader = route { closeReader() }
        overlay = nil
        if let section { hub.section = section }
        withAnimation(.easeInOut(duration: 0.22)) { route = .hub }
    }

    func closeHub() {
        withAnimation(.easeInOut(duration: 0.22)) { route = .shelf }
    }

    // MARK: Links

    /// `coreader://open?...` jumps into a book; `coreader://save?url=...` saves an article
    /// (the browser extension); file URLs are imported.
    func handle(url: URL) {
        guard isLoaded else { pendingLinks.append(url); return }
        if url.isFileURL {
            importer.importFiles([url], openFirst: true)
            return
        }
        guard url.scheme == DeepLink.scheme else { return }
        if url.host == "save" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if let target = items.first(where: { $0.name == "url" })?.value.flatMap(URL.init(string:)) {
                importer.importLink(target.absoluteString, selection: items.first { $0.name == "selection" }?.value)
            }
            return
        }
        guard let link = DeepLink(url: url) else { return }
        open(link: link)
    }
}

extension BookEntry {
    var notesURLIfPresent: URL? {
        FileManager.default.fileExists(atPath: notesURL.path) ? notesURL : nil
    }
}

// MARK: - Unattended driving (development)

extension AppModel {
    /// One-line commands from `DebugHooks`; see `scripts/dev_run.sh`.
    func debug(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        switch parts.first ?? "" {
        case "import": importer.importFiles(arg.split(separator: "|").map { URL(fileURLWithPath: String($0)) })
        case "link": importer.importLink(arg)
        case "applebooks": overlay = .appleBooks
        case "url": if let url = URL(string: arg) { handle(url: url) }
        case "open":
            if let entry = books.first(where: { $0.id == arg || $0.book.title.localizedCaseInsensitiveContains(arg) }) { open(entry.id) }
        case "close": closeReader()
        case "next": reader?.nextPage()
        case "prev": reader?.previousPage()
        case "goto": if let f = Double(arg) { reader?.go(toFraction: f) }
        case "panel": reader?.panel = ReaderPanel(rawValue: arg)
        case "cover":
            // cover <part of a title> | cover all : design a new cover (needs covers.generate on)
            if arg == "all" { importer.redesignAllCovers(); break }
            if let e = books.first(where: { $0.book.title.localizedCaseInsensitiveContains(arg) }) { Task { await importer.redesignCover(for: e.id) } }
        case "overlay": overlay = ShelfOverlay(rawValue: arg)
        case "notebook":
            // notebook | notebook close | notebook book=<title> kind=notes color=green sort=newest text=<words to the end>
            if arg == "close" { closeNotebook(); break }
            var query = NotebookQuery()
            for bit in arg.split(separator: " ") {
                let pair = bit.split(separator: "=", maxSplits: 1).map(String.init)
                guard pair.count == 2 else { continue }
                switch pair[0] {
                case "book": query.bookID = books.first { $0.book.title.localizedCaseInsensitiveContains(pair[1]) }?.id
                case "kind": query.kind = NotebookQuery.Kind(rawValue: pair[1])
                case "color": query.color = HighlightColor(rawValue: pair[1])
                case "sort": query.sort = NotebookQuery.Sort(rawValue: pair[1]) ?? .book
                default: break
                }
            }
            if let range = arg.range(of: "text=") { query.text = String(arg[range.upperBound...]) }
            notebook.query = query
            openNotebook()
            DebugHooks.log("notebook notes=\(notebook.notes.count) showing=\(query.apply(to: notebook.notes).count)")
        case "theme": if let t = ReaderTheme(rawValue: arg) { settings.followsSystemAppearance = false; settings.theme = t }
        case "turn": if let t = PageTurn(rawValue: arg) { settings.pageTurn = t; settings.pdfPageTurn = t }
        case "pdfpage": reader?.pdf?.debugRenderPage(to: arg)
        #if DEBUG
        case "offline": MirrorSync.cuttable?.setCut(arg != "off"); DebugHooks.log("offline \(arg != "off")")
        #endif
        case "focus": reader?.toggleFocus()
        case "snip": reader?.isSnipping.toggle()
        case "sniprect":
            let n = arg.split(separator: " ").compactMap { Double($0) }
            if n.count == 4 { reader?.snip(CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), copyToClipboard: false) }
        case "search": reader?.searchQuery = arg; reader?.showsSearch = true; reader?.runSearch()
        case "tab": DebugHooks.log("tab is view state; use the UI")
        case "contents": reader?.showsContents.toggle()
        case "appearance": reader?.showsAppearance.toggle()
        case "select": reader?.debugSelect(arg)
        case "webclick":
            let n = arg.split(separator: " ").compactMap { Double($0) }
            if n.count == 2 { reader?.debugWebClick(x: n[0], y: n[1]) }
        case "highlight": reader?.highlight(HighlightColor(rawValue: arg) ?? .yellow)
        case "glance": reader?.glance(Glance.Kind(rawValue: arg) ?? .explain)
        case "ask": reader?.chat.send(arg)
        case "asksel": reader?.askAboutSelection()
        case "rate": if let id = reader?.entry.id ?? books.first?.id { setRating(Int(arg), for: id) }
        case "status":
            let bits = arg.split(separator: "=", maxSplits: 1).map(String.init)
            if bits.count == 2, let e = books.first(where: { $0.book.title.localizedCaseInsensitiveContains(bits[0]) }), let s = ReadingStatus(rawValue: bits[1]) { setStatus(s, for: e.id) }
        case "hub": Task { await hub.debug(arg, app: self) }
        case "active": didBecomeActive()
        case "onboard": hasOnboarded = arg != "reset"
        case "skill":
            if let e = books.first(where: { $0.book.title.localizedCaseInsensitiveContains(arg) }) {
                makeSkill(from: e.id)
                skillJob?.start(app: self)
            }
        case "skillstate": DebugHooks.log("skill phase=\(String(describing: skillJob?.phase)) activity=\(skillJob?.activity ?? "") log=\(skillJob?.log.suffix(3) ?? [])")
        case "update":
            switch arg {
            case "check": updater.check(byRequest: true)
            case "install": if case .available(let release) = updater.phase { updater.install(release) }
            case "dismiss": updater.dismiss()
            case "cancel": updater.cancel()
            case "relaunch": updater.relaunch()
            default: break
            }
            DebugHooks.log("update phase=\(updater.phase) presented=\(updater.isPresented)")
        case "stallwrites":
            // Test aid: a write that takes this many seconds, as one held up by iCloud would.
            let seconds = Double(arg) ?? 30
            WriteQueue.shared.enqueue("stall", { Thread.sleep(forTimeInterval: seconds) })
            DebugHooks.log("stalled writes for \(seconds) s")
        case "dump":
            DebugHooks.log("books=\(books.count) route=\(route) agents=\(agents.map(\.kind.rawValue)) reader.loading=\(String(describing: reader?.isLoading)) annotations=\(reader?.annotations.count ?? -1) fraction=\(reader?.fraction ?? -1) chat=\(reader?.chat.messages.last?.text.prefix(300) ?? "")")
        default: DebugHooks.log("unknown command: \(line)")
        }
    }
}
