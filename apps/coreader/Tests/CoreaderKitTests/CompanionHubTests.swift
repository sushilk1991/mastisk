import Foundation
import Testing
@testable import CoreaderKit

@Suite struct CompanionHubAddressTests {
    @Test func aTypedAddressWinsOverTheBuiltInOne() {
        let r = HubAddressing.resolve(manualEntry: " mini.example.ts.net:8443 ", buildDefault: "other.example.ts.net")
        #expect(r.address == HubAddress(url: URL(string: "https://mini.example.ts.net:8443")!, source: .manual) && r.note == nil)
    }

    @Test func withoutATypedAddressTheBuiltInOneIsUsed() {
        let r = HubAddressing.resolve(manualEntry: nil, buildDefault: "mini.example.ts.net:8443")
        #expect(r.address == HubAddress(url: URL(string: "https://mini.example.ts.net:8443")!, source: .buildDefault))
        #expect(HubAddressing.resolve(manualEntry: "  ", buildDefault: "mini.example.ts.net").address?.source == .buildDefault)
    }

    @Test func nothingAtAllResolvesToNone() {
        #expect(HubAddressing.resolve(manualEntry: nil, buildDefault: nil).address == nil)
        #expect(HubAddressing.resolve(manualEntry: "  ", buildDefault: "").address == nil)
    }

    @Test func aBadTypedAddressExplainsItselfAndFallsBack() {
        let r = HubAddressing.resolve(manualEntry: "http://x.ts.net", buildDefault: nil)
        #expect(r.address == nil && r.note == ManualAddressError.notHTTPS.errorDescription)
        let fallback = HubAddressing.resolve(manualEntry: "http://x.ts.net", buildDefault: "mini.example.ts.net")
        #expect(fallback.address?.source == .buildDefault && fallback.note == ManualAddressError.notHTTPS.errorDescription)
    }

    @Test func manualParsing() {
        func parsed(_ text: String) -> URL? { try? HubAddressing.parseManual(text).get() }
        #expect(parsed("mini.ts.net") == URL(string: "https://mini.ts.net"))
        #expect(parsed("HTTPS://Mini.ts.net:8443/") == URL(string: "https://Mini.ts.net:8443"))
        #expect(parsed("https://mini.ts.net/mastisk/?a=1#x") == URL(string: "https://mini.ts.net/mastisk"))
        #expect(HubAddressing.parseManual("") == .failure(.empty))
        #expect(HubAddressing.parseManual("http://mini.ts.net") == .failure(.notHTTPS))
        #expect(HubAddressing.parseManual("ftp://mini.ts.net") == .failure(.notHTTPS))
        #expect(HubAddressing.parseManual("https://localhost:5555") == .failure(.thisPhone))
        #expect(HubAddressing.parseManual("localhost") == .failure(.thisPhone))
        #expect(HubAddressing.parseManual("https://u:p@mini.ts.net") == .failure(.hasCredentials))
        #expect(HubAddressing.parseManual("https://") == .failure(.invalid))
    }
}

@Suite struct CompanionHubScreenTests {
    let now = date("2026-12-15T10:00:00Z")

    func snapshot(_ value: [String], at iso: String = "2026-12-15T09:55:00Z", offline: Bool = false) -> HubSnapshot<[String]> {
        HubSnapshot(value: value, fetchedAt: date(iso), isOffline: offline)
    }

    @Test func ageText() {
        #expect(HubAge.text(since: now.addingTimeInterval(-20), now: now) == "just now")
        #expect(HubAge.text(since: now.addingTimeInterval(-300), now: now) == "5 min ago")
        #expect(HubAge.text(since: now.addingTimeInterval(-3 * 3600), now: now) == "3 h ago")
        #expect(HubAge.text(since: now.addingTimeInterval(-2 * 86_400), now: now) == "2 d ago")
        #expect(HubAge.text(since: date("2026-10-01T00:00:00Z"), now: now) == "on 2026-10-01")
        #expect(HubAge.text(since: now.addingTimeInterval(500), now: now) == "just now")
    }

