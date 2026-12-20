#if DEBUG
import Foundation

// Parsing for the iPhone app's DEBUG-only launch hooks, which let a script open a screen and
// run a few actions through a simulator launch environment. Pure functions: the app calls
// them only inside `#if DEBUG`, and nothing reads a URL or any UI for them. The whole file is
// compiled out of Release builds, so the variable names are not in a shipped binary.

/// Where to open the app (`COREADER_DEBUG_ROUTE`).
public enum DebugRoute: Sendable, Equatable {
    case library
    /// Book page; the text is part of the title.
    case book(String)
    /// The reader, optionally at a fraction through the book (0...1).
    case read(String, fraction: Double?)
    case notebook
    case hubToday, hubArticles, hubNotes, hubTasks, hubAsk
    case hubArticle(String)
    case hubCapture, hubSync
    case settings
    /// The Graph section: the local books graph or the wiki, optionally at one page (its article id).
    case graph(books: Bool, focus: String?)
    case insights
    /// Any section by its raw name (`section:journal`), with an optional detail to push (`section:journal:2026-06-12`).
    case section(String, detail: String?)

    /// Needs what the first Mastisk sync fetched before it can resolve.
    public var needsHubData: Bool {
        if case .hubArticle = self { true } else { false }
    }
}

/// One model-level action (`COREADER_DEBUG_ACTIONS`), run through the same code the buttons use.
public enum DebugAction: Sendable, Equatable {
    case note(String)
    case capture(String)
    case task(String)
    case check(String)
    case uncheck(String)
    case bookNote(title: String, text: String)
    case status(title: String, ReadingStatus)
    case sync
    /// `app.ask(scope:selection:)` for a book, as the reader's Ask button calls it.
    case ask(title: String, selection: String?)
    /// Follows a link as a tap on it would: `/a/<id>`, `/notes/<id>`, an address.
    case follow(String)
    /// Text that is not an action; reported in the log, never run.
    case invalid(String)

    /// Short name used in the log line.
    public var label: String {
        switch self {
        case .note: "note"
        case .capture: "capture"
        case .task: "task"
        case .check: "check"
        case .uncheck: "uncheck"
        case .bookNote: "booknote"
        case .status: "status"
        case .sync: "sync"
        case .ask: "ask"
        case .follow: "follow"
        case .invalid(let text): "invalid(\(text))"
        }
    }
}

public enum DebugLaunch {
    public static let routeKey = "COREADER_DEBUG_ROUTE"
    public static let actionsKey = "COREADER_DEBUG_ACTIONS"
    public static let logKey = "COREADER_DEBUG_LOG"
    public static let mastiskKey = "COREADER_MASTISK_URL"

