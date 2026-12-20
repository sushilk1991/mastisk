import Foundation
import Testing
@testable import CoreaderKit

@Suite struct HubPersonalTests {
    @Test func projectWithMilestonesAndTime() async throws {
        let detail = try await HubAPITests.api("/api/projects/kitchen", .json("""
            {"slug": "kitchen", "name": "Kitchen", "type": "project", "domain": "home", "status": "active", "due": "2027-02-14", "open_task_count": 2,
             "milestones": [{"position": 1, "text": "Pick supplier", "done": true}, {"position": 2, "text": "Order", "done": false}],
             "milestone_progress": {"done": 1, "total": 2, "percent": 50},
             "time_entries": [{"position": 1, "date": "2026-12-18", "hours": 2.5, "text": "Measured"}],
             "time_totals": {"total_hours": 2.5, "last_30_days_hours": 2.5}}
            """)).0.project(slug: "kitchen")
        #expect(detail.project.name == "Kitchen" && detail.project.openTaskCount == 2)
        #expect(detail.milestones.map(\.done) == [true, false] && detail.milestonesDone == 1)
        #expect(detail.timeEntries.first?.hours == 2.5 && detail.totalHours == 2.5)
        // The cache stores what it decoded: it must read back the same.
        let again = try JSONDecoder().decode(HubProjectDetail.self, from: JSONEncoder().encode(detail))
        #expect(again == detail)
    }

    @Test func milestoneIsTickedWithTheTextThePersonSaw() async throws {
        let (api, server) = HubAPITests.api(.patch, "/api/projects/a%2Fb/milestones/2", .json("{}"))
        try await api.setMilestone(project: "a/b", position: 2, done: true, expectedText: "Order")
        let sent = try #require(server.requests(.patch, "/api/projects/a%2Fb/milestones/2").first)
        let body = String(decoding: sent.body ?? Data(), as: UTF8.self)
        #expect(body.contains("\"done\":true") && body.contains("\"expected_text\":\"Order\""))
    }

    @Test func routinesComeMorningFirstWithStreaks() async throws {
        let routines = try await HubAPITests.api("/api/routines", .json("""
            {"anytime": [{"slug": "plants", "name": "Plants", "time_of_day": "anytime", "completed_today": false,
                          "streak": {"current": 0, "longest": 4, "rate_30d": 0.1, "fixed": {"days_done": 3, "target_days": 21, "remaining": 18}}}],
             "morning": [{"slug": "pages", "name": "Pages", "time_of_day": "morning", "completed_today": true,
                          "streak": {"current": 5, "longest": 9, "rate_30d": 0.5}}],
             "afternoon": [], "evening": []}
            """)).0.routines()
        #expect(routines.map(\.slug) == ["pages", "plants"])
        #expect(routines[0].completedToday && routines[0].streak.current == 5 && routines[0].streak.targetDays == nil)
        #expect(routines[1].streak.daysDone == 3 && routines[1].streak.targetDays == 21)
        let again = try JSONDecoder().decode([HubRoutine].self, from: JSONEncoder().encode(routines))
        #expect(again == routines)
    }