    @Test func aScreenStartsLoadingThenShowsTheCacheThenTheRefresh() {
        var s = HubScreenState<[String]>()
        #expect(s.phase == .loading)
        s.reduce(.cacheRead(nil))
        #expect(s.phase == .loading)
        s.reduce(.cacheRead(snapshot(["old"])))
        s.reduce(.refreshStarted)
        #expect(s.phase == .content && s.value == ["old"] && s.isRefreshing)
        s.reduce(.refreshed(snapshot(["new"], at: "2026-12-15T10:00:00Z")))
        #expect(s.value == ["new"] && !s.isRefreshing && !s.isOffline && s.fetchedAt == now)
    }

    @Test func aLateCacheReadDoesNotUndoARefresh() {
        var s = HubScreenState<[String]>()
        s.reduce(.refreshed(snapshot(["fresh"])))
        s.reduce(.cacheRead(snapshot(["stale"], at: "2026-12-01T00:00:00Z")))
        #expect(s.value == ["fresh"])
    }

    @Test func aLocalChangeAlwaysShowsAndLeavesTheRefreshAlone() {
        var s = HubScreenState<[String]>()
        s.reduce(.refreshed(snapshot(["a"])))
        s.reduce(.refreshStarted)
        s.reduce(.localChange(HubSnapshot(value: ["pending", "a"], fetchedAt: nil, isOffline: false)))
        #expect(s.value == ["pending", "a"] && s.isRefreshing && s.fetchedAt == date("2026-12-15T09:55:00Z"))
        s.reduce(.localChange(nil))
        #expect(s.value == ["pending", "a"])
        s.reduce(.refreshCancelled)
        #expect(!s.isRefreshing && s.error == nil && s.phase == .content)
    }

    @Test func offlineRefreshKeepsTheCachedValueAndSaysSo() {
        var s = HubScreenState<[String]>()
        s.reduce(.refreshed(snapshot(["cached"], offline: true)))
        let banners = s.banners(status: HubStatus(isReachable: false, pendingCount: 0, failedCount: 0))
        #expect(banners == [.offline(since: date("2026-12-15T09:55:00Z"))])
        #expect(banners[0].text(now: now) == "Offline. Showing data from 5 min ago.")
    }

    @Test func aFailureWithNothingToShowIsAFailedScreen() {
        var s = HubScreenState<[String]>()
        s.reduce(.refreshStarted)
        #expect(s.phase == .loading)
        s.reduce(.refreshFailed("boom"))
        #expect(s.phase == .failed("boom"))
        s.reduce(.refreshStarted)
        #expect(s.phase == .loading)
    }

    @Test func aFailureWithContentKeepsTheContentAndTheReason() {
        var s = HubScreenState<[String]>()
        s.reduce(.refreshed(snapshot(["a"])))
        s.reduce(.refreshFailed("server error"))
        #expect(s.phase == .content && s.error == "server error")
    }

    @Test func bannersCountPendingAndRefusedChanges() {
        let status = HubStatus(isReachable: true, pendingCount: 2, failedCount: 1, lastSync: now)
        #expect(HubBanner.make(isOffline: false, fetchedAt: now, status: status) == [.pending(2), .failed(1)])
        #expect(HubBanner.make(isOffline: false, fetchedAt: now, status: status, showsPending: false) == [.failed(1)])
        #expect(HubBanner.make(isOffline: false, fetchedAt: nil, status: nil).isEmpty)
        // Known to be down even though this screen's data came from a fresh read earlier.
        #expect(HubBanner.make(isOffline: false, fetchedAt: nil, status: HubStatus(isReachable: false, pendingCount: 0, failedCount: 0)) == [.offline(since: nil)])
        #expect(HubBanner.offline(since: nil).text(now: now) == "Offline. Nothing has been downloaded from Mastisk yet. Changes made here are saved on this phone.")
        #expect(HubBanner.pending(1).text(now: now) == "1 change waiting to send." && HubBanner.failed(3).text(now: now).hasPrefix("3 changes were refused"))
        #expect(HubBanner.failed(1).needsAttention && !HubBanner.offline(since: nil).needsAttention)
    }

