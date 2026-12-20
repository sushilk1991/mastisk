import Foundation

/// A typed client over `HubTransport` for the Mastisk routes the Hub uses. It holds no state,
/// so it is a cheap value to pass around. Every mutating call takes the caller's idempotency
/// key and sends it as `Idempotency-Key`.
///
/// The key is for the day Mastisk honours it: today's server ignores the header, so
/// resending a create after an unclear failure can create it twice. Calls that set an absolute
/// state (check, pin) are safe to resend either way.
public struct MastiskAPI: Sendable {
    public let transport: any HubTransport

    public init(transport: any HubTransport) { self.transport = transport }

    // MARK: Reads

    public func health() async throws -> HubHealth {
        try await get(HubHealth.self, "/api/health", timeout: 5)
    }

    public func digest() async throws -> HubDigest {
        try await get(HubDigest.self, "/api/digest")
    }

    public func articles(kind: String? = nil, limit: Int = 200) async throws -> [HubArticleSummary] {
        struct Page: Decodable { var articles: [HubArticleSummary] }
        var query = ["limit": String(limit)]
        if let kind { query["kind"] = kind }
        return try await get(Page.self, "/api/articles", query: query).articles
    }

    public func article(id: String) async throws -> HubArticle {
        try await get(HubArticle.self, "/api/articles/\(HubRequest.segment(id))")
    }

    /// The counts the web sidebar shows next to Concepts, Entities, Sources and Synthesis.
    public func articleKindCounts() async throws -> [HubKindCount] {
        struct Sidebar: Decodable {
            struct Node: Decodable { var kind: String; var label: String?; var count: Int?; var id: String? }
            var vault: [Node]
        }
        let sidebar = try await get(Sidebar.self, "/api/sidebar")
        let kinds = ["Concepts": "Concept", "Entities": "Entity", "Sources": "Source", "Synthesis": "Synthesis"]
        return sidebar.vault.compactMap { node in
            guard node.kind == "folder", let label = node.label, let kind = kinds[label], let count = node.count else { return nil }
            return HubKindCount(kind: kind, count: count)
        }
    }

    /// `PATCH /api/articles/{id}`: the title and the Markdown body, made from the version
    /// whose `updated_at` is `baseUpdatedAt`. A newer version answers 409.
    public func updateArticle(id: String, title: String, bodyMarkdown: String, baseUpdatedAt: String) async throws -> HubArticle {
        struct Body: Encodable { var title: String; var body_md: String; var base_updated_at: String }
        return try await decode(HubArticle.self, from: send(.patch, "/api/articles/\(HubRequest.segment(id))",
                                                           body: json(Body(title: title, body_md: bodyMarkdown, base_updated_at: baseUpdatedAt)), timeout: 30))
    }

    public func deleteArticle(id: String) async throws {
        _ = try await send(.delete, "/api/articles/\(HubRequest.segment(id))")
    }

    /// A note's file as stored in the vault (front matter included), with the fingerprint a
    /// save must quote (`GET /api/vault/file`).
    public func vaultFile(path: String) async throws -> HubVaultFile {
        try await get(HubVaultFile.self, "/api/vault/file", query: ["path": path])
    }

    /// `PUT /api/vault/file`: replaces the file when it still has the fingerprint
    /// `baseSHA256`, else answers 409. Front matter cannot change.
    public func saveVaultFile(path: String, content: String, baseSHA256: String) async throws {
        struct Body: Encodable { var path: String; var content: String; var base_sha256: String }
        _ = try await send(.put, "/api/vault/file", body: json(Body(path: path, content: content, base_sha256: baseSHA256)), timeout: 30)
    }

    public func search(_ text: String, limit: Int = 20) async throws -> [HubSearchResult] {
        struct Page: Decodable { var results: [HubSearchResult] }
        return try await get(Page.self, "/api/search", query: ["q_param": text, "limit": String(limit)]).results
    }

    public func notes(limit: Int = 50, before: Int? = nil, classification: String? = nil) async throws -> [HubNote] {
        var query = ["limit": String(limit)]
        if let before { query["before"] = String(before) }
        if let classification { query["classification"] = classification }
        return try await get([HubNote].self, "/api/notes", query: query)
    }

    public func note(id: Int) async throws -> HubNote {
        try await get(HubNote.self, "/api/notes/\(id)")
    }

    public func tasks(status: String? = nil, project: String? = nil, dueBefore: String? = nil) async throws -> [HubTask] {
        var query: [String: String] = [:]
        if let status { query["status"] = status }
        if let project { query["project"] = project }
        if let dueBefore { query["due_before"] = dueBefore }
        return try await get([HubTask].self, "/api/tasks", query: query)
    }

