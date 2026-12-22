#if DEBUG
import CoreaderKit
import CoreaderUI
import Foundation

// Debug-build launch hooks, so a script can open a screen and run a few actions in a
// simulator (`simctl launch` passes `SIMCTL_CHILD_<NAME>` as `<NAME>`). Compiled out of
// Release builds. Read from the launch environment only: no URL, setting or UI reaches
// them. The parsing is `DebugLaunch` in CoreaderKit.
//
//   COREADER_LIBRARY        absolute path of a fixture library: no folder picker, no bookmark
//   COREADER_MASTISK_URL    Mastisk address; plain http only for 127.0.0.1 / localhost
//   COREADER_DEBUG_ROUTE    screen to open (see `DebugRoute`)
//   COREADER_DEBUG_ACTIONS  `;`-separated actions (see `DebugAction`)
//   COREADER_DEBUG_LOG      absolute path; one state line is written there after the actions
struct DebugEnvironment: Sendable {
    static let current = DebugEnvironment(ProcessInfo.processInfo.environment)

    var library: String?
    var mastiskURL: URL?
    var routeText: String?
    var route: DebugRoute?
    var actions: [DebugAction]
    var logPath: String?

    init(_ environment: [String: String]) {
        func value(_ key: String) -> String? {
            environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyText
        }
        library = value(LibraryConfig.libraryEnvironmentKey)
        mastiskURL = DebugLaunch.mastiskOverride(value(DebugLaunch.mastiskKey))
        routeText = value(DebugLaunch.routeKey)
        route = DebugLaunch.parseRoute(routeText)
        actions = DebugLaunch.parseActions(environment[DebugLaunch.actionsKey])
        logPath = value(DebugLaunch.logKey)
    }
}

private extension String {
    var nonEmptyText: String? { isEmpty ? nil : self }
}

extension AppModel {
    /// Routes that need only the library open right away, so a screenshot need not wait for
    /// Mastisk.
    func debugBeforeSync() async {
        let env = DebugEnvironment.current
        if env.routeText != nil, env.route == nil { debugRouteResult = "unrecognized" }
        if let route = env.route, !route.needsHubData { debugRouteResult = await debugApply(route) }
    }

    /// After the first sync attempt: the routes that need Mastisk's data, then the actions,
    /// then the state line.
    func debugAfterSync() async {
        let env = DebugEnvironment.current
        if let route = env.route, route.needsHubData { debugRouteResult = await debugApply(route) }
        var outcomes: [String] = []
        for action in env.actions {
            outcomes.append("\(action.label):\(await debugRun(action))")
        }
        guard let path = env.logPath else { return }
        var state = await debugState()
        state.route = debugRouteResult ?? "none"
        state.actions = outcomes
        try? AtomicFile.write(state.line() + "\n", to: URL(fileURLWithPath: path))
    }

    private func debugApply(_ route: DebugRoute) async -> String {
        func book(_ query: String) -> BookEntry? { DebugLaunch.firstMatch(query, in: books, by: { $0.book.title }) }
        switch route {
        case .library:
            show(.library)
        case .book(let query):
            guard let entry = book(query) else { return "no book matching \(query)" }
            show(.library, pushing: [.book(entry.id)])
        case .read(let query, let fraction):
            guard let entry = book(query) else { return "no book matching \(query)" }
            section = .library
            open(entry, link: fraction.map { .location(bookID: entry.id, locator: Locator(fraction: $0)) })
        case .notebook:
            show(.notebook)
        case .settings:
            show(.settings)
        case .graph(let books, let focus):
            graphSource = books ? .books : .wiki
            graphFocusID = focus
            show(.graph)
        case .insights: show(.insights)
        case .section(let name, let detail):
            guard let target = AppSection(rawValue: name) else { return "no section \(name)" }
            if target == .search { searchSeed = detail }
            show(target, pushing: detail.flatMap { Self.detailRoute(target, $0) }.map { [$0] } ?? [])
        case .hubToday: show(.today)
        case .hubArticles: show(.articles)
        case .hubNotes: show(.notes)
        case .hubTasks: show(.todos)
        case .hubAsk: show(.ask)
        case .hubCapture:
            show(.today)
            hubSheet = .capture
        case .hubSync:
            show(.today)
            hubSheet = .sync
        case .hubArticle(let query):
            guard let hub else { return "no Mastisk address" }
            var found: ArticleRoute?
            if let articles = await hub.cachedArticles()?.value,
               let match = DebugLaunch.firstMatch(query, in: articles, by: { $0.title }) {
                found = ArticleRoute(id: match.id, title: match.title)
            } else if let threads = await hub.cachedDigest()?.value.threads,
                      let match = DebugLaunch.firstMatch(query, in: threads, by: { $0.title }) {
                found = ArticleRoute(id: match.articleID, title: match.title)
            }
            // Anything else is taken as an article id, so a screenshot can open any article.
            if found == nil, !query.contains(" ") { found = ArticleRoute(id: query, title: query) }
            guard let found else { return "no article matching \(query)" }
            show(.articles, pushing: [.article(found)])
        }
        return "ok"
    }