    @Test func queueRecoveryIsSurfaced() {
        let status = HubStatus(isReachable: true, pendingCount: 0, failedCount: 0, outboxRecoveredFrom: URL(fileURLWithPath: "/x/outbox.json.unreadable"))
        #expect(HubBanner.make(isOffline: false, fetchedAt: nil, status: status) == [.queueRecovered])
    }

    @Test func errorsReadForPeople() {
        #expect(HubErrorText.message(for: HubError.unreachable("x")).contains("Tailscale"))
        #expect(HubErrorText.message(for: HubError.http(status: 500, message: "oops")) == "Mastisk answered 500: oops")
        #expect(HubErrorText.message(for: HubError.badResponse("x")).contains("does not understand"))
    }

    // MARK: rows

    func task(_ uid: String, _ text: String, due: String? = nil, priority: String? = nil, checked: Bool = false, pending: Bool = false) -> HubTaskRow {
        HubTaskRow(task: HubTask(uid: uid, text: text, checked: checked, due: due, priority: priority), isPending: pending)
    }

    @Test func tasksSortByDueThenPriorityAndDoneGoLast() {
        let rows = [task("a", "No date"), task("b", "Later", due: "2026-12-20"), task("c", "Soon low", due: "2026-12-16", priority: "low"),
                    task("d", "Soon high", due: "2026-12-16", priority: "high"), task("e", "Finished", due: "2026-12-01", checked: true)]
        let sections = TaskSections(rows, today: "2026-12-15")
        #expect(sections.open.map(\.task.uid) == ["d", "c", "b", "a"] && sections.done.map(\.task.uid) == ["e"])
    }

    @Test func queuedTasksGetTheirOwnGroup() {
        let rows = [task("pending-1", "Only here", pending: true), task("a", "From Mastisk"), task("b", "Done there", checked: true),
                    task("c", "Checked here", checked: true, pending: true)]
        let sections = TaskSections(rows, today: "2026-12-15")
        #expect(sections.queued.map(\.task.uid) == ["c", "pending-1"] || sections.queued.map(\.task.uid) == ["pending-1", "c"])
        #expect(sections.open.map(\.task.uid) == ["a"] && sections.done.map(\.task.uid) == ["b"] && sections.hasDownloaded)
        // Only queued tasks: nothing has come from Mastisk, and the screen can say exactly that.
        let onlyQueued = TaskSections([task("pending-1", "Only here", pending: true)], today: "2026-12-15")
        #expect(!onlyQueued.hasDownloaded && onlyQueued.queued.count == 1 && onlyQueued.open.isEmpty)
        let groups = HubRows.noteGroups([HubNoteRow(id: "p", text: "x", note: nil, isPending: true),
                                         HubNoteRow(id: "n", text: "y", note: nil, isPending: false)])
        #expect(groups.queued.map(\.id) == ["p"] && groups.downloaded.map(\.id) == ["n"])
    }

    @Test func emptyListsSayWhatIsActuallyTrue() {
        #expect(HubRows.emptyListText(noun: "tasks", downloaded: 0, hasFetched: false, hint: "Add one above.") == "No tasks have been downloaded from Mastisk yet.")
        #expect(HubRows.emptyListText(noun: "tasks", downloaded: 0, hasFetched: true, hint: "Add one above.") == "No tasks yet. Add one above.")
        #expect(HubRows.emptyListText(noun: "tasks", downloaded: 2, hasFetched: true, hint: "x") == nil)
    }