    /// Pending and past reminders; a to-do's own have `entityType == "task"`.
    public func reminders() async throws -> [HubReminder] {
        try await get([HubReminder].self, "/api/reminders")
    }

    /// Captures the router was not sure about, newest first.
    public func triage() async throws -> [HubTriageItem] {
        try await get([HubTriageItem].self, "/api/triage")
    }

    /// What Mastisk can say about a capture before it is sent. Nothing is written and no
    /// model is asked, so it is quick enough to call as the person types.
    public func previewCapture(text: String, ts: String?) async throws -> HubCapturePreview {
        struct Body: Encodable { var text: String; var ts: String? }
        return try await decode(HubCapturePreview.self, from: send(.post, "/api/quick-capture/preview", body: json(Body(text: text, ts: ts)), timeout: 8))
    }

    public func journalDay(_ day: String) async throws -> HubJournalDay {
        try await get(HubJournalDay.self, "/api/journal/\(HubRequest.segment(day))")
    }

    public func feed(limit: Int = 50) async throws -> [HubFeedEntry] {
        struct Page: Decodable { var feed: [HubFeedEntry] }
        return try await get(Page.self, "/api/feed", query: ["limit": String(limit)]).feed
    }

    /// The wiki as one graph, in the compact form (`GraphData(compactJSON:)` reads it).
    /// About 4 MB for a wiki of 20,000 pages, so it gets a longer timeout; the bytes are
    /// returned undecoded so the caller can cache them and decode off its actor.
    public func graphCompactData() async throws -> Data {
        try await send(.get, "/api/graph/compact", timeout: 60).body
    }

    public func growth(weeks: Int = 12) async throws -> HubGrowth {
        try await get(HubGrowth.self, "/api/stats/growth", query: ["weeks": String(weeks)])
    }

    public func coreaderStatus() async throws -> HubCoreaderStatus {
        try await get(HubCoreaderStatus.self, "/api/coreader")
    }

    /// Asks the wiki. Answers can take a minute, so this waits longer than other calls.
    /// Pass the previous answer's `conversationID` to continue its conversation. `scope` is
    /// what the thread is about (send it with every question: the server restates it on the
    /// conversation each turn), `selection` a passage the question is about, `research` adds
    /// live web evidence.
    public func ask(_ question: String, conversationID: String? = nil, scope: HubAskScope? = nil,
                    selection: String? = nil, research: Bool = false) async throws -> HubAnswer {
        struct Body: Encodable {
            var question: String
            var conversation_id: String?
            var selection: String?
            var mode: String
            var article_id: String?
            var note_id: Int?
            var book_slug: String?
            var digest_date: String?
        }
        var body = Body(question: question, conversation_id: conversationID, selection: selection, mode: research ? "research" : "wiki")
        switch scope?.kind {
        case .article: body.article_id = scope?.id
        case .note: body.note_id = scope.flatMap { Int($0.id) }
        case .book: body.book_slug = scope?.id
        case .digest: body.digest_date = scope?.id
        case nil: break
        }
        return try await decode(HubAnswer.self, from: send(.post, "/api/ask", body: json(body), timeout: 120))
    }

    public func deleteAskConversation(id: String) async throws {
        _ = try await send(.delete, "/api/ask/conversations/\(HubRequest.segment(id))")
    }

    public func askConversations(limit: Int = 30) async throws -> [HubConversationSummary] {
        struct Page: Decodable { var conversations: [HubConversationSummary] }
        return try await get(Page.self, "/api/ask/conversations", query: ["limit": String(limit)]).conversations
    }

    public func askConversation(id: String) async throws -> HubConversation {
        try await get(HubConversation.self, "/api/ask/conversations/\(HubRequest.segment(id))")
    }

    /// The books in Apple Books on the Mac that hosts Mastisk. 404: this Mastisk predates the
    /// route. 503 carries the reason (no Apple Books library, no `coreader` command) in its message.
    public func appleBooks() async throws -> HubAppleBookList {
        try await get(HubAppleBookList.self, "/api/library/apple-books", timeout: 90)
    }

    // MARK: Tweet threads (drafts only: nothing is posted)

    public func tweetThreads(limit: Int = 50) async throws -> [HubTweetThread] {
        try await get([HubTweetThread].self, "/api/tweet-threads", query: ["limit": String(limit)])
    }

    public func tweetThread(id: Int) async throws -> HubTweetThread {
        try await get(HubTweetThread.self, "/api/tweet-threads/\(id)")
    }

