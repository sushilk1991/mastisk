import Foundation
import Testing
@testable import CoreaderKit

@Suite struct CompanionLinkTargetTests {
    @Test func aCoreaderLinkOpensTheBook() {
        let url = "coreader://open?book=deep-work&a=abc123"
        #expect(LinkTarget.parse(url) == .book(URL(string: url)!))
        #expect(LinkTarget.parse("coreader://open") == nil)
    }

    @Test func webAndMailLinksAreFollowed() {
        #expect(LinkTarget.parse("https://example.com/a/b") == .web(URL(string: "https://example.com/a/b")!))
        #expect(LinkTarget.parse(" http://example.com ") == .web(URL(string: "http://example.com")!))
        #expect(LinkTarget.parse("mailto:me@example.com") == .mail(URL(string: "mailto:me@example.com")!))
    }

    @Test func aRelativeArticlePathIsAnArticleId() {
        #expect(LinkTarget.parse("/a/note-123456-skills") == .article("note-123456-skills"))
        #expect(LinkTarget.parse("/a/with%20space?x=1") == .article("with space"))
        #expect(LinkTarget.parse("/notes/2617") == .note(2617))
        #expect(LinkTarget.parse("/notes/x") == nil && LinkTarget.parse("/blog/6") == nil)
        #expect(LinkTarget.parse("/a/") == nil)
        #expect(LinkTarget.parse("/a/x/y") == nil)
        // An absolute address that merely looks like one is just a web page.
        #expect(LinkTarget.parse("https://example.com/a/x") == .web(URL(string: "https://example.com/a/x")!))
    }

    @Test func otherSchemesAndPathsAreNotFollowed() {
        for text in ["tel:123", "javascript:alert(1)", "file:///etc/passwd", "sms:1", "otherapp://x", "/settings", "x", "", "https://"] {
            #expect(LinkTarget.parse(text) == nil, "\(text)")
        }
    }

    @Test func askSourcesCarryTitleKindAndTarget() throws {
        let json = #"""
        {"answer": "A [S1] [S2] [S3] [S4]", "sources": [
          {"id": "note-1-x", "kind": "article", "title": "Skills", "href": "/a/note-1-x"},
          {"id": "deep-work", "kind": "coreader", "title": "Deep Work", "href": "coreader://open?book=deep-work&a=h1"},
          {"id": "w", "kind": "web", "title": "A page", "href": "https://example.com/p"},
          {"id": "j", "kind": "journal", "title": "Journal 2026-12-01", "href": null},
          {"id": "note-1-x", "kind": "article", "title": "Skills again", "href": "/a/note-1-x"},
          {"id": "n", "kind": "article", "title": "", "href": null}]}
        """#
        let answer = try JSONDecoder().decode(HubAnswer.self, from: Data(json.utf8))
        var transcript = AskTranscript()
        let asked = transcript.ask("q")
        let turn = try #require(asked)
        transcript.answer(turn, with: answer)
        guard case .answer(_, let sources) = transcript.turns[0].result else { Issue.record("no answer"); return }
        #expect(sources.map(\.title) == ["Skills", "Deep Work", "A page", "Journal 2026-12-01"])
        #expect(sources.map(\.kind) == ["Article", "Book note", "Web", "Journal"])
        #expect(sources[0].target == .article("note-1-x", title: "Skills"))
        #expect(sources[1].target == .book(URL(string: "coreader://open?book=deep-work&a=h1")!))
        #expect(sources[2].target == .web(URL(string: "https://example.com/p")!))
        #expect(sources[3].target == nil)
    }
}

private final class RunCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func bump() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

@Suite struct SyncSchedulerTests {
    @Test func aBurstOfWritesIsOneRunAfterTheLastOne() async throws {
        let runs = RunCounter()
        let scheduler = SyncScheduler(debounce: .milliseconds(150), interval: .seconds(60)) { runs.bump() }
        for _ in 0..<5 {
            await scheduler.touch()
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(runs.count == 0)   // each touch pushed the run back
        try await Task.sleep(for: .milliseconds(400))
        #expect(runs.count == 1)
        await scheduler.touch()
        try await Task.sleep(for: .milliseconds(400))
        #expect(runs.count == 2)
    }

    @Test func aTouchDuringARunDoesNotCancelItAndSchedulesAnother() async throws {
        let started = RunCounter(), finished = RunCounter()
        let scheduler = SyncScheduler(debounce: .milliseconds(30), interval: .seconds(60)) {
            started.bump()
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { finished.bump() }
        }
        await scheduler.touch()
        while started.count == 0 { try await Task.sleep(for: .milliseconds(10)) }   // the first run is going
        await scheduler.touch()
        try await Task.sleep(for: .milliseconds(1_200))
        #expect(started.count == 2 && finished.count == 2)
    }

    @Test func theTimerRunsWhileActiveAndStopsWhenNot() async throws {
        let runs = RunCounter()
        let scheduler = SyncScheduler(debounce: .seconds(60), interval: .milliseconds(60)) { runs.bump() }
        await scheduler.setActive(true)
        // Wait for the runs rather than a fixed sleep: parallel tests starve the timer.
        let deadline = ContinuousClock.now + .seconds(5)
        while runs.count < 3 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(runs.count >= 3)
        await scheduler.setActive(false)
        try await Task.sleep(for: .milliseconds(100))
        let stopped = runs.count
        try await Task.sleep(for: .milliseconds(300))
        #expect(runs.count == stopped)
    }
}