    @Test func taskDetailsAndOverdue() {
        let late = task("a", "x", due: "2026-12-10", priority: "high")
        #expect(TaskSections.isOverdue(late.task, today: "2026-12-15"))
        #expect(!TaskSections.isOverdue(task("b", "x", due: "2026-12-10", checked: true).task, today: "2026-12-15"))
        #expect(TaskSections.detail(of: late, today: "2026-12-15") == "Overdue 2026-12-10 · high")
        #expect(TaskSections.detail(of: task("c", "x", due: "2026-12-15", pending: true), today: "2026-12-15") == "Due today")
        #expect(TaskSections.detail(of: task("d", "x"), today: "2026-12-15") == "")
    }

    @Test func aTaskMadeOfflineCannotBeToggledYet() {
        #expect(!TaskSections.canToggle(task("pending-abc", "x", pending: true)) && TaskSections.canToggle(task("t-1", "x")))
    }

    @Test func dayStringUsesThePersonsCalendar() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        // 22:00 UTC on the 15th is already the 16th in India.
        #expect(TaskSections.day(date("2026-12-15T22:00:00Z"), calendar: cal) == "2026-12-16")
    }

    @Test func noteRowsWithoutASummaryReadAsWordsNotAsSlugs() {
        func row(slug: String?, summary: String?) -> HubNoteRow {
            func json(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "null" }
            let data = Data(#"{"id": 1, "slug": \#(json(slug)), "summary": \#(json(summary)), "tags": []}"#.utf8)
            let note = try! JSONDecoder().decode(HubNote.self, from: data)
            return HubNoteRow(id: "note-1", text: summary ?? slug ?? "", note: note, isPending: false)
        }
        #expect(HubRows.title(of: row(slug: "093000-buy-milk", summary: nil)) == "Buy milk")
        #expect(HubRows.title(of: row(slug: "093000-buy-milk", summary: "  ")) == "Buy milk")
        #expect(HubRows.title(of: row(slug: "093000-buy-milk", summary: "Milk run")) == "Milk run")
        #expect(HubRows.title(of: row(slug: "idea_for-the_app", summary: nil)) == "Idea for the app")
        #expect(HubRows.title(of: row(slug: "093000", summary: nil)) == "Untitled note")
        #expect(HubRows.title(of: row(slug: nil, summary: nil)) == "Untitled note")
        #expect(HubRows.title(of: row(slug: "2026-notes", summary: nil)) == "2026 notes")
    }

    @Test func noteRowsShowTheirFirstLine() {
        let pending = HubNoteRow(id: "p", text: "\n  Buy milk\nand eggs", note: nil, isPending: true)
        #expect(HubRows.title(of: pending) == "Buy milk" && HubRows.subtitle(of: pending, now: now) == "Waiting to send")
        #expect(HubRows.title(of: HubNoteRow(id: "q", text: "  ", note: nil, isPending: false)) == "Untitled note")
        let long = HubNoteRow(id: "r", text: String(repeating: "word ", count: 80), note: nil, isPending: false)
        #expect(HubRows.title(of: long).hasSuffix("…") && HubRows.title(of: long).count <= 141)
    }

    @Test func articleSearchWorksOnTheCachedList() throws {
        let list = try JSONDecoder().decode([HubArticleSummary].self, from: Data(#"[{"id":"a","kind":"Concept","title":"Agent skill composition","summary":"How skills stack","reading_minutes":4},{"id":"b","kind":"Entity","title":"Café notes","summary":null}]"#.utf8))
        #expect(HubRows.filter(list, query: "SKILL stack").map(\.id) == ["a"])
        #expect(HubRows.filter(list, query: "cafe").map(\.id) == ["b"])
        #expect(HubRows.filter(list, query: " ").count == 2)
        #expect(HubRows.subtitle(of: list[0]) == "Concept · 4 min" && HubRows.subtitle(of: list[1]) == "Entity")
    }

    @Test func digestThreadsBecomeRows() throws {
        let digest = try JSONDecoder().decode(HubDigest.self, from: Data(HubJSON.digest.utf8))
        let rows = HubRows.digestThreads(digest)
        #expect(rows.map(\.id) == ["agent-skill-composition"] && rows[0].detail == "3 sources · Related: Prompt caching")
        // Not counting the wiki-wide open questions; the summary's figures are not repeated.
        #expect(HubRows.digestFigures(digest).map(\.label) == ["Sources read"])
        #expect(HubRows.digestIntro(digest) == "1 of 9 updated pages picked for this digest.")
        #expect(HubRows.digestThreadsHeader(digest) == "Threads, 1 of 9 updated pages")
    }

    @Test func aThreadWithoutItsOwnSourcesShowsNoCount() throws {
        let json = HubJSON.digest.replacingOccurrences(of: #""sources": 3"#, with: #""sources": 0"#)
        let rows = HubRows.digestThreads(try JSONDecoder().decode(HubDigest.self, from: Data(json.utf8)))
        #expect(rows[0].detail == "Related: Prompt caching")
    }

    @Test func aLongPreviewEndsOnAWholeWord() throws {
        let body = String(repeating: "wordy ", count: 40)
        let json = HubJSON.digest.replacingOccurrences(of: "How skills stack.", with: body)
        let rows = HubRows.digestThreads(try JSONDecoder().decode(HubDigest.self, from: Data(json.utf8)))
        #expect(rows[0].preview.hasSuffix("wordy…") && rows[0].preview.count < 115)
    }

    // MARK: sync screen, capture, ask

    @Test func syncRowsListRefusedFirstThenWaiting() {
        let queued = HubOperation(.createTask(HubTaskDraft(text: "Send invoice")), id: "op1", createdAt: now.addingTimeInterval(-600))
        var tried = HubOperation(.setTaskChecked(uid: "t", checked: true), id: "op2", createdAt: now.addingTimeInterval(-7200))
        tried.attempts = 2
        tried.lastError = "offline"
        let refused = HubFailedOperation(operation: HubOperation(.quickCapture(text: "x", ts: "t"), id: "op3"), status: 422, message: "text must be non-blank", failedAt: now)
        let rows = SyncRows.rows(pending: [queued, tried], failed: [refused], now: now)
        #expect(rows.map(\.id) == ["op3", "op1", "op2"] && rows.map(\.isFailed) == [true, false, false])
        #expect(rows[0].detail == "Mastisk answered 422: text must be non-blank")
        #expect(rows[1].title == "New task: Send invoice" && rows[1].detail == "Queued 10 min ago")
        #expect(rows[2].title == "Check off a task" && rows[2].detail == "Queued 2 h ago, tried 2 times: offline")
    }

    @Test func captureTextAndOutcomes() {
        #expect(CaptureText.cleaned("  hello \n") == "hello" && CaptureText.cleaned(" \n ") == nil)
        #expect(CaptureText.message(for: .done) == ("Saved to Mastisk.", false))
        #expect(CaptureText.message(for: .queued(operationID: "x")).isProblem == false)
        #expect(CaptureText.message(for: .rejected(status: 422, message: "no")) == ("Mastisk refused it: no", true))
    }

    @Test func askKeepsTheConversationAndTheFailures() throws {
        var ask = AskTranscript()
        #expect(ask.ask("  ") == nil)
        guard let first = ask.ask("What is a skill?") else { Issue.record("question refused"); return }
        #expect(ask.isWaiting && ask.ask("second at once") == nil)
        ask.fail(first, "Mastisk cannot be reached.")
        #expect(!ask.isWaiting && ask.turns[0].result == .failed("Mastisk cannot be reached."))
        guard let second = ask.ask("Try again") else { Issue.record("question refused"); return }
        let answer = try JSONDecoder().decode(HubAnswer.self, from: Data(HubJSON.ask.utf8))
        ask.answer(second, with: answer)
        #expect(ask.conversationID == "c0ffee")
        #expect(ask.turns[1].result == .answer("Skills compose through shared tools [S1].", sources: [
            AskSource(id: "agent-skill-composition", title: "Agent skill composition", kind: "Article", target: .article("agent-skill-composition"), number: 1)]))
        ask.reset()
        #expect(ask.turns.isEmpty && ask.conversationID == nil)
    }
}
