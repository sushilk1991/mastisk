import CoreaderKit
import Foundation

/// Everything the hub screen shows, over one `HubStore`. The store holds the cache and the
/// outbox; this model asks it, keeps the latest answers for the views, and turns outcomes
/// into notices. Nothing here blocks the main actor: every store call is awaited.
@MainActor
@Observable
final class HubModel {
    enum Section: String, CaseIterable, Identifiable {
        case today, articles, notes, tasks, ask, mastisk
        var id: String { rawValue }
        /// ⌘1 to ⌘6 in the Hub menu.
        var shortcutNumber: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }
        var title: String {
            switch self {
            case .today: "Today"
            case .articles: "Articles"
            case .notes: "Notes"
            case .tasks: "Tasks"
            case .ask: "Ask"
            case .mastisk: "Mastisk"
            }
        }
    }

    /// One search result as the list draws it.
    struct Hit: Identifiable {
        var kind: String
        var targetID: String
        var title: String
        var subtitle: String?
        var snippet: String?
        var id: String { "\(kind):\(targetID)" }
    }

    struct Exchange: Identifiable {
        let id = UUID()
        var question: String
        var answer: HubAnswer?
        var error: String?
    }

    var section: Section = .today

    // Connection
    private(set) var baseURL: URL?
    private(set) var status: HubStatus?
    private(set) var failedOperations: [HubFailedOperation] = []
    /// What is queued and not yet sent, oldest first. The first one holds up the rest.
    private(set) var waitingOperations: [HubOperation] = []
    private(set) var isSyncing = false
    /// False until the first look for Mastisk has finished, so "not connected" is not shown
    /// for the moment it takes to find it.
    private(set) var hasLooked = false
    private var store: HubStore?
    /// The Mastisk the library is mirrored from, when the library mode is Mastisk. The hub
    /// then talks to that address and never looks for another.
    var fixedServer: URL?

    // Content, as last read from the cache
    private(set) var digest: HubSnapshot<HubDigest>?
    private(set) var articles: HubSnapshot<[HubArticleSummary]>?
    private(set) var notes: HubSnapshot<[HubNoteRow]>?
    private(set) var tasks: HubSnapshot<[HubTaskRow]>?
    /// What the server last said is pinned (it lists at most ten) plus pins made here.
    /// Kept between runs so an offline start still shows the last known state.
    private(set) var pinned: Set<String> = Set(AppPaths.defaults.stringArray(forKey: "hub.pinned") ?? []) {
        didSet { AppPaths.defaults.set(pinned.sorted(), forKey: "hub.pinned") }
    }
    /// Full text of notes Mastisk has not summarised yet (the list carries only a slug).
    private var noteBodies: [Int: String] = [:]

    // Articles
    var selectedArticleID: String?
    private(set) var article: HubSnapshot<HubArticle>?
    private(set) var articleError: String?
    var query = ""
    private(set) var results: [Hit]?
    private(set) var searchNote: String?

    /// Bumped by "Focus Input" (⌘L); the open section puts the cursor in its own field.
    private(set) var inputFocusRequests = 0
    func focusInput() { inputFocusRequests += 1 }

    /// Opens the first article in view: the top search hit, else the first in the list.
    func openFirstArticle() {
        section = .articles
        let target = query.trimmingCharacters(in: .whitespaces).isEmpty
            ? articles?.value.first?.id
            : results?.first { $0.kind == "article" }?.targetID
        if let target { Task { await open(article: target) } }
    }

    /// Checks off the task at the top of the open list, for the keyboard.
    func checkFirstOpenTask() async {
        section = .tasks
        guard let row = tasks?.value.first(where: { !$0.task.checked && !$0.task.uid.hasPrefix("pending-") }) else { return }
        await setChecked(row, true)
    }

    // Ask
    private(set) var exchanges: [Exchange] = []
    private(set) var isAsking = false
    private var conversationID: String?

    /// Notices go through the app's own banner.
    var notify: (String, Bool) -> Void = { _, _ in }

    private static let lastBaseKey = "hub.baseURL"

    // MARK: Status

    var isOffline: Bool { status?.isReachable == false }
    var isConnected: Bool { status?.isReachable == true }
    var waitingCount: Int { (status?.pendingCount ?? 0) + (status?.failedCount ?? 0) }

    /// "this Mac", or the machine's short name.
    var hostName: String? {
        guard let host = baseURL?.host else { return nil }
        if ["127.0.0.1", "localhost", "::1"].contains(host) { return "this Mac" }
        return host.components(separatedBy: ".").first
    }

    /// The newest data this Mac holds. The store's own `lastSync` also moves when there was
    /// nothing queued to send, without Mastisk having been asked anything, so offline it is
    /// not used.
    var lastSynced: Date? {
        let fetched = [digest?.fetchedAt, articles?.fetchedAt, notes?.fetchedAt, tasks?.fetchedAt].compactMap { $0 }.max()
        return isOffline ? fetched : (status?.lastSync ?? fetched)
    }

    /// Why the iPhone was not told where Mastisk is, when it was not.
    private(set) var phoneLinkNote: String?

    /// One line for Settings.
    var summary: String {
        guard baseURL != nil else { return hasLooked ? "Not connected" : "Looking for Mastisk…" }
        var parts = [isConnected ? "Connected to \(hostName ?? "Mastisk")" : (isOffline ? "Offline" : "Connecting…")]
        if let status {
            parts.append("\(status.pendingCount) waiting")
            parts.append("\(status.failedCount) failed")
        }
        if let phoneLinkNote { parts.append(phoneLinkNote) }
        return parts.joined(separator: " · ")
    }

    // MARK: Connecting and syncing

    /// Finds Mastisk (through the same locator Settings uses) and opens its store. A store
    /// is kept for the whole run; a different address replaces it only when nothing is
    /// queued in it, so a write waiting for its server is never stranded.
    func connect(libraryRoot: URL) async {
        // In the Mastisk library mode the library's server is the hub's server: one address.
        let found = fixedServer == nil ? await Integrations.locateMastisk() : nil
        let defaults = AppPaths.defaults
        let remembered = defaults.string(forKey: Self.lastBaseKey).flatMap(URL.init(string:))
        let base = fixedServer ?? found?.baseURL ?? remembered
        defer { hasLooked = true }
        guard let base else { return }
        if let found { defaults.set(found.baseURL.absoluteString, forKey: Self.lastBaseKey) }

        if base != baseURL {
            let queued = await store?.status().pendingCount ?? 0
            let failed = await store?.status().failedCount ?? 0
            if store == nil || (queued == 0 && failed == 0) {
                do {
                    let id = Self.directoryName(for: base)
                    store = try HubStore(transport: URLSessionHubTransport(baseURL: base),
                                         cacheDirectory: AppPaths.caches.appendingPathComponent("Hub/\(id)", isDirectory: true),
                                         outboxFile: AppPaths.support.appendingPathComponent("Hub/\(id)/outbox.json"))
                    baseURL = base
                    await reload()
                } catch {
                    notify("Could not open the hub's saved data: \(error.localizedDescription)", true)
                    return
                }
            }
        }
        if let found, let store { await shareAddress(of: found, store: store, libraryRoot: libraryRoot) }
    }

    /// Tells the phone where Mastisk is, through the library: the address Mastisk says is
    /// public, else the tailnet address it was found at. A loopback address is not shared
    /// (`HubLink` refuses it).
    private func shareAddress(of found: MastiskLocator.Found, store: HubStore, libraryRoot: URL) async {
        let health = try? await store.api.health()
        let candidate = health?.publicURL.flatMap(URL.init(string:)).flatMap { HubLink.isShareable($0) ? $0 : nil }
            ?? (found.isLocal ? nil : found.baseURL)
        guard let candidate, HubLink.isShareable(candidate) else {
            phoneLinkNote = "Not shared with your iPhone: Mastisk is only reachable on this Mac"
            return
        }
        phoneLinkNote = nil
        // Library files are written one at a time, off the main actor, like the app's other writes.
        WriteQueue.shared.enqueue("hub-link", { try HubLink.write(candidate, toLibrary: libraryRoot) }) { [weak self] error in
            self?.notify("Could not tell your other devices where Mastisk is: \(error.localizedDescription)", true)
        }
    }

    /// Looks for Mastisk, sends what is queued and refreshes every list. Safe to call from
    /// anywhere, as often as wanted: a second call while one runs does nothing.
    func refresh(libraryRoot: URL) async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        await connect(libraryRoot: libraryRoot)
        guard let store else { return }
        await store.syncNow()
        await reload()
        if isConnected, digest?.isOffline == false {
            if await store.prefetchDigestArticles() > 0 { await reload() }
            await loadPinned()
            await loadNoteBodies()
        }
        if let id = selectedArticleID, article?.value.id != id || article?.isOffline == true { await loadArticle(id) }
    }

    /// Re-reads everything from the store's cache and queue.
    func reload() async {
        guard let store else { return }
        digest = await store.cachedDigest()
        articles = await store.cachedArticles()
        notes = await store.cachedNotes()
        tasks = await store.cachedTasks()
        await reloadStatus()
    }

    private func reloadStatus() async {
        guard let store else { return }
        status = await store.status()
        failedOperations = await store.failedOperations()
        waitingOperations = await store.pendingOperations()
    }

    private func loadNoteBodies() async {
        guard let store else { return }
        let missing = (notes?.value ?? []).compactMap(\.note).filter { $0.summary == nil && noteBodies[$0.id] == nil }.prefix(20)
        for note in missing {
            if let body = try? await store.api.note(id: note.id).body { noteBodies[note.id] = body }
        }
    }

    /// What to show for a note: Mastisk's summary, else the note's own text, else its slug made readable.
    func text(of row: HubNoteRow) -> String {
        guard let note = row.note else { return row.text }
        if let summary = note.summary, !summary.isEmpty { return summary }
        if let body = noteBodies[note.id], !body.isEmpty { return body }
        let words = (note.slug ?? "").replacing(/^\d{4,6}-/, with: "").replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private static func directoryName(for url: URL) -> String {
        let text = "\(url.scheme ?? "http")-\(url.host ?? "host")-\(url.port.map(String.init) ?? "default")"
        return String(text.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? $0 : "_" })
    }

    // MARK: Articles

    func open(article id: String) async {
        section = .articles
        await loadArticle(id)
    }

    private func loadArticle(_ id: String) async {
        selectedArticleID = id
        articleError = nil
        guard let store else { return }
        if let cached = await store.cachedArticle(id: id) { article = cached } else if article?.value.id != id { article = nil }
        do {
            let fresh = try await store.refreshArticle(id: id)
            if selectedArticleID == id { article = fresh }
        } catch {
            if selectedArticleID == id, article?.value.id != id {
                articleError = (error as? HubError)?.isUnreachable == true
                    ? "This article is not saved on this Mac yet, and Mastisk cannot be reached." : "\(error)"
            }
        }
        await reloadStatus()
    }

    func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { results = nil; searchNote = nil; return }
        guard let store else { return }
        do {
            let found = try await store.api.search(text)
            guard text == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            results = found.map { Hit(kind: $0.kind, targetID: $0.targetID, title: $0.title, subtitle: $0.subtitle, snippet: $0.snippet) }
            searchNote = nil
        } catch {
            guard text == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            // Offline: the saved list can still be filtered by title, which beats nothing.
            let local = (articles?.value ?? []).filter { $0.title.localizedCaseInsensitiveContains(text) || ($0.summary ?? "").localizedCaseInsensitiveContains(text) }
            results = local.map { Hit(kind: "article", targetID: $0.id, title: $0.title, subtitle: $0.kind, snippet: $0.summary) }
            searchNote = "Mastisk cannot be reached, so this only looks at titles and summaries saved on this Mac."
        }
    }

    func isPinned(_ id: String) -> Bool { pinned.contains(id) }

    func togglePin(_ id: String) async {
        guard let store else { return }
        let pin = !pinned.contains(id)
        if pin { pinned.insert(id) } else { pinned.remove(id) }
        await report(try? await store.setArticlePinned(id: id, pin), failure: "Could not \(pin ? "pin" : "unpin") the article.")
    }

    /// The server tells which articles are pinned only through its sidebar (ten at most).
    private func loadPinned() async {
        guard let store else { return }
        struct Sidebar: Decodable { struct Item: Decodable { var id: String }; var pinned: [Item] }
        guard let response = try? await store.api.transport.send(HubRequest(.get, "/api/sidebar", timeout: 5)), response.isSuccess,
              let sidebar = try? JSONDecoder().decode(Sidebar.self, from: response.body) else { return }
        pinned = Set(sidebar.pinned.map(\.id))
    }

    // MARK: Notes

    /// Returns whether the text was taken (so the capture box can clear).
    @discardableResult
    func capture(_ text: String, quick: Bool) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let store, !text.isEmpty else { return false }
        do {
            let outcome = quick ? try await store.quickCapture(text) : try await store.addNote(text)
            await report(outcome, success: quick ? "Captured. Mastisk files it where it belongs." : "Note saved.")
            return true
        } catch {
            notify("Could not save that: \(error.localizedDescription)", true)
            return false
        }
    }

    func deleteNote(_ id: Int) async {
        guard let store else { return }
        await report(try? await store.deleteNote(id: id), failure: "Could not delete the note.")
    }

    // MARK: Tasks

    @discardableResult
    func addTask(_ text: String, project: String?, due: Date?) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let store, !text.isEmpty else { return false }
        let project = project?.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = HubTaskDraft(text: text, project: project?.isEmpty == false ? project : nil, due: due.map(Self.day))
        do {
            await report(try await store.addTask(draft), success: "Task added.")
            return true
        } catch {
            notify("Could not add the task: \(error.localizedDescription)", true)
            return false
        }
    }

    func setChecked(_ row: HubTaskRow, _ checked: Bool) async {
        guard let store, !row.task.uid.hasPrefix("pending-") else { return }
        await report(try? await store.setTaskChecked(uid: row.task.uid, checked), failure: "Could not update the task.")
    }

    private static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
    static func day(_ date: Date) -> String { formatter().string(from: date) }
    static func date(fromDay text: String) -> Date? { formatter().date(from: text) }

    // MARK: Ask

    func ask(_ question: String) async {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isAsking else { return }
        var exchange = Exchange(question: question)
        guard let store, !isOffline else {
            exchange.error = "Ask needs Mastisk to be reachable. Your question was not sent."
            exchanges.insert(exchange, at: 0)
            return
        }
        exchanges.insert(exchange, at: 0)
        isAsking = true
        defer { isAsking = false }
        do {
            let answer = try await store.api.ask(question, conversationID: conversationID)
            conversationID = answer.conversationID ?? conversationID
            exchanges[0].answer = answer
        } catch {
            exchanges[0].error = "\(error)"
        }
        await reloadStatus()
    }

    // MARK: Failed operations

    func retry(_ id: String) async {
        guard let store else { return }
        try? await store.retry(operationID: id)
        await store.syncNow()
        await reload()
    }

    func discard(_ id: String) async {
        guard let store else { return }
        try? await store.discard(operationID: id)
        await reload()
    }

    // MARK: Plumbing

    /// Shows what a write came to, then re-reads the lists so the change (or its pending
    /// row) is on screen.
    private func report(_ outcome: HubWriteOutcome?, success: String? = nil, failure: String = "Could not save that.") async {
        switch outcome {
        case .done?: if let success { notify(success, false) }
        case .queued?: notify("Saved on this Mac. It is sent when Mastisk is reachable.", false)
        case .rejected(_, let message)?: notify("Mastisk refused it: \(message)", true)
        case nil: notify(failure, true)
        }
        await reload()
    }

    // MARK: Debug

    /// `hub`, `hub <section>`, `hub close`, `hub capture|note|task|check|open|ask|search …`,
    /// `hub sync`, `hub dump`. See docs/driving-the-app.md.
    func debug(_ arg: String, app: AppModel) async {
        let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
        let verb = parts.first ?? ""
        let rest = parts.count > 1 ? parts[1] : ""
        let root = app.library.root
        // The commands act on the store, which the hub screen opens; they work without it on screen too.
        if store == nil, !["", "close"].contains(verb), Section(rawValue: verb) == nil { await connect(libraryRoot: root) }
        func find<T>(_ items: [T], _ text: (T) -> String) -> T? { items.first { text($0).localizedCaseInsensitiveContains(rest) } }
        switch verb {
        case "": app.openHub()
        case "close": app.closeHub()
        case "capture": await capture(rest, quick: true)
        case "note": await capture(rest, quick: false)
        case "task":
            // task <text> [due=YYYY-MM-DD] [project=name]
            var words = rest.split(separator: " ").map(String.init), due: Date?, project: String?
            while let last = words.last, last.hasPrefix("due=") || last.hasPrefix("project=") {
                if last.hasPrefix("due=") { due = Self.date(fromDay: String(last.dropFirst(4))) } else { project = String(last.dropFirst(8)) }
                words.removeLast()
            }
            await addTask(words.joined(separator: " "), project: project, due: due)
        case "check":
            if let row = find(tasks?.value ?? [], { $0.task.text }) { await setChecked(row, !row.task.checked) } else { DebugHooks.log("hub check: no task matches “\(rest)”") }
        case "open":
            if let item = find(articles?.value ?? [], { $0.title }) { app.openHub(.articles); await open(article: item.id) } else { DebugHooks.log("hub open: no article matches “\(rest)”") }
        case "search": app.openHub(.articles); query = rest; await search()
        case "ask": app.openHub(.ask); await ask(rest)
        case "sync": await refresh(libraryRoot: root)
        case "focus": focusInput()
        case "first": openFirstArticle()
        case "checkfirst": await checkFirstOpenTask()
        case "dump":
            let all = tasks?.value ?? []
            DebugHooks.log("hub reachable=\(String(describing: status?.isReachable)) host=\(baseURL?.host ?? "none") port=\(baseURL?.port ?? 0) section=\(section.rawValue) threads=\(digest?.value.threads.count ?? -1) articles=\(articles?.value.count ?? -1) notes=\(notes?.value.count ?? -1) pendingNotes=\(notes?.value.filter(\.isPending).count ?? 0) tasks=\(all.filter { !$0.task.checked }.count)open/\(all.count)total pendingTasks=\(all.filter(\.isPending).count) pending=\(status?.pendingCount ?? -1) failed=\(status?.failedCount ?? -1) lastSync=\(status?.lastSync.map { ISODate.string($0) } ?? "never") exchanges=\(exchanges.count) selected=\(selectedArticleID ?? "none") pinned=\(pinned.count)")
        default:
            if let section = Section(rawValue: verb) { app.openHub(section) } else { DebugHooks.log("unknown hub command: \(arg)") }
        }
    }
}
