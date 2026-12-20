import Foundation
import Synchronization
@testable import CoreaderKit

// Synthetic payloads written by hand from the Mastisk route code (routes/*.py and the db
// helpers they call), and a fake server to answer them. Nothing here touches a real Mastisk.

extension HubResponse {
    static func json(_ status: Int, _ text: String) -> HubResponse { HubResponse(status: status, body: Data(text.utf8)) }
    static func json(_ text: String) -> HubResponse { json(200, text) }
}

enum HubJSON {
    static let health = #"{"ok": true, "public_url": "https://mini.example.ts.net:8443", "instance_id": "0123456789abcdef0123456789abcdef"}"#

    static let digest = #"""
    {"date": "Tue · Dec 15", "iso_date": "2026-12-15", "prev_date": "2026-12-14", "next_date": null,
     "summary": "4 sources read, 2 pages touched, 1 new concept clusters this week. Top 1 of 9 surfaced below.",
     "counters": [{"label": "Sources read", "value": 4}, {"label": "Open questions", "value": 7}],
     "threads": [{"title": "Agent skill composition", "body": "How skills stack.", "sources": 3,
                  "links": ["Prompt caching", "Tool use"], "article_id": "agent-skill-composition",
                  "scores": {"quality": 0.82, "interest": 0.7, "final": 0.76}, "feedback": "yes"}],
     "queue": ["Podcast: evals at scale"], "meta": {"considered": 9, "selected": 1, "unshown": 8}}
    """#

    static let articleList = #"""
    {"articles": [{"id": "agent-skill-composition", "kind": "Concept", "title": "Agent skill composition",
      "slug": "agent-skill-composition", "aka_json": "[]", "summary": "How skills stack.", "body_md": "# Skills",
      "confidence": 0.7, "reading_minutes": 4, "sources_count": 3, "backlinks_count": 2, "forwardlinks_count": 1,
      "created_at": "2026-12-10 08:00:00", "updated_at": "2026-12-15 07:30:00", "updated_by": "Compiler",
      "vault_path": "wiki/concepts/agent-skill-composition.md", "hero_image_url": null}]}
    """#

    static let article = #"""
    {"id": "agent-skill-composition", "kind": "Concept", "title": "Agent skill composition", "slug": "agent-skill-composition",
     "aka": ["skill stacking"], "summary": "How skills stack.", "body_md": "# Skills\n\nBody.", "confidence": 0.7,
     "created_at": "2026-12-10 08:00:00", "updated_at": "2026-12-15 07:30:00", "updated_by": "Compiler",
     "vault_path": "wiki/concepts/agent-skill-composition.md",
     "sections": [{"idx": 0, "h": "Overview", "body": "Skills compose.", "kind": "section"}],
     "related": [{"id": "tool-use", "label": "Tool use", "weight": 0.5}],
     "backlinkList": [{"id": "x", "title": "X", "snippet": "", "weight": 0.1}],
     "sourceList": [{"kind": "web", "title": "A post", "url": "https://example.com/p", "date": "2026-12-01"}],
     "readingTime": "4 min", "sources": 3, "backlinks": 1, "forwardlinks": 1, "heroImageUrl": null, "media": []}
    """#

    /// A small article with the given id; ids starting "gone" do not exist on the fake server.
    static func article(id: String) -> String {
        """
        {"id": "\(id)", "kind": "Concept", "title": "Article \(id)", "slug": "\(id)", "summary": "About \(id).",
         "body_md": "# \(id)", "updated_at": "2026-12-15 07:30:00", "sections": [], "related": [], "sourceList": [],
         "readingTime": "2 min", "heroImageUrl": null}
        """
    }

    /// A digest whose threads point at the given article ids.
    static func digest(articles ids: [String]) -> String {
        let threads = ids.map { #"{"title": "Thread \#($0)", "article_id": "\#($0)", "links": []}"# }
        return #"{"iso_date": "2026-12-15", "threads": [\#(threads.joined(separator: ","))]}"#
    }

    static let search = #"""
    {"results": [{"kind": "article", "id": "agent-skill-composition", "title": "Agent skill composition", "subtitle": "Concept",
                  "snippet": "\u0002skill\u0003 composition", "excerpt": "\u0002skill\u0003 composition",
                  "link_target": "/a/agent-skill-composition", "score": -3.2},
                 {"kind": "note", "id": "12", "title": "Buy milk", "subtitle": "Note · Task", "snippet": "", "excerpt": "",
                  "link_target": "/notes/12", "score": -1.0}]}
    """#

    static let notes = #"""
    [{"id": 12, "slug": "093000-buy-milk", "path": "inbox/093000-buy-milk.md", "source": "pwa",
      "created_at": "2026-12-15 09:30:00", "classified_at": null, "classification": null, "summary": null,
      "tags": [], "escalation_state": "none"},
     {"id": 11, "slug": "081500-idea", "path": "inbox/081500-idea.md", "source": "cli",
      "created_at": "2026-12-15T08:15:00+05:30", "classified_at": "2026-12-15 08:16:00", "classification": "idea",
      "summary": "An idea about caching", "tags": ["caching"], "escalation_state": "none"}]
    """#

    static let noteDetail = #"""
    {"id": 11, "slug": "081500-idea", "path": "inbox/081500-idea.md", "source": "cli", "created_at": "2026-12-15 08:15:00",
     "classified_at": null, "classification": "idea", "summary": "An idea about caching", "tags": ["caching"],
     "escalation_state": "none", "body": "Cache the digest.", "body_sha256": "abc", "confidence": 0.9,
     "escalation_trigger": null, "escalation_article_id": null, "escalation_retry_count": 0, "deleted_at": null,
     "related_articles": [{"article_id": "agent-skill-composition", "title": "Agent skill composition", "rank": 0}]}
    """#

    static func task(uid: String = "t-1a2b", text: String = "Send invoice", checked: Bool = false, due: String? = "2026-12-16") -> String {
        """
        {"uid": "\(uid)", "host_path": "journal/2026-12-15.md", "line_number": 4, "text": "\(text)", "checked": \(checked),
         "status": "\(checked ? "done" : "open")", "due": \(due.map { "\"\($0)\"" } ?? "null"), "scheduled": null, "priority": "high",
         "domain": "work", "project": null, "recurrence": null, "tags": ["billing"], "links": [], "needs_triage": false,
         "last_activity_at": "2026-12-15 07:00:00", "staleness_days": null, "slipping_muted_until": null, "slipping_muted": 0,
         "reminder_lead_minutes": null, "no_reminder": false, "review_at": null, "recurrence_materialized_key": null,
         "recurrence_unparsed": false, "deleted_at": null, "created_at": "2026-12-15 07:00:00", "updated_at": "2026-12-15 07:00:00"}
        """
    }

    static let ask = #"""
    {"answer": "Skills compose through shared tools [S1].", "provider": "claude", "mode": "wiki", "research_status": "not_requested",
     "coverage": {"article": 1}, "sources": [{"ref": "S1", "id": "agent-skill-composition", "kind": "article",
       "title": "Agent skill composition", "href": "/a/agent-skill-composition", "excerpt": "Skills compose.", "cited": true,
       "created_at": null, "updated_at": null, "source_dates": [], "retrieved_at": null}],
     "retrieved_sources": [], "cites": ["Agent skill composition"], "hits": [], "conversation_id": "c0ffee"}
    """#

    static let journalDay = """
    {"date": "2026-12-15", "path": "journal/2026-12-15.md", "mood": 4, "energy": null, "log_count": 2, "has_reflections": false,
     "frontmatter": {"mood": 4}, "body_md": "## Tasks\\n\\n## Log\\n- 09:00 coffee\\n",
     "sections": {"Tasks": "", "Log": "- 09:00 coffee"}, "tasks": [\(task())], "routine_completions": [], "fired_reminders": []}
    """

    static let feed = #"""
    {"feed": [{"t": "5m", "agent": "compiler", "verb": "compiled", "obj": "Agent skill composition", "touched": 2}], "agents": []}
    """#

    static let coreader = #"""
    {"enabled": true, "library_root": "/Users/a/Coreader", "root_source": "config", "library_exists": true, "books": 3, "last_scan": {"upserted": 3}}
    """#
}

/// Lets a test hold a request in the air to exercise what happens meanwhile.
actor Gate {
    private var isOpen = false
    private var arrivals = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var watchers: [CheckedContinuation<Void, Never>] = []

    /// Called by the fake on each request: announces itself, then waits until opened.
    func pass() async {
        arrivals += 1
        watchers.forEach { $0.resume() }
        watchers = []
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func waitForArrival() async {
        if arrivals > 0 { return }
        await withCheckedContinuation { watchers.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

/// A Mastisk that keeps notes and tasks in memory and answers the routes the Hub uses.
/// `supportsCheckedPatch` switches between the deployed server (which ignores `checked` on
/// `PATCH /api/tasks/{uid}`) and a newer one that honours it.
final class FakeMastisk: HubTransport {
    struct State: Sendable {
        var requests: [HubRequest] = []
        var offline = false
        var notes: [(id: Int, text: String)] = [(12, "Buy milk")]
        var tasks: [(uid: String, text: String, checked: Bool, due: String?)] = [("t-1a2b", "Send invoice", false, "2026-12-16")]
        var nextNoteID = 100
        var toggles = 0
        /// When set, every write answers with this status.
        var rejectWrites: Int?
        var canned: [String: HubResponse] = [:]
    }

    let state = Mutex(State())
    let supportsCheckedPatch: Bool
    let gate: Gate?

    init(supportsCheckedPatch: Bool = true, gate: Gate? = nil) {
        self.supportsCheckedPatch = supportsCheckedPatch
        self.gate = gate
    }

    var requests: [HubRequest] { state.withLock { $0.requests } }
    func requests(_ method: HubRequest.Method, _ path: String) -> [HubRequest] { requests.filter { $0.method == method && $0.path == path } }
    func setOffline(_ value: Bool) { state.withLock { $0.offline = value } }
    func mutate(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
    func read<T>(_ body: (State) -> T) -> T { state.withLock { body($0) } }

    func send(_ request: HubRequest) async throws -> HubResponse {
        state.withLock { $0.requests.append(request) }
        await gate?.pass()
        // Read after the gate so a test can drop the connection while a request is held.
        return try state.withLock { state in
            if state.offline { throw HubError.unreachable("offline") }
            return route(request, &state)
        }
    }

    private func route(_ request: HubRequest, _ state: inout State) -> HubResponse {
        if let canned = state.canned["\(request.method.rawValue) \(request.path)"] { return canned }
        let parts = request.path.split(separator: "/").map(String.init)
        let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let isWrite = request.method != .get
        if isWrite, let status = state.rejectWrites { return .json(status, #"{"detail": "text must be non-blank"}"#) }

        // Dynamic segments are folded into `{}` so routes can be matched as plain strings.
        var pattern = request.path
        var arg = ""
        if parts.count == 3, ["notes", "tasks", "articles", "journal"].contains(parts[1]) { pattern = "/api/\(parts[1])/{}"; arg = parts[2] }
        if parts.count == 4, parts[1] == "tasks", parts[3] == "toggle" { pattern = "/api/tasks/{}/toggle"; arg = parts[2] }
        if parts.count == 4, parts[1] == "articles", parts[3] == "pin" { pattern = "/api/articles/{}/pin"; arg = parts[2] }

        switch "\(request.method.rawValue) \(pattern)" {
        case "GET /api/health": return .json(HubJSON.health)
        case "GET /api/digest": return .json(HubJSON.digest)
        case "GET /api/articles": return .json(HubJSON.articleList)
        case "GET /api/articles/{}":
            return arg.hasPrefix("gone") ? .json(404, #"{"detail": "article not found"}"#) : .json(HubJSON.article(id: arg))
        case "GET /api/journal/{}": return .json(HubJSON.journalDay)
        case "GET /api/notes":
            let items = state.notes.map { #"{"id": \#($0.id), "slug": "n\#($0.id)", "source": "pwa", "created_at": "2026-12-15 09:30:00", "summary": "\#($0.text)", "tags": []}"# }
            return .json("[\(items.joined(separator: ","))]")
        case "POST /api/notes", "POST /api/quick-capture":
            let id = state.nextNoteID
            state.nextNoteID += 1
            state.notes.insert((id, body["text"] as? String ?? ""), at: 0)
            return .json(201, #"{"id": \#(id), "slug": "n\#(id)", "path": "inbox/n\#(id).md", "created_at": "2026-12-15 10:00:00", "linked_article_id": null, "type": "note"}"#)
        case "DELETE /api/notes/{}":
            guard let index = state.notes.firstIndex(where: { String($0.id) == arg }) else { return .json(404, #"{"detail": "note not found"}"#) }
            state.notes.remove(at: index)
            return HubResponse(status: 204)
        case "GET /api/tasks": return .json("[\(state.tasks.map { HubJSON.task(uid: $0.uid, text: $0.text, checked: $0.checked, due: $0.due) }.joined(separator: ","))]")
        case "POST /api/tasks":
            state.tasks.append(("t-new\(state.tasks.count)", body["text"] as? String ?? "", false, body["due"] as? String))
            let task = state.tasks.last!
            return .json(201, HubJSON.task(uid: task.uid, text: task.text, checked: false, due: task.due))
        case "PATCH /api/tasks/{}/toggle":
            guard let index = state.tasks.firstIndex(where: { $0.uid == arg }) else { return .json(404, #"{"detail": "task not found"}"#) }
            state.tasks[index].checked.toggle()
            state.toggles += 1
            return taskReply(state.tasks[index])
        case "PATCH /api/tasks/{}":
            guard let index = state.tasks.firstIndex(where: { $0.uid == arg }) else { return .json(404, #"{"detail": "task not found"}"#) }
            if supportsCheckedPatch, let checked = body["checked"] as? Bool { state.tasks[index].checked = checked }
            if body.keys.contains("due") { state.tasks[index].due = body["due"] as? String }
            return taskReply(state.tasks[index])
        case "POST /api/articles/{}/pin", "DELETE /api/articles/{}/pin": return .json(#"{"ok": true}"#)
        default: return .json(404, #"{"detail": "Not Found"}"#)
        }
    }

    private func taskReply(_ task: (uid: String, text: String, checked: Bool, due: String?)) -> HubResponse {
        .json(HubJSON.task(uid: task.uid, text: task.text, checked: task.checked, due: task.due))
    }
}
