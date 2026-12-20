import Foundation
import Testing
@testable import CoreaderKit

@Suite struct HubThinkingTests {
    @Test func slippingFocusAndSnooze() async throws {
        let (api, server) = HubAPITests.api(.post, "/api/slipping/task/abc%2F1/snooze", .json(#"{"ok": true}"#))
        let item = HubSlipping.sample(entityType: "task", entityID: "abc/1")
        try await api.snooze(item)
        let sent = try #require(server.requests(.post, "/api/slipping/task/abc%2F1/snooze").first)
        #expect(String(decoding: sent.body ?? Data(), as: UTF8.self).contains("\"days\":7"))

        let slipping = try await HubAPITests.api("/api/slipping", .json("""
            [{"entity_type": "task", "entity_id": "x", "title": "Build it", "subtitle": "open task", "domain": null, "stale_since": "2026-07-26", "slipping_muted": true}]
            """)).0.slipping()
        #expect(slipping.first?.isMuted == true && slipping.first?.staleSince == "2026-07-26")
    }

    @Test func resurfaceIsNilOn204() async throws {
        let none = try await HubAPITests.api("/api/resurface/2026-12-20", HubResponse(status: 204)).0.resurface(day: "2026-12-20")
        #expect(none == nil)
        let some = try await HubAPITests.api("/api/resurface/2026-12-20", .json(#"{"kind": "note", "id": 3, "title": "T", "excerpt": "E", "link": "/notes/3"}"#)).0.resurface(day: "2026-12-20")
        #expect(some?.title == "T" && some?.link == "/notes/3")
    }

    @Test func journalOpenQuestionsAndLearning() async throws {
        let days = try await HubAPITests.api("/api/journal", .json("""
            [{"date": "2026-06-24", "mood": 3, "energy": 2, "log_count": 1, "has_reflections": false}, {"date": "2026-06-12", "mood": null}]
            """)).0.journal()
        #expect(days.map(\.date) == ["2026-06-24", "2026-06-12"] && days[0].mood == 3 && days[1].logCount == 0)

        let page = try await HubAPITests.api("/api/open-questions", .json("""
            {"questions": [{"article_id": "a", "article_title": "A", "article_kind": "Source", "heading": "Open questions", "body": "<p>How?</p>"}], "total": 17330, "articles": 400}
            """)).0.openQuestions()
        #expect(page.questions.count == 1 && page.total == 17330)

        let detail = try await HubAPITests.api("/api/learning/goals/1", .json("""
            {"id": 1, "topic": "Agents", "status": "active", "total_concepts": 2, "taught_concepts": 1, "mastered_concepts": 0, "due_reviews": 1,
             "syllabus": [{"id": 1, "title": "Loop", "status": "taught", "tier": 1}, {"id": 2, "title": "Tools", "status": "pending"}]}
            """)).0.learningGoal(id: 1)
        #expect(detail.goal.topic == "Agents" && detail.syllabus.map(\.status) == ["taught", "pending"])
    }

    @Test func digestOfADayAndItsCalendar() async throws {
        let (api, server) = HubAPITests.api("/api/digest", .json(HubJSON.digest))
        _ = try await api.digest(date: "2026-12-15")
        #expect(server.requests(.get, "/api/digest").first?.query["date"] == "2026-12-15")
        let days = try await HubAPITests.api("/api/digest/calendar", .json(#"{"active_dates": ["2026-12-01", "2026-12-02"]}"#)).0.digestDays(year: 2026, month: 12)
        #expect(days == ["2026-12-01", "2026-12-02"])
    }

    @Test func htmlAndSearchMarkersBecomePlainText() {
        #expect(HubText.plain(html: "<p>How often &amp; why?</p><p>Second</p>") == "How often & why?\n\nSecond")
        let runs = HubText.runs(marked: "see <em>the \u{2}attention\u{3} heads")
        #expect(runs.map(\.text) == ["see the ", "attention", " heads"] && runs.map(\.isMatch) == [false, true, false])
        #expect(HubText.duration(seconds: 8651) == "2h 24m" && HubText.duration(seconds: 100) == "2 min" && HubText.duration(seconds: nil) == nil)
    }
}

private extension HubSlipping {
    static func sample(entityType: String, entityID: String) -> HubSlipping {
        try! JSONDecoder().decode(HubSlipping.self, from: Data(#"{"entity_type": "\#(entityType)", "entity_id": "\#(entityID)", "title": "t"}"#.utf8))
    }
}