    /// nil for no route and for one that is not recognised.
    public static func parseRoute(_ text: String?) -> DebugRoute? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        switch text {
        case "library": return .library
        case "notebook": return .notebook
        case "settings": return .settings
        case "hub.today": return .hubToday
        case "hub.articles": return .hubArticles
        case "hub.notes": return .hubNotes
        case "hub.tasks": return .hubTasks
        case "hub.ask": return .hubAsk
        case "hub.capture": return .hubCapture
        case "hub.sync": return .hubSync
        case "graph": return .graph(books: false, focus: nil)
        case "graph.books": return .graph(books: true, focus: nil)
        case "insights": return .insights
        default: break
        }
        func argument(_ prefix: String) -> String? {
            guard text.hasPrefix(prefix) else { return nil }
            return String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces).nonEmpty
        }
        if let rest = argument("section:") {
            let parts = rest.split(separator: ":", maxSplits: 1).map(String.init)
            return .section(parts[0], detail: parts.count > 1 ? parts[1] : nil)
        }
        if let title = argument("book:") { return .book(title) }
        if let title = argument("hub.article:") { return .hubArticle(title) }
        if let id = argument("graph.focus:") { return .graph(books: false, focus: id) }
        if let rest = argument("read:") {
            if rest.hasPrefix("@") { return nil }
            // The last "@" starts a fraction, if what follows is a number.
            if let at = rest.lastIndex(of: "@"), let value = Double(rest[rest.index(after: at)...]), value.isFinite,
               let title = String(rest[..<at]).trimmingCharacters(in: .whitespaces).nonEmpty {
                return .read(title, fraction: min(max(value, 0), 1))
            }
            return .read(rest, fraction: nil)
        }
        return nil
    }

    /// Actions separated by `;` (so the text of one cannot contain a semicolon).
    public static func parseActions(_ text: String?) -> [DebugAction] {
        guard let text else { return [] }
        return text.split(separator: ";", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map(parseAction)
    }

    static func parseAction(_ text: String) -> DebugAction {
        if text == "sync" { return .sync }
        guard let colon = text.firstIndex(of: ":") else { return .invalid(text) }
        let name = text[..<colon]
        let value = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return .invalid(text) }
        switch name {
        case "note": return .note(value)
        case "capture": return .capture(value)
        case "task": return .task(value)
        case "check": return .check(value)
        case "uncheck": return .uncheck(value)
        case "booknote":
            guard let bar = value.firstIndex(of: "|"),
                  let title = String(value[..<bar]).trimmingCharacters(in: .whitespaces).nonEmpty,
                  let note = String(value[value.index(after: bar)...]).trimmingCharacters(in: .whitespaces).nonEmpty else { return .invalid(text) }
            return .bookNote(title: title, text: note)
        case "follow": return .follow(value)
        case "ask":
            let parts = value.split(separator: "|", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
            guard let title = parts.first?.nonEmpty else { return .invalid(text) }
            return .ask(title: title, selection: parts.count > 1 ? parts[1].nonEmpty : nil)
        case "status":
            guard let equals = value.lastIndex(of: "="),
                  let title = String(value[..<equals]).trimmingCharacters(in: .whitespaces).nonEmpty,
                  let status = status(String(value[value.index(after: equals)...])) else { return .invalid(text) }
            return .status(title: title, status)
        default: return .invalid(text)
        }
    }

    private static func status(_ text: String) -> ReadingStatus? {
        switch text.trimmingCharacters(in: .whitespaces).lowercased() {
        case "reading": .reading
        case "read": .read
        case "to-read", "toread", "to_read": .toRead
        default: nil
        }
    }

    /// `COREADER_MASTISK_URL`: plain `http` only for loopback (`127.0.0.1`, `localhost`),
    /// the simulator's own machine; anything else must be an https address, as in Settings.
    public static func mastiskOverride(_ text: String?) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        guard text.lowercased().hasPrefix("http://") else {
            return try? HubAddressing.parseManual(text).get()
        }
        guard var parts = URLComponents(string: text), let host = parts.host?.lowercased(),
              ["127.0.0.1", "localhost"].contains(host), parts.user == nil, parts.password == nil else { return nil }
        parts.scheme = "http"
        parts.host = host
        parts.query = nil
        parts.fragment = nil
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.url
    }

    /// The first item whose text contains `query`, ignoring case and accents.
    public static func firstMatch<T>(_ query: String, in items: [T], by text: (T) -> String) -> T? {
        func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }
        let needle = fold(query.trimmingCharacters(in: .whitespaces))
        guard !needle.isEmpty else { return nil }
        return items.first { fold(text($0)).contains(needle) }
    }
}

/// The one line the app writes to `COREADER_DEBUG_LOG` once its actions have run.
public struct DebugState: Sendable, Equatable {
    public var library = "unknown"
    public var books: Int?
    public var annotations: Int?
    public var hubReachable: Bool?
    public var host: String?
    public var digestThreads: Int?
    public var articles: Int?
    public var notes: Int?
    public var tasks: Int?
    public var pending: Int?
    public var failed: Int?
    /// "ok", "none", or why the route did not resolve.
    public var route = "none"
    /// One entry per action: `name:outcome`.
    public var actions: [String] = []

    public init() {}

    public func line() -> String {
        func n(_ value: Int?) -> String { value.map(String.init) ?? "-" }
        let reachable = hubReachable.map { $0 ? "true" : "false" } ?? "unknown"
        let fields = [
            "library=\(library)", "books=\(n(books))", "annotations=\(n(annotations))",
            "hubReachable=\(reachable)", "host=\(host ?? "-")", "digestThreads=\(n(digestThreads))",
            "articles=\(n(articles))", "notes=\(n(notes))", "tasks=\(n(tasks))",
            "pending=\(n(pending))", "failed=\(n(failed))", "route=\(route)",
            "actions=\(actions.isEmpty ? "-" : actions.joined(separator: " | "))",
        ]
        // One line, whatever an error message contained.
        return fields.joined(separator: " ").split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}
#endif
