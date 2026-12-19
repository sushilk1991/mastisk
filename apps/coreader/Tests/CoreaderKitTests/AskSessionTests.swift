import Foundation
import Testing
@testable import CoreaderKit

@MainActor
@Suite("Ask follows the person across devices")
struct AskSessionTests {
    nonisolated static let list = #"""
    {"conversations": [
      {"id": "c-new", "title": "Where is the highlight?", "mode": "wiki", "updated_at": "2026-12-19 09:59:18", "message_count": 4, "preview": "x"},
      {"id": "c-research", "title": "Deep dive", "mode": "research", "updated_at": "2026-12-19 09:00:00", "message_count": 2},
      {"id": "c-old", "title": "Older", "mode": "wiki", "updated_at": "2026-12-18 08:00:00", "message_count": 2}]}
    """#

    nonisolated static let newest = #"""
    {"id": "c-new", "title": "Where is the highlight?", "mode": "wiki", "messages": [
      {"id": 1, "role": "user", "content": "Where is the highlight?", "response": null},
      {"id": 2, "role": "assistant", "content": "On p. 9 [S1].", "response": {"answer": "On p. 9 [S1].", "conversation_id": "c-new",
         "sources": [{"id": "deep-work", "kind": "coreader", "title": "Deep Work", "href": "coreader://open?book=deep-work&a=h1"}]}},
      {"id": 3, "role": "user", "content": "And the note?", "response": null},
      {"id": 4, "role": "assistant", "content": "It says compare Table 3.", "response": {"answer": "It says compare Table 3.", "sources": []}}]}
    """#

    static func session() -> (AskSession, FakeMastisk) {
        let server = FakeMastisk()
        server.mutate {
            $0.canned["GET /api/ask/conversations"] = .json(list)
            $0.canned["GET /api/ask/conversations/c-new"] = .json(newest)
            $0.canned["POST /api/ask"] = .json(HubJSON.ask)
        }
        return (AskSession(api: MastiskAPI(transport: server)), server)
    }

    @Test func opensTheNewestConversationWithItsLinks() async throws {
        let (session, _) = Self.session()
        await session.start()
        #expect(session.recent.map(\.id) == ["c-new", "c-old"])          // research conversations are not Ask's
        #expect(session.transcript.conversationID == "c-new")
        #expect(session.transcript.turns.map(\.question) == ["Where is the highlight?", "And the note?"])
        guard case .answer(let text, let sources) = session.transcript.turns[0].result else { Issue.record("no answer"); return }
        #expect(text == "On p. 9 [S1].")
        #expect(sources.first?.target == .book(URL(string: "coreader://open?book=deep-work&a=h1")!))
    }

    @Test func aQuestionContinuesTheOpenConversation() async throws {
        let (session, server) = Self.session()
        await session.start()
        await session.ask("What else?")
        let body = try #require(server.requests(.post, "/api/ask").first?.body)
        let sent = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(sent["conversation_id"] as? String == "c-new")
        #expect(session.transcript.turns.count == 3)
    }

    @Test func newConversationStartsEmptyAndTheFirstQuestionCarriesNoID() async throws {
        let (session, server) = Self.session()
        await session.start()
        session.startNew()
        #expect(session.transcript.turns.isEmpty && session.transcript.conversationID == nil)
        await session.ask("Fresh start")
        let body = try #require(server.requests(.post, "/api/ask").first?.body)
        let sent = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(sent["conversation_id"] == nil || sent["conversation_id"] is NSNull)
        // Starting again later does not bring the old one back.
        await session.start()
        #expect(session.transcript.turns.map(\.question) == ["Fresh start"])
    }

    @Test func aNewConversationBeforeTheListArrivesIsNotReplaced() async {
        let (session, _) = Self.session()
        session.startNew()
        await session.start()
        #expect(session.transcript.turns.isEmpty)
        #expect(session.recent.count == 2)
    }

    @Test func switchingLoadsThatConversationAndAFailureSaysSo() async {
        let (session, server) = Self.session()
        await session.start()
        await session.open("c-old")                                       // the fake has no such conversation
        #expect(session.notice != nil && session.transcript.conversationID == "c-new")
        server.mutate { $0.canned["GET /api/ask/conversations/c-old"] = .json(#"{"id": "c-old", "messages": [{"role": "user", "content": "Q"}, {"role": "assistant", "content": "A"}]}"#) }
        await session.open("c-old")
        #expect(session.notice == nil && session.transcript.turns.map(\.question) == ["Q"] && session.transcript.conversationID == "c-old")
    }

    @Test func offlineLeavesItEmptyAndTriesAgainLater() async {
        let (session, server) = Self.session()
        server.setOffline(true)
        await session.start()
        #expect(session.transcript.turns.isEmpty)
        server.setOffline(false)
        await session.start()
        #expect(session.transcript.conversationID == "c-new")
    }
}
