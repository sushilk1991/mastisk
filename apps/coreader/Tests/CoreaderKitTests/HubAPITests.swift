import Foundation
import Testing
@testable import CoreaderKit

@Suite struct HubAPITests {
    /// A fake that answers one canned reply for the one route a test cares about.
    static func api(_ path: String, _ reply: HubResponse) -> (MastiskAPI, FakeMastisk) { api(.get, path, reply) }

    static func api(_ method: HubRequest.Method, _ path: String, _ reply: HubResponse) -> (MastiskAPI, FakeMastisk) {
        let server = FakeMastisk()
        server.mutate { $0.canned["\(method.rawValue) \(path)"] = reply }
        return (MastiskAPI(transport: server), server)
    }

    // MARK: Decoding realistic payloads

    @Test func healthDigestAndArticles() async throws {
        let (api, _) = Self.api("/api/health", .json(HubJSON.health))
        let health = try await api.health()
        #expect(health.ok && health.publicURL == "https://mini.example.ts.net:8443")
        #expect(health.instanceID == "0123456789abcdef0123456789abcdef")

        let digest = try await Self.api("/api/digest", .json(HubJSON.digest)).0.digest()
        #expect(digest.isoDate == "2026-12-15" && digest.prevDate == "2026-12-14" && digest.nextDate == nil)
        #expect(digest.counters.map(\.value) == [4, 7])
        #expect(digest.threads.first?.articleID == "agent-skill-composition")
        #expect(digest.threads.first?.links == ["Prompt caching", "Tool use"])
        #expect(digest.threads.first?.scores?.final == 0.76 && digest.threads.first?.feedback == "yes")
        #expect(digest.queue == ["Podcast: evals at scale"])

        let articles = try await Self.api("/api/articles", .json(HubJSON.articleList)).0.articles()
        #expect(articles.map(\.id) == ["agent-skill-composition"])
        #expect(articles.first?.readingMinutes == 4 && articles.first?.heroImageURL == nil)

        let article = try await Self.api("/api/articles/agent-skill-composition", .json(HubJSON.article)).0.article(id: "agent-skill-composition")
        #expect(article.bodyMarkdown.hasPrefix("# Skills") && article.readingTime == "4 min")
        #expect(article.sections.first?.h == "Overview" && article.related.first?.label == "Tool use")
        #expect(article.sourceList.first?.url == "https://example.com/p")
        #expect(article.backlinks.map(\.id) == ["x"] && article.backlinks.first?.title == "X")
    }

