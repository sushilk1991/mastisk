import Foundation
import Testing
@testable import CoreaderKit

@MainActor
@Suite("Ask threads about a note, a book, an article or a digest")
struct AskScopeTests {
    nonisolated static let book = #"{"kind": "book", "id": "deep-work", "label": "Deep Work"}"#
    nonisolated static let list = """
    {"conversations": [
      {"id": "c-plain", "title": "Plain", "mode": "wiki", "updated_at": "2026-12-19 09:00:00", "message_count": 2, "preview": "p", "scope": null},
      {"id": "c-book", "title": "What did I mark?", "mode": "research", "updated_at": "2026-12-18 09:00:00", "message_count": 4, "preview": "Clarity", "scope": \(book)},
      {"id": "c-odd", "title": "Odd", "mode": "wiki", "updated_at": "2026-12-17 09:00:00", "message_count": 2, "scope": {"kind": "podcast", "id": "x", "label": "x"}}]}
    """
    nonisolated static let thread = """
    {"id": "c-book", "title": "What did I mark?", "mode": "research", "scope": \(book), "messages": [
      {"id": 1, "role": "user", "content": "What did I mark?"},
      {"id": 2, "role": "assistant", "content": "Clarity. [S1]", "response": {"answer": "Clarity. [S1]", "sources": []}}]}
    """
    static let deepWork = HubAskScope(kind: .book, id: "deep-work", label: "Deep Work")

    static func session() -> (AskSession, FakeMastisk) {
        let server = FakeMastisk()
        server.mutate {
            $0.canned["GET /api/ask/conversations"] = .json(list)
            $0.canned["GET /api/ask/conversations/c-book"] = .json(thread)
            $0.canned["POST /api/ask"] = .json(HubJSON.ask)
            $0.canned["DELETE /api/ask/conversations/c-plain"] = .json(#"{"ok": true}"#)
        }
        return (AskSession(api: MastiskAPI(transport: server)), server)
    }

    func sent(_ server: FakeMastisk) throws -> [String: Any] {
        let body = try #require(server.requests(.post, "/api/ask").last?.body)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    @Test func theListCarriesScopesAndAnUnknownKindIsNoScope() async {
        let (session, _) = Self.session()
        await session.refresh()
        #expect(session.conversations.map(\.scope) == [nil, Self.deepWork, nil])
        #expect(session.recent.map(\.id) == ["c-plain", "c-odd"])      // the Mac's picker stays wiki-only
    }

    @Test func aScopeIsSentAsTheFieldTheServerExpects() async throws {
        for (scope, key, value) in [
            (HubAskScope.article(id: "a-1", title: "A"), "article_id", "a-1"),
            (HubAskScope.digest(isoDate: "2026-12-19", label: "Sat"), "digest_date", "2026-12-19"),
            (Self.deepWork, "book_slug", "deep-work")] {
            let (session, server) = Self.session()
            session.startNew(scope: scope)
            await session.ask("Q")
            #expect(try sent(server)[key] as? String == value)
        }
        let (session, server) = Self.session()
        session.startNew(scope: .note(id: 42, label: "n"), selection: "  a passage  ")
        await session.ask("Q")
        let body = try sent(server)
        #expect(body["note_id"] as? Int == 42)
        #expect(body["selection"] as? String == "a passage")
        #expect(body["mode"] as? String == "wiki")
    }

    @Test func theSelectionGoesWithTheFirstQuestionOnlyAndResearchIsSent() async throws {
        let (session, server) = Self.session()
        session.startNew(scope: Self.deepWork, selection: "quote")
        session.research = true
        await session.ask("One")
        #expect(try sent(server)["mode"] as? String == "research")
        await session.ask("Two")
        let body = try sent(server)
        #expect(body["selection"] == nil)
        #expect(body["book_slug"] as? String == "deep-work")             // the scope follows every question
    }

    @Test func clearingTheScopeDropsItFromTheNextQuestion() async throws {
        let (session, server) = Self.session()
        session.startNew(scope: Self.deepWork)
        session.clearScope()
        await session.ask("Q")
        #expect(try sent(server)["book_slug"] == nil)
    }

    @Test func askingAboutSomethingWithAnEarlierThreadShowsItAndOffersNew() async throws {
        let (session, server) = Self.session()
        await session.open(scope: Self.deepWork, selection: "a line")
        #expect(session.transcript.conversationID == "c-book")
        #expect(session.reopenedEarlier && session.scope == Self.deepWork && session.research)
        await session.ask("More?")
        #expect(try sent(server)["conversation_id"] as? String == "c-book")
        session.startNew(scope: session.scope)                           // "New thread" keeps the scope
        #expect(session.transcript.turns.isEmpty && session.scope == Self.deepWork && !session.reopenedEarlier)
    }

    @Test func aScopeWithNoThreadYetStartsEmptyWithItsChip() async {
        let (session, _) = Self.session()
        await session.open(scope: .note(id: 7, label: "Fresh"), selection: nil)
        #expect(session.transcript.turns.isEmpty && session.scope?.label == "Fresh" && !session.reopenedEarlier)
    }

    @Test func deletingRemovesTheRowAndAFailureBringsItBack() async {
        let (session, _) = Self.session()
        await session.refresh()
        await session.delete("c-plain")
        #expect(session.conversations.map(\.id) == ["c-book", "c-odd"])
        await session.delete("c-odd")                                    // the fake has no such route: 404
        #expect(session.conversations.map(\.id) == ["c-book", "c-odd"] && session.notice != nil)
    }

    @Test func threadsAreSearchedAndGroupedByDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = HubDate.parse("2026-12-19T12:00:00Z")!
        func thread(_ id: String, _ title: String, _ stamp: String?, scope: HubAskScope? = nil) -> HubConversationSummary {
            HubConversationSummary(id: id, title: title, updatedAt: stamp.flatMap(HubDate.parse), scope: scope)
        }
        let all = [thread("1", "Today one", "2026-12-19T08:00:00Z"), thread("2", "Yesterday", "2026-12-18T23:00:00Z"),
                   thread("3", "Last week", "2026-12-14T10:00:00Z", scope: Self.deepWork), thread("4", "Old", "2026-10-02T10:00:00Z"),
                   thread("5", "Undated", nil)]
        let groups = AskThreads.groups(all, query: "", now: now, calendar: calendar)
        #expect(groups.map(\.title) == ["Today", "Yesterday", "Previous 7 days", groups[3].title, "Earlier"])
        #expect(groups[3].threads.map(\.id) == ["4"])
        #expect(AskThreads.groups(all, query: "DEEP work", now: now, calendar: calendar).flatMap(\.threads).map(\.id) == ["3"])
        #expect(AskThreads.groups(all, query: "zzz", now: now, calendar: calendar).isEmpty)
    }

    @Test func previewsLoseMarkdownAndCitations() {
        #expect(AskThreads.previewText("**TL;DR:** It is *rare* [S1].\n\n- a `b` [S2, S3]\n## Head [x](http://y)") == "TL;DR: It is rare. a b Head x")
    }
}