    /// The screen a section pushes for `detail`, so a screenshot run can open it directly.
    private static func detailRoute(_ section: AppSection, _ detail: String) -> AppRoute? {
        switch section {
        case .today: detail == "history" ? .digestHistory : .digestDay(detail)
        case .journal: .journalDay(detail)
        case .learning:
            detail.hasPrefix("lesson-") ? Int(detail.dropFirst(7)).map(AppRoute.lesson) : Int(detail).map(AppRoute.learningGoal)
        case .roundtables: Int(detail).map(AppRoute.roundtable)
        case .projects: .project(detail)
        case .people: .person(detail)
        case .inventory: .inventoryItem(detail)
        case .content: .contentItem(detail)
        case .quotes: .quote(detail)
        case .notes: Int(detail).map(AppRoute.note)
        default: nil
        }
    }

    private func debugRun(_ action: DebugAction) async -> String {
        switch action {
        case .note(let text):
            return await debugHubWrite { try await $0.addNote(text) }
        case .capture(let text):
            return await debugHubWrite { try await $0.quickCapture(text) }
        case .task(let text):
            return await debugHubWrite { try await $0.addTask(HubTaskDraft(text: text)) }
        case .check(let query), .uncheck(let query):
            var checked = true
            if case .uncheck = action { checked = false }
            guard let rows = await hub?.cachedTasks()?.value,
                  let row = DebugLaunch.firstMatch(query, in: rows, by: { $0.task.text }) else { return "error: no task matching \(query)" }
            return await debugHubWrite { try await $0.setTaskChecked(uid: row.task.uid, checked) }
        case .ask(let title, let selection):
            guard let entry = DebugLaunch.firstMatch(title, in: books, by: { $0.book.title }) else {
                return "error: no book matching \(title)"
            }
            ask(scope: .book(entry), selection: selection)
            return "done"
        case .follow(let link):
            guard let target = LinkTarget.parse(link) else { return "error: not a link" }
            follow(target)
            return "done"
        case .bookNote(let title, let text):
            guard let writer, let entry = DebugLaunch.firstMatch(title, in: books, by: { $0.book.title }) else {
                return "error: no book matching \(title)"
            }
            do {
                try await writer.addNote(text, to: entry)
                await reloadBooks()
                return "done"
            } catch {
                return "error: \(error.localizedDescription)"
            }
        case .status(let title, let status):
            guard let entry = DebugLaunch.firstMatch(title, in: books, by: { $0.book.title }) else {
                return "error: no book matching \(title)"
            }
            if let problem = await updateBook(entry, { $0.settingStatus(status, now: Date()) }) { return "error: \(problem)" }
            return "done"
        case .sync:
            await sync()
            return "done"
        case .invalid:
            return "invalid"
        }
    }

    /// The store call a button makes, then the redraw it makes.
    private func debugHubWrite(_ write: (HubStore) async throws -> HubWriteOutcome) async -> String {
        guard let hub else { return "error: no Mastisk address" }
        do {
            let outcome = try await write(hub)
            await screens?.showCurrent()
            await refreshStatus()
            switch outcome {
            case .done: return "done"
            case .queued: return "queued"
            case .rejected(let status, let message): return "rejected: \(status) \(message)"
            }
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }

    private func debugState() async -> DebugState {
        var state = DebugState()
        state.library = library == nil ? "notOpen" : "ready"
        state.books = booksLoaded ? books.count : nil
        if let writer { state.annotations = (try? await writer.allNotes())?.count }
        await screens?.showCurrent()
        if let hub {
            let status = await hub.status()
            hubStatus = status
            state.hubReachable = status.isReachable
            state.pending = status.pendingCount
            state.failed = status.failedCount
        }
        state.host = hubAddress.address?.url.host()
        state.digestThreads = screens?.digest.state.value?.threads.count
        state.articles = screens?.articles.state.value?.count
        state.notes = screens?.notes.state.value?.count
        state.tasks = screens?.tasks.state.value?.count
        return state
    }
}
#endif