    @Test func appleBooksListAndImport() async throws {
        let reply = try await Self.api("/api/library/apple-books", .json("""
            {"books": [{"id": "A1", "title": "Moby-Dick", "author": "Herman Melville", "format": "epub", "size": 4200, "imported": false, "downloaded": false, "bookId": null},
                       {"id": "A2", "title": "A Paper", "author": "", "format": "pdf", "size": null, "imported": true, "bookId": "b2"}], "mac": "Studio Mac"}
            """)).0.appleBooks()
        #expect(reply.mac == "Studio Mac")
        let list = reply.books
        #expect(list.map(\.id) == ["A1", "A2"] && list[0].size == 4200 && list[1].size == nil)
        #expect(list.map(\.imported) == [false, true] && list[1].bookId == "b2")
        #expect(list.map(\.downloaded) == [false, true], "a server that does not say counts the book as downloaded")

        let (api, server) = Self.api(.post, "/api/library/apple-books/import", .json("""
            {"results": [{"id": "A1", "title": "Moby-Dick", "status": "imported", "bookId": "b1", "slug": "moby-dick"},
                         {"id": "A3", "status": "failed", "error": "copy-protected"}]}
            """))
        let results = try await api.importAppleBooks(ids: ["A1", "A3"])
        #expect(results.map(\.succeeded) == [true, false] && results[1].error == "copy-protected" && results[1].title == nil)
        let sent = try #require(server.requests(.post, "/api/library/apple-books/import").first)
        #expect(String(decoding: sent.body ?? Data(), as: UTF8.self).contains("\"ids\":[\"A1\",\"A3\"]"))

        let unavailable = Self.api("/api/library/apple-books", .json(503, #"{"detail": "Apple Books has no library on this Mac."}"#)).0
        await #expect(throws: HubError.http(status: 503, message: "Apple Books has no library on this Mac.")) { try await unavailable.appleBooks() }
    }

    @Test func tweetThreadDraftsAreReadAndStarted() async throws {
        let json = #"{"id": 4, "title": "Caching", "angle": null, "theme": "Prompt caching", "status": "done", "thread": ["One.", "Two."], "sources": [{"title": "A post", "url": "https://example.com/p"}], "error": null, "created_at": "2026-12-20T10:00:00"}"#
        let thread = try await Self.api("/api/tweet-threads/4", .json(json)).0.tweetThread(id: 4)
        #expect(thread.posts == ["One.", "Two."] && thread.status == .done && !thread.isWorking && thread.allText == "One.\n\nTwo.")
        #expect(thread.sources.first?.url == "https://example.com/p")
        let (api, server) = Self.api(.post, "/api/tweet-threads", .json(202, #"{"id": 9, "status": "pending"}"#))
        let id = try await api.createTweetThread(theme: "Prompt caching")
        #expect(id == 9)
        let sent = try #require(server.requests.last)
        let data = try #require(sent.body)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["theme"] as? String == "Prompt caching" && body["use_browser_context"] as? Bool == false)
    }

    @Test func searchNotesTasksAndTheRest() async throws {
        let results = try await Self.api("/api/search", .json(HubJSON.search)).0.search("skill")
        #expect(results.map(\.id) == ["article:agent-skill-composition", "note:12"])
        #expect(results[0].snippet == "\u{2}skill\u{3} composition" && results[1].linkTarget == "/notes/12")

        let notes = try await Self.api("/api/notes", .json(HubJSON.notes)).0.notes()
        #expect(notes.map(\.id) == [12, 11])
        #expect(notes[0].summary == nil && notes[1].tags == ["caching"] && notes[1].classification == "idea")
        // Both timestamp styles the server produces parse; the zone-less one is UTC.
        #expect(notes[0].createdDate == date("2026-12-15T09:30:00Z"))
        #expect(notes[1].createdDate == date("2026-12-15T08:15:00+05:30"))

        let detail = try await Self.api("/api/notes/11", .json(HubJSON.noteDetail)).0.note(id: 11)
        #expect(detail.body == "Cache the digest." && detail.relatedArticles.first?.articleID == "agent-skill-composition")

        let tasks = try await Self.api("/api/tasks", .json("[\(HubJSON.task()), \(HubJSON.task(uid: "t-2", text: "Pay rent", checked: true, due: nil))]")).0.tasks()
        #expect(tasks.map(\.uid) == ["t-1a2b", "t-2"])
        #expect(tasks[0].due == "2026-12-16" && tasks[0].tags == ["billing"] && tasks[0].priority == "high")
        #expect(tasks[1].checked && tasks[1].status == "done" && tasks[1].due == nil)

        let answer = try await Self.api(.post, "/api/ask", .json(HubJSON.ask)).0.ask("How do skills compose?")
        #expect(answer.answer.hasPrefix("Skills compose") && answer.sources.first?.id == "agent-skill-composition")
        #expect(answer.conversationID == "c0ffee")

        let day = try await Self.api("/api/journal/2026-12-15", .json(HubJSON.journalDay)).0.journalDay("2026-12-15")
        #expect(day.mood == 4 && day.energy == nil && day.sections["Log"] == "- 09:00 coffee" && day.tasks.count == 1)
    }

    @Test func captureResultIdIsANoteNumberOrATaskUid() async throws {
        let asNumber = try await Self.api(.post, "/api/quick-capture", .json(201, #"{"id": 31, "type": "note", "destination": "inbox/x.md", "needs_triage": false}"#))
            .0.quickCapture(text: "x", ts: nil, idempotencyKey: "k")
        #expect(asNumber.id == "31" && asNumber.type == "note")
        let asText = try await Self.api(.post, "/api/quick-capture", .json(201, #"{"id": "t-9", "type": "task"}"#))
            .0.quickCapture(text: "x", ts: nil, idempotencyKey: "k")
        #expect(asText.id == "t-9" && asText.needsTriage == nil)
    }

    // MARK: Tolerance

    @Test func unknownKeysAreIgnoredAndOptionalKeysMayBeMissing() async throws {
        let task = try await Self.api("/api/tasks", .json(#"[{"uid": "u", "text": "t", "checked": false, "brand_new_field": {"a": 1}}]"#)).0.tasks()
        #expect(task.first?.status == nil && task.first?.tags == [] && task.first?.needsTriage == false)

        let digest = try await Self.api("/api/digest", .json(#"{"iso_date": "2026-12-15", "future": [1, 2]}"#)).0.digest()
        #expect(digest.threads.isEmpty && digest.counters.isEmpty && digest.summary == nil)

        let note = try await Self.api("/api/notes/1", .json(#"{"id": 1}"#)).0.note(id: 1)
        #expect(note.tags == [] && note.relatedArticles == [] && note.body == nil)

        let article = try await Self.api("/api/articles/a", .json(#"{"id": "a", "kind": "Concept", "title": "A"}"#)).0.article(id: "a")
        #expect(article.bodyMarkdown == "" && article.sections.isEmpty)

        let answer = try await Self.api(.post, "/api/ask", .json(#"{"answer": "Hi"}"#)).0.ask("Hello")
        #expect(answer.sources.isEmpty && answer.conversationID == nil)

        // A write that succeeded needs nothing in particular back.
        _ = try await Self.api(.post, "/api/notes", .json(201, "{}")).0.createNote(text: "x", idempotencyKey: "k")
    }

    @Test func missingRequiredFieldFailsOnlyThatCall() async throws {
        let server = FakeMastisk()
        server.mutate {
            $0.canned["GET /api/tasks"] = .json(#"[{"uid": "u", "text": "no checked field"}]"#)
        }
        let api = MastiskAPI(transport: server)
        await #expect {
            try await api.tasks()
        } throws: { error in
            guard case HubError.badResponse(let why)? = error as? HubError else { return false }
            return why.contains("checked")
        }
        // The next call is unaffected.
        #expect(try await api.digest().isoDate == "2026-12-15")
    }

    @Test func aPageThatIsNotJSONIsABadResponseNotACrash() async {
        let (api, _) = Self.api("/api/notes", .json("<html>Sign in to Wi-Fi</html>"))
        await #expect(throws: HubError.self) { try await api.notes() }
    }

    @Test func aCaptivePortalAnsweringAWriteIsNotDelivery() async {
        let (api, _) = Self.api(.post, "/api/notes", .json("<html>Sign in</html>"))
        await #expect { try await api.createNote(text: "x", idempotencyKey: "k") } throws: { error in
            if case HubError.badResponse? = error as? HubError { return true }
            return false
        }
    }

    // MARK: Requests

    @Test func requestsCarryTheRightPathsQueriesAndBodies() async throws {
        let server = FakeMastisk()
        let api = MastiskAPI(transport: server)
        _ = try? await api.search("c++ & más", limit: 5)
        _ = try await api.notes(limit: 10, before: 40, classification: "idea")
        _ = try await api.tasks(status: "open", project: "p", dueBefore: "2026-12-20")
        _ = try? await api.article(id: "a/b c")
        let requests = server.requests

        let search = try #require(requests.first)
        #expect(search.query == ["q_param": "c++ & más", "limit": "5"])
        // `+` must be escaped or the server reads it as a space.
        let url = try #require(search.url(relativeTo: URL(string: "https://mini.example.ts.net:8443/")!))
        #expect(url.absoluteString == "https://mini.example.ts.net:8443/api/search?limit=5&q_param=c%2B%2B%20%26%20m%C3%A1s")
        #expect(requests[1].query == ["limit": "10", "before": "40", "classification": "idea"])
        #expect(requests[2].query == ["status": "open", "project": "p", "due_before": "2026-12-20"])
        #expect(requests[3].path == "/api/articles/a%2Fb%20c")
        #expect(requests.allSatisfy { $0.idempotencyKey == nil })
    }

    @Test func anArticleEditNamesTheMarkdownItWasMadeFrom() async throws {
        let server = FakeMastisk()
        _ = try? await MastiskAPI(transport: server).updateArticle(id: "a", title: "T", bodyMarkdown: "new", baseUpdatedAt: "2026-12-15 10:00:00", baseBodyMarkdown: "abc")
        let sent = try #require(server.requests(.patch, "/api/articles/a").first)
        let data = try #require(sent.body)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["base_body_sha256"] as? String == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(body["body_md"] as? String == "new" && body["base_updated_at"] as? String == "2026-12-15 10:00:00")
    }

    @Test func everyWriteCarriesItsIdempotencyKeyAndTheRightBody() async throws {
        let server = FakeMastisk()
        let api = MastiskAPI(transport: server)
        try await api.createNote(text: "hello", idempotencyKey: "k1")
        try await api.quickCapture(text: "call mum tomorrow", ts: "2026-12-15T10:00:00+05:30", idempotencyKey: "k2")
        try await api.createTask(HubTaskDraft(text: "Pay rent", due: "2026-12-20", tags: ["home"]), idempotencyKey: "k3")
        try await api.patchTask(uid: "t-1a2b", HubTaskPatch(due: .clear, priority: .set("low")), idempotencyKey: "k4")
        try await api.deleteNote(id: 12, idempotencyKey: "k5")
        try await api.setPinned(articleID: "a", true, idempotencyKey: "k6")
        try await api.setPinned(articleID: "a", false, idempotencyKey: "k7")

        func body(_ request: HubRequest) throws -> [String: Any] {
            let data = try #require(request.body)
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let sent = server.requests
        #expect(sent.map(\.idempotencyKey) == ["k1", "k2", "k3", "k4", "k5", "k6", "k7"])
        #expect(sent.map { "\($0.method.rawValue) \($0.path)" } == [
            "POST /api/notes", "POST /api/quick-capture", "POST /api/tasks", "PATCH /api/tasks/t-1a2b",
            "DELETE /api/notes/12", "POST /api/articles/a/pin", "DELETE /api/articles/a/pin",
        ])
        #expect(try body(sent[0]) as NSDictionary == ["text": "hello", "source": "pwa"])
        #expect(try body(sent[1]) as NSDictionary == ["text": "call mum tomorrow", "ts": "2026-12-15T10:00:00+05:30"])
        let task = try body(sent[2])
        #expect(task["text"] as? String == "Pay rent" && task["due"] as? String == "2026-12-20" && task["project"] == nil)
        // Clearing a date sends null; a field left alone is not sent at all (the server tells them apart).
        let patch = try body(sent[3])
        #expect(patch["due"] is NSNull && patch["priority"] as? String == "low" && patch["scheduled"] == nil)
    }

    @Test func aTaskPatchRoundTripsThroughItsFileFormat() throws {
        let patch = HubTaskPatch(due: .clear, recurrence: .set("every week"), stalenessDays: .set(7))
        let again = try JSONDecoder().decode(HubTaskPatch.self, from: JSONEncoder().encode(patch))
        #expect(again == patch && !again.isEmpty && HubTaskPatch().isEmpty)
    }

    // MARK: Errors

    @Test func serverErrorsKeepTheirMessage() async {
        let (api, _) = Self.api(.post, "/api/notes", .json(422, #"{"detail": [{"loc": ["body", "text"], "msg": "Value error, text must be non-blank"}]}"#))
        await #expect(throws: HubError.http(status: 422, message: "Value error, text must be non-blank")) {
            try await api.createNote(text: " ", idempotencyKey: "k")
        }
        let (down, _) = Self.api("/api/digest", .json(503, "upstream"))
        await #expect(throws: HubError.http(status: 503, message: "service unavailable")) { try await down.digest() }
        let (gone, _) = Self.api("/api/digest", .json(404, #"{"detail": "Not Found"}"#))
        await #expect(throws: HubError.http(status: 404, message: "Not Found")) { try await gone.digest() }
    }

    @Test func unreachableIsNotAnHTTPStatus() async {
        let server = FakeMastisk()
        server.setOffline(true)
        await #expect(throws: HubError.unreachable("offline")) { try await MastiskAPI(transport: server).digest() }
    }

    // MARK: setChecked

    /// Against the deployed server (ignores `checked`) and a newer one (honours it), asking
    /// twice must leave the task as asked and flip it at most once.
    @Test(arguments: [(false, true), (false, false), (true, true), (true, false)])
    func setCheckedIsReplaySafe(supportsCheckedPatch: Bool, initiallyChecked: Bool) async throws {
        let server = FakeMastisk(supportsCheckedPatch: supportsCheckedPatch)
        server.mutate { $0.tasks[0].checked = initiallyChecked }
        let api = MastiskAPI(transport: server)

        for desired in [!initiallyChecked, !initiallyChecked] {
            let task = try await api.setChecked(uid: "t-1a2b", desired, idempotencyKey: "op-1")
            #expect(task.checked == desired)
            #expect(server.read { $0.tasks[0].checked } == desired)
        }
        // Old server: one flip, on the first run only. New server: never needs one.
        #expect(server.read(\.toggles) == (supportsCheckedPatch ? 0 : 1))

        // And back again, to prove both directions.
        let back = try await api.setChecked(uid: "t-1a2b", initiallyChecked, idempotencyKey: "op-2")
        #expect(back.checked == initiallyChecked)
        // The toggle is never sent under the key of the patch before it.
        let keys = server.requests(.patch, "/api/tasks/t-1a2b/toggle").compactMap(\.idempotencyKey)
        #expect(keys.allSatisfy { $0.hasSuffix(":toggle") })
    }

    @Test func setCheckedOnAMissingTaskIsA404() async {
        let api = MastiskAPI(transport: FakeMastisk())
        await #expect(throws: HubError.http(status: 404, message: "task not found")) {
            try await api.setChecked(uid: "nope", true, idempotencyKey: "k")
        }
    }
}