    /// Starts a draft from `theme` (up to 500 characters; empty lets Mastisk pick one from
    /// recent work) and returns its id; the writing takes a minute or two (`tweetThread`).
    public func createTweetThread(theme: String) async throws -> Int {
        struct Body: Encodable { var theme: String; var window_days = 7; var include_web = true; var use_browser_context = false }
        struct Created: Decodable { var id: Int }
        return try await decode(Created.self, from: send(.post, "/api/tweet-threads", body: json(Body(theme: theme)), timeout: 30)).id
    }

    public func regenerateTweetThread(id: Int) async throws {
        _ = try await send(.post, "/api/tweet-threads/\(id)/regenerate", timeout: 30)
    }

    public func deleteTweetThread(id: Int) async throws {
        _ = try await send(.delete, "/api/tweet-threads/\(id)")
    }

    // MARK: Writes

    /// Copies Apple Books books into the Mastisk library (Apple Books is only read). Results
    /// come back in the order of `ids`; Mastisk takes 20 ids a call and may need minutes
    /// for a large book. Not retried or queued: the caller sees the failure.
    public func importAppleBooks(ids: [String]) async throws -> [HubAppleBookImport] {
        struct Body: Encodable { var ids: [String] }
        struct Page: Decodable { var results: [HubAppleBookImport] }
        return try await decode(Page.self, from: send(.post, "/api/library/apple-books/import", body: json(Body(ids: ids)), timeout: 660)).results
    }

    @discardableResult
    public func createNote(text: String, source: HubNoteSource = .pwa, context: HubNoteContext? = nil, idempotencyKey: String) async throws -> HubCreatedNote {
        struct Body: Encodable { var text: String; var source: HubNoteSource; var context: HubNoteContext? }
        return try await acceptedObject(HubCreatedNote.self, .post, "/api/notes", body: Body(text: text, source: source, context: context), key: idempotencyKey)
    }

    /// Mastisk soft-deletes the note.
    public func deleteNote(id: Int, idempotencyKey: String) async throws {
        _ = try await send(.delete, "/api/notes/\(id)", key: idempotencyKey)
    }

    /// `ts` is the moment the person captured it (ISO 8601 with offset); Mastisk uses it to
    /// resolve "tomorrow" and files the capture on that day, which matters for a queued one.
    /// With `kind` the person has decided, and no model is asked; `due` (a to-do's date, with
    /// `kind == .task`) beats date words in the text.
    @discardableResult
    public func quickCapture(text: String, ts: String?, kind: HubCaptureKind? = nil, due: String? = nil,
                             idempotencyKey: String) async throws -> HubCaptureResult {
        struct Body: Encodable { var text: String; var ts: String?; var kind: HubCaptureKind?; var due: String? }
        // Without a kind, Mastisk asks a model where the capture belongs before it answers.
        return try await acceptedObject(HubCaptureResult.self, .post, "/api/quick-capture", body: Body(text: text, ts: ts, kind: kind, due: due),
                                        key: idempotencyKey, timeout: kind == nil ? 60 : 15)
    }

    /// Files an item the router was unsure about (or one just captured) as `target`.
    /// An item that is already gone answers 404.
    public func reclassify(itemID: String, to target: HubTriageTarget, idempotencyKey: String) async throws {
        struct Body: Encodable { var type: String }
        _ = try await send(.post, "/api/triage/\(HubRequest.segment(itemID))/reclassify", body: json(Body(type: target.rawValue)), key: idempotencyKey)
    }

    /// Replaces a to-do's own reminder: cancels its pending custom ones, then sets one at `fireAt`
    /// (ISO 8601) unless it is nil. Safe to run again.
    public func setTaskReminder(uid: String, title: String, fireAt: String?, idempotencyKey: String) async throws {
        for reminder in try await reminders() where reminder.entityType == "task" && reminder.entityID == uid
            && reminder.kind == "custom" && reminder.status == "pending" {
            do { _ = try await send(.delete, "/api/reminders/\(reminder.id)", key: idempotencyKey + ":\(reminder.id)") }
            // Fired or cancelled since the list was read: nothing left to cancel.
            catch HubError.http(let status, _) where status == 404 || status == 409 { continue }
        }
        guard let fireAt else { return }
        struct Body: Encodable { var kind = "custom"; var fire_at: String; var title: String; var body: String; var entity_type = "task"; var entity_id: String }
        _ = try await send(.post, "/api/reminders", body: json(Body(fire_at: fireAt, title: "To-do", body: title, entity_id: uid)), key: idempotencyKey)
    }