    @Test func routineToggleAndDays() async throws {
        let (api, server) = HubAPITests.api(.post, "/api/routines/pages/toggle", .json(#"{"slug": "pages", "name": "Pages", "completed_today": true}"#))
        let row = try await api.toggleRoutine(slug: "pages")
        #expect(row.completedToday && row.streak.current == 0 && row.timeOfDay == "anytime")
        #expect(server.requests(.post, "/api/routines/pages/toggle").count == 1)
        let days = try await HubAPITests.api("/api/routines/pages/progress", .json(#"{"slug": "pages", "completion_dates": ["2026-12-19", "2026-12-20"]}"#)).0.routineDays(slug: "pages")
        #expect(days == ["2026-12-19", "2026-12-20"])
    }

    @Test func peopleWithMixedFactsAndInteractions() async throws {
        let detail = try await HubAPITests.api("/api/people/maya", .json("""
            {"slug": "maya", "name": "Maya", "birthday": "1990-12-28", "follow_up_at": "2026-12-19T09:00:00+05:30", "birthday_soon": true,
             "facts": {"works at": "Northwind", "kids": 2, "remote": true, "empty": ""}, "body": "Met at the offsite.",
             "interactions": [{"ts": "2026-12-20 16:05", "text": "Coffee."}]}
            """)).0.person(slug: "maya")
        #expect(detail.person.birthdaySoon && detail.person.followUpAt != nil)
        #expect(detail.person.facts.map(\.key) == ["kids", "remote", "works at"])
        #expect(detail.person.facts.map(\.value) == ["2", "yes", "Northwind"])
        #expect(detail.interactions.first?.text == "Coffee.")
        #expect(detail.person.isFollowUpDue(now: Date(timeIntervalSince1970: 1_797_739_200)))
        #expect(!detail.person.isFollowUpDue(now: Date(timeIntervalSince1970: 1_700_000_000)))
        let again = try JSONDecoder().decode(HubPersonDetail.self, from: JSONEncoder().encode(detail))
        #expect(again == detail)
        let list = try await HubAPITests.api("/api/people", .json(#"[{"slug": "x", "name": "X", "facts": null}]"#)).0.people()
        #expect(list.first?.facts.isEmpty == true)
    }

    @Test func interactionIsAppended() async throws {
        let (api, server) = HubAPITests.api(.post, "/api/people/maya/interactions", .json("{}"))
        try await api.addInteraction(person: "maya", text: "Lunch")
        let sent = try #require(server.requests(.post, "/api/people/maya/interactions").first)
        let body = String(decoding: sent.body ?? Data(), as: UTF8.self)
        #expect(body.contains("\"text\":\"Lunch\""))
    }

    @Test func inventoryTotalsAndItems() async throws {
        let list = try await HubAPITests.api("/api/inventory", .json("""
            {"items": [{"id": "a", "name": "Chair", "value": 850.0, "status": "owned", "location": "Office"}, {"id": "b", "name": "Vac", "value": null, "status": "sold"}],
             "total_value": 850.0}
            """)).0.inventory()
        #expect(list.totalValue == 850 && list.items.map(\.status) == ["owned", "sold"] && list.items[1].value == nil)
        let detail = try await HubAPITests.api("/api/inventory/a", .json(#"{"id": "a", "name": "Chair", "status": "owned", "body": "Size B.\n"}"#)).0.inventoryItem(id: "a")
        #expect(detail.item.name == "Chair" && detail.notes == "Size B.\n")
    }

    @Test func contentPipelineAndMove() async throws {
        let items = try await HubAPITests.api("/api/content", .json("""
            {"items": [{"slug": "a", "title": "A", "kind": "video", "status": "idea", "needs_triage": true}, {"slug": "b", "title": "B", "kind": "article", "status": "published", "publish_date": "2026-12-10"}],
             "kanban": {}}
            """)).0.contentItems()
        #expect(items.map(\.status) == ["idea", "published"] && items[0].needsTriage && items[1].publishDate == "2026-12-10")
        #expect(HubContentItem.stages == ["idea", "outline", "editing", "waiting", "published", "done"])
        let (api, server) = HubAPITests.api(.patch, "/api/content/a", .json("{}"))
        try await api.moveContent(slug: "a", to: "outline")
        let sent = try #require(server.requests(.patch, "/api/content/a").first)
        let body = String(decoding: sent.body ?? Data(), as: UTF8.self)
        #expect(body.contains("\"status\":\"outline\""))
    }

    @Test func quotesSearchAndFilterByBook() async throws {
        let quotes = try await HubAPITests.api("/api/quotes", .json("""
            [{"id": "1", "text": "We are what we repeatedly do.", "source_type": "book", "source_ref": "The Story of Philosophy", "tags": ["habits"]},
             {"id": "2", "text": "Attention is generosity.", "source_type": "book", "source_ref": "Gravity and Grace", "tags": ["attention"]},
             {"id": "3", "text": "Make it work.", "source_type": "conversation", "source_ref": "Kent Beck"}]
            """)).0.quotes()
        #expect(quotes[2].tags.isEmpty)
        #expect(HubQuoteFilter.apply(quotes, search: "", sourceType: nil, source: nil).count == 3)
        #expect(HubQuoteFilter.apply(quotes, search: "ATTENTION", sourceType: nil, source: nil).map(\.id) == ["2"])
        #expect(HubQuoteFilter.apply(quotes, search: "story habits", sourceType: nil, source: nil).map(\.id) == ["1"])
        #expect(HubQuoteFilter.apply(quotes, search: "", sourceType: "book", source: "Gravity and Grace").map(\.id) == ["2"])
        #expect(HubQuoteFilter.apply(quotes, search: "work", sourceType: "book", source: nil).isEmpty)
        #expect(HubQuoteFilter.sources(quotes, sourceType: "book").map(\.name) == ["Gravity and Grace", "The Story of Philosophy"])
    }

    @Test func calendarIsHiddenUntilConnected() async throws {
        let unconfigured = try await HubAPITests.api("/api/calendar/today", .json("""
            {"date": "2026-12-20", "status": {"status": "unconfigured", "last_synced_at": null, "error": null, "credentials_configured": false}, "events": []}
            """)).0.calendarToday(day: "2026-12-20")
        #expect(unconfigured.panel == .hidden)
        let notSynced = try await HubAPITests.api("/api/calendar/today", .json(#"{"date": "d", "status": {"status": "not_synced"}, "events": []}"#)).0.calendarToday(day: "d")
        #expect(notSynced.panel == .hidden)
    }

    @Test func calendarShowsEventsWhenConnected() async throws {
        let (api, server) = HubAPITests.api("/api/calendar/today", .json("""
            {"date": "2026-12-20", "status": {"status": "connected", "error": null},
             "events": [{"id": "e1", "calendar_id": "c", "summary": "Standup", "start": "2026-12-20T09:30:00+05:30", "end": "2026-12-20T09:45:00+05:30",
                         "all_day": false, "location": "Zoom", "attendees": [], "prep": {"brief": "Ask about the launch.", "note_path": null}},
                        {"id": "e2", "calendar_id": "c", "summary": "Anniversary", "start": "2026-12-20", "end": "2026-12-21", "all_day": true, "prep": null}]}
            """))
        let today = try await api.calendarToday(day: "2026-12-20")
        #expect(server.requests(.get, "/api/calendar/today").first?.query["date"] == "2026-12-20")
        guard case .events(let events) = today.panel else { Issue.record("expected events"); return }
        #expect(events.map(\.summary) == ["Standup", "Anniversary"])
        #expect(events[0].prep == "Ask about the launch." && events[1].prep == nil && events[1].allDay)
        #expect(events[0].startDate == Date(timeIntervalSince1970: 1_797_739_200) && events[1].startDate == nil)
        let again = try JSONDecoder().decode(HubCalendarToday.self, from: JSONEncoder().encode(today))
        #expect(again == today)
    }

    @Test func calendarSaysWhenGoogleAccessIsGone() async throws {
        let today = try await HubAPITests.api("/api/calendar/today", .json(#"{"date": "d", "status": {"status": "disconnected", "error": "Token expired"}, "events": []}"#)).0.calendarToday(day: "d")
        #expect(today.panel == .disconnected("Token expired"))
    }
}