    @discardableResult
    public func createTask(_ draft: HubTaskDraft, idempotencyKey: String) async throws -> HubTask {
        try await decode(HubTask.self, from: send(.post, "/api/tasks", body: json(draft), key: idempotencyKey))
    }

    @discardableResult
    public func patchTask(uid: String, _ patch: HubTaskPatch, idempotencyKey: String) async throws -> HubTask {
        try await decode(HubTask.self, from: send(.patch, "/api/tasks/\(HubRequest.segment(uid))", body: json(patch), key: idempotencyKey))
    }

    /// Leaves the task checked or unchecked as asked, and is safe to run again.
    ///
    /// Old servers only have `PATCH /toggle`, which flips. Newer ones also take
    /// `checked` on `PATCH /{uid}`; older ones ignore that field and return the task as it
    /// was. So: ask for the state, read what came back, and flip only if it still differs.
    /// Running twice therefore ends in the same state against either server.
    @discardableResult
    public func setChecked(uid: String, _ checked: Bool, idempotencyKey: String) async throws -> HubTask {
        struct Body: Encodable { var checked: Bool }
        let path = "/api/tasks/\(HubRequest.segment(uid))"
        let patched = try await decode(HubTask.self, from: send(.patch, path, body: json(Body(checked: checked)), key: idempotencyKey))
        if patched.checked == checked { return patched }
        // A separate key: a server that dedupes by key must not answer this flip with the
        // cached answer of the patch above.
        return try await decode(HubTask.self, from: send(.patch, path + "/toggle", key: idempotencyKey + ":toggle"))
    }

    /// Pinning is absolute state on the server, so repeating it is harmless.
    public func setPinned(articleID: String, _ pinned: Bool, idempotencyKey: String) async throws {
        _ = try await send(pinned ? .post : .delete, "/api/articles/\(HubRequest.segment(articleID))/pin", key: idempotencyKey)
    }

    // MARK: Plumbing

    func get<T: Decodable>(_ type: T.Type, _ path: String, query: [String: String] = [:], timeout: TimeInterval = 15) async throws -> T {
        try await decode(type, from: send(.get, path, query: query, timeout: timeout))
    }

    /// A write that succeeded needs no particular answer back, so the answer is read
    /// loosely. But 2xx that is not even a JSON object is not Mastisk (a captive portal's
    /// page, say), and must not count as delivered.
    private func acceptedObject<T: Decodable>(_ type: T.Type, _ method: HubRequest.Method, _ path: String,
                                              body: some Encodable, key: String, timeout: TimeInterval = 15) async throws -> T {
        let response = try await send(method, path, body: json(body), key: key, timeout: timeout)
        guard (try? JSONSerialization.jsonObject(with: response.body)) is [String: Any] else {
            throw HubError.badResponse("\(path) did not answer with a JSON object")
        }
        return try decode(type, from: response)
    }

    func json(_ value: some Encodable) throws -> Data { try JSONEncoder().encode(value) }

    func send(_ method: HubRequest.Method, _ path: String, query: [String: String] = [:], body: Data? = nil,
                      key: String? = nil, timeout: TimeInterval = 15) async throws -> HubResponse {
        var headers: [String: String] = [:]
        if let key { headers[HubRequest.idempotencyHeader] = key }
        let request = HubRequest(method, path, query: query, body: body, headers: headers, timeout: timeout)
        let response = try await transport.send(request)
        guard response.isSuccess else {
            throw HubError.http(status: response.status, message: Self.message(in: response.body, status: response.status))
        }
        return response
    }

    func decode<T: Decodable>(_ type: T.Type, from response: HubResponse) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: response.body)
        } catch {
            throw HubError.badResponse("could not read \(T.self): \(Self.reason(error))")
        }
    }

    /// FastAPI errors are `{"detail": "text"}`, or for a rejected body a list of `{"msg": ...}`.
    static func message(in body: Data, status: Int) -> String {
        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let text = json["detail"] as? String, !text.isEmpty { return text }
            if let items = json["detail"] as? [[String: Any]] {
                let texts = items.compactMap { $0["msg"] as? String }
                if !texts.isEmpty { return texts.joined(separator: "; ") }
            }
        }
        return HTTPURLResponse.localizedString(forStatusCode: status)
    }

    private static func reason(_ error: Error) -> String {
        guard let error = error as? DecodingError else { return "\(error)" }
        switch error {
        case .keyNotFound(let key, _): return "missing \(key.stringValue)"
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            return (context.codingPath.map(\.stringValue) + [context.debugDescription]).joined(separator: ": ")
        @unknown default: return "\(error)"
        }
    }
}
