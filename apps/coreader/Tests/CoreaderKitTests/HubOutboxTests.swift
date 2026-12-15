import Foundation
import Synchronization
import Testing
@testable import CoreaderKit

@Suite struct HubOutboxTests {
    let temp = TempDirectory()
    var file: URL { temp.url.appendingPathComponent("hub/outbox.json") }

    func outbox() throws -> HubOutbox { try HubOutbox(fileURL: file) }
    func note(_ text: String, id: String? = nil) -> HubOperation { HubOperation(.createNote(text: text), id: id ?? "id-\(text)") }

    // MARK: Persistence

    @Test func theQueueSurvivesARestartInOrder() async throws {
        let first = try outbox()
        try await first.enqueue(note("a"))
        try await first.enqueue(HubOperation(.setTaskChecked(uid: "t", checked: true), id: "b"))
        try await first.enqueue(HubOperation(.createTask(HubTaskDraft(text: "c", due: "2026-12-20")), id: "c"))
        try await first.enqueue(HubOperation(.patchTask(uid: "t", patch: HubTaskPatch(due: .clear)), id: "d"))
        try await first.enqueue(HubOperation(.quickCapture(text: "e", ts: "2026-12-15T10:00:00+05:30"), id: "e"))
        try await first.enqueue(HubOperation(.deleteNote(id: 3), id: "f"))
        try await first.enqueue(HubOperation(.pinArticle(id: "x", pinned: false), id: "g"))

        let second = try outbox()
        let ids = await second.pending.map(\.id)
        #expect(ids == ["id-a", "b", "c", "d", "e", "f", "g"])
        // Dates are stored to the second, so compare what was queued, not the raw timestamps.
        #expect(await second.pending.map(\.kind) == first.pending.map(\.kind))
        #expect(await second.unreadableBackup == nil)
    }

    @Test func aMissingFileIsAnEmptyQueue() async throws {
        let box = try outbox()
        #expect(await box.pending.isEmpty && box.unreadableBackup == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func anUnreadableFileIsMovedAsideNotTruncated() async throws {
        let garbage = "{ \"version\": 1, \"pending\": [ {\"id\": \"x\", \"kind\": {\"somethingNew\": {}}} ] }"
        _ = temp.file("hub/outbox.json", garbage)
        let box = try outbox()

        let backup = try #require(box.unreadableBackup)
        #expect(backup.lastPathComponent.hasPrefix("outbox.json.unreadable-"))
        #expect(try String(contentsOf: backup, encoding: .utf8) == garbage)
        #expect(await box.pending.isEmpty)

        // Starting empty must not touch the aside copy, and the outbox works normally.
        try await box.enqueue(note("fresh"))
        #expect(try String(contentsOf: backup, encoding: .utf8) == garbage)
        #expect(try await outbox().pending.map(\.id) == ["id-fresh"])
    }

    @Test func aFileFromANewerVersionIsKeptToo() async throws {
        let newer = #"{"version": 2, "pending": [], "failed": []}"#
        _ = temp.file("hub/outbox.json", newer)
        let box = try outbox()
        let backup = try #require(box.unreadableBackup)
        #expect(try String(contentsOf: backup, encoding: .utf8) == newer)
    }

    @Test func twoUnreadableFilesInTheSameSecondDoNotOverwriteEachOther() throws {
        let clock: @Sendable () -> Date = { date("2026-12-15T10:00:00Z") }
        _ = temp.file("hub/outbox.json", "one")
        let first = try HubOutbox(fileURL: file, now: clock).unreadableBackup
        _ = temp.file("hub/outbox.json", "two")
        let second = try HubOutbox(fileURL: file, now: clock).unreadableBackup
        #expect(first != second)
        let (one, two) = (try #require(first), try #require(second))
        #expect(try String(contentsOf: one, encoding: .utf8) == "one")
        #expect(try String(contentsOf: two, encoding: .utf8) == "two")
    }

    @Test func aWriteThatCannotBeSavedIsNotQueued() async throws {
        // The folder for the file is a regular file, so saving fails.
        let blocker = temp.file("blocked", "x")
        let box = try HubOutbox(fileURL: blocker.appendingPathComponent("outbox.json"))
        await #expect(throws: (any Error).self) { try await box.enqueue(note("lost")) }
        #expect(await box.pending.isEmpty)
    }

    // MARK: Flush

    @Test func flushSendsInOrderAndEmptiesTheQueue() async throws {
        let server = FakeMastisk()
        let box = try outbox()
        try await box.enqueue(note("one"))
        try await box.enqueue(HubOperation(.setTaskChecked(uid: "t-1a2b", checked: true), id: "two"))
        try await box.enqueue(HubOperation(.deleteNote(id: 12), id: "three"))

        let result = await box.flush(using: MastiskAPI(transport: server))
        #expect(result == HubFlushResult(sent: 3, movedToFailed: 0, remaining: 0, stopped: nil))
        #expect(server.requests.map(\.idempotencyKey) == ["id-one", "two", "three"])
        #expect(await box.pending.isEmpty)
        #expect(try await outbox().pending.isEmpty)
    }

    @Test func unreachableStopsTheFlushAndKeepsEverything() async throws {
        let box = try outbox()
        for name in ["a", "b", "c"] { try await box.enqueue(note(name)) }
        let gate = Gate()
        let server = FakeMastisk(gate: gate)
        let running = Task { await box.flush(using: MastiskAPI(transport: server)) }
        await gate.waitForArrival()
        server.setOffline(true)
        await gate.open()
        let result = await running.value

        // The first request failed, so nothing was delivered and the rest was not even tried.
        #expect(result.sent == 0 && result.remaining == 3)
        #expect(result.stopped == .unreachable("offline"))
        let pending = await box.pending
        #expect(pending.map(\.id) == ["id-a", "id-b", "id-c"])
        #expect(pending.map(\.attempts) == [1, 0, 0])
        #expect(pending[0].lastError?.contains("unreachable") == true)
        #expect(server.requests.count == 1)
        // The attempt count is saved too.
        #expect(try await outbox().pending.map(\.attempts) == [1, 0, 0])
    }

    @Test func aDropInTheMiddleKeepsWhatIsLeft() async throws {
        let box = try outbox()
        for name in ["a", "b", "c"] { try await box.enqueue(note(name)) }
        let server = FakeMastisk()
        // Let "a" through, then go offline before "b".
        let sent = Counter()
        let transport = Interceptor(server, before: { _ in
            if sent.next() == 1 { server.setOffline(true) }
        })
        let result = await box.flush(using: MastiskAPI(transport: transport))
        #expect(result.sent == 1 && result.remaining == 2 && result.stopped == .unreachable("offline"))
        #expect(await box.pending.map(\.id) == ["id-b", "id-c"])
        #expect(await box.pending.map(\.attempts) == [1, 0])
        #expect(server.requests.count == 2)
    }

    @Test func aRefusedOperationMovesToFailedAndTheRestGoOn() async throws {
        let box = try outbox()
        try await box.enqueue(note("good-1"))
        try await box.enqueue(note(" "))
        try await box.enqueue(note("good-2"))
        let server = FakeMastisk()
        // The server refuses blank text with a 422, as FastAPI does.
        let transport = Interceptor(server, replace: { request in
            guard let body = request.body, String(data: body, encoding: .utf8)?.contains(#""text":" ""#) == true else { return nil }
            return .json(422, #"{"detail": [{"msg": "Value error, text must be non-blank"}]}"#)
        })
        let result = await box.flush(using: MastiskAPI(transport: transport))

        #expect(result.sent == 2 && result.movedToFailed == 1 && result.remaining == 0 && result.stopped == nil)
        let failed = await box.failed
        #expect(failed.map(\.id) == ["id- "] && failed[0].status == 422)
        #expect(failed[0].message == "Value error, text must be non-blank" && failed[0].operation.attempts == 1)
        // Kept on disk for a person to decide.
        #expect(try await outbox().failed.map(\.id) == ["id- "])

        // Retrying puts it back at the end of the queue; discarding removes it for good.
        try await box.retry(id: "id- ")
        #expect(await box.pending.map(\.id) == ["id- "])
        #expect(await box.failed.isEmpty)
        let again = await box.flush(using: MastiskAPI(transport: transport))
        #expect(again.movedToFailed == 1)
        try await box.discard(id: "id- ")
        #expect(await box.failed.isEmpty)
        #expect(await box.pending.isEmpty)
        #expect(try await outbox().failed.isEmpty)
    }

    @Test(arguments: [500, 502, 503, 408, 429, 301])
    func serverTroubleStopsTheFlushAndKeepsTheOperation(status: Int) async throws {
        let box = try outbox()
        try await box.enqueue(note("a"))
        try await box.enqueue(note("b"))
        let server = FakeMastisk()
        server.mutate { $0.rejectWrites = status }
        let result = await box.flush(using: MastiskAPI(transport: server))

        #expect(result.sent == 0 && result.movedToFailed == 0 && result.remaining == 2)
        if case .serverTrouble(let reported, _)? = result.stopped { #expect(reported == status) } else { Issue.record("expected serverTrouble, got \(String(describing: result.stopped))") }
        #expect(await box.pending.map(\.attempts) == [1, 0])
        #expect(await box.failed.isEmpty)
        #expect(server.requests.count == 1)
    }

    @Test(arguments: [400, 401, 403, 404, 409, 422])
    func otherClientErrorsAreForAPersonToDecide(status: Int) async throws {
        let box = try outbox()
        try await box.enqueue(HubOperation(.setTaskChecked(uid: "t", checked: true), id: "a"))
        let server = FakeMastisk()
        server.mutate { $0.rejectWrites = status }
        let result = await box.flush(using: MastiskAPI(transport: server))
        #expect(result.movedToFailed == 1 && result.remaining == 0)
        #expect(await box.failed.first?.status == status)
    }

    /// The first try timed out on this side while Mastisk was still working on it. The retry
    /// is told so; that is "not yet", and must not be shown to a person as a refusal.
    @Test func aKeyMastiskIsStillWorkingOnWaitsAndIsNotARefusal() async throws {
        let box = try outbox()
        try await box.enqueue(HubOperation(.quickCapture(text: "slow", ts: "2026-12-15T10:00:00"), id: "a"))
        try await box.enqueue(note("b"))
        let server = FakeMastisk()
        let busy = Interceptor(server, replace: { _ in .json(409, #"{"detail": "request with this Idempotency-Key is in progress"}"#) })
        let result = await box.flush(using: MastiskAPI(transport: busy))

        #expect(result.sent == 0 && result.movedToFailed == 0 && result.remaining == 2)
        if case .serverTrouble(let status, _)? = result.stopped { #expect(status == 409) } else { Issue.record("expected serverTrouble, got \(String(describing: result.stopped))") }
        #expect(await box.failed.isEmpty)

        let later = await box.flush(using: MastiskAPI(transport: server))
        #expect(later.sent == 2 && later.remaining == 0)
        #expect(server.requests.first?.headers["Idempotency-Key"] == "a")
    }

    @Test func deletingANoteThatIsAlreadyGoneCountsAsDone() async throws {
        let box = try outbox()
        try await box.enqueue(HubOperation(.deleteNote(id: 999), id: "a"))
        let result = await box.flush(using: MastiskAPI(transport: FakeMastisk()))
        #expect(result.sent == 1 && result.movedToFailed == 0)
    }

    @Test func aPageThatIsNotMastiskIsNotDeliveryAndKeepsTheWrite() async throws {
        let box = try outbox()
        try await box.enqueue(note("a"))
        let server = FakeMastisk()
        server.mutate { $0.canned["POST /api/notes"] = .json("<html>Sign in</html>") }
        let result = await box.flush(using: MastiskAPI(transport: server))
        #expect(result.sent == 0 && result.remaining == 1)
        if case .badResponse? = result.stopped {} else { Issue.record("expected badResponse") }
    }

    // MARK: Coalescing

    @Test func checkingTheSameTaskTwiceCollapsesToTheLatest() async throws {
        let box = try outbox()
        try await box.enqueue(HubOperation(.setTaskChecked(uid: "t", checked: true), id: "1"))
        try await box.enqueue(note("between"))
        try await box.enqueue(HubOperation(.setTaskChecked(uid: "u", checked: true), id: "2"))
        try await box.enqueue(HubOperation(.setTaskChecked(uid: "t", checked: false), id: "3"))
        #expect(await box.pending.map(\.id) == ["id-between", "2", "3"])
        #expect(try await outbox().pending.map(\.id) == ["id-between", "2", "3"])
    }

    @Test func aDiscardedQueuedNoteIsJustGone() async throws {
        let box = try outbox()
        try await box.enqueue(note("oops"))
        try await box.enqueue(note("keep"))
        try await box.discard(id: "id-oops")
        #expect(await box.pending.map(\.id) == ["id-keep"])
        try await box.discard(id: "no-such-op")
        #expect(await box.pending.count == 1)
    }

    // MARK: Concurrency and crashes

    @Test func aSecondFlushWhileOneIsRunningDoesNothing() async throws {
        let gate = Gate()
        let server = FakeMastisk(gate: gate)
        let api = MastiskAPI(transport: server)
        let box = try outbox()
        try await box.enqueue(note("a"))

        let first = Task { await box.flush(using: api) }
        await gate.waitForArrival()
        let second = await box.flush(using: api)
        #expect(second.wasAlreadyRunning && second.sent == 0 && second.remaining == 1)

        await gate.open()
        #expect(await first.value.sent == 1)
        #expect(server.requests.count == 1)
    }

    @Test func writesArrivingMidFlushAreSentByThatFlushInOrder() async throws {
        let gate = Gate()
        let server = FakeMastisk(gate: gate)
        let api = MastiskAPI(transport: server)
        let box = try outbox()
        try await box.enqueue(HubOperation(.setTaskChecked(uid: "t-1a2b", checked: true), id: "first"))

        let flush = Task { await box.flush(using: api) }
        await gate.waitForArrival()
        // The first request is in the air. Unchecking now must not rewrite it (it is sent
        // as it was); it queues behind it, and a new note joins the same flush.
        try await box.enqueue(HubOperation(.setTaskChecked(uid: "t-1a2b", checked: false), id: "second"))
        try await box.enqueue(note("late"))
        #expect(await box.pending.map(\.id) == ["first", "second", "id-late"])

        await gate.open()
        let result = await flush.value
        #expect(result.sent == 3 && result.remaining == 0)
        #expect(server.requests.map(\.idempotencyKey) == ["first", "second", "id-late"])
        #expect(server.read { $0.tasks[0].checked } == false)
    }

    @Test func discardingTheOperationInTheAirDoesNotBreakTheFlush() async throws {
        let gate = Gate()
        let server = FakeMastisk(gate: gate)
        let box = try outbox()
        try await box.enqueue(note("a"))
        try await box.enqueue(note("b"))
        let flush = Task { await box.flush(using: MastiskAPI(transport: server)) }
        await gate.waitForArrival()
        try await box.discard(id: "id-a")
        await gate.open()
        let result = await flush.value
        #expect(result.remaining == 0 && result.sent == 1)
        #expect(await box.pending.isEmpty)
        #expect(await box.failed.isEmpty)
    }

    @Test func aCrashMidFlushResendsTheSameOperationWithTheSameKey() async throws {
        let first = FakeMastisk()
        // The request reaches the server, then the process dies before it hears back: modelled
        // by cancelling after the server has the request, which leaves the file untouched.
        let dying = Interceptor(first, after: { _ in throw CancellationError() })
        let box = try outbox()
        try await box.enqueue(note("once"))
        try await box.enqueue(note("twice"))
        let interrupted = await box.flush(using: MastiskAPI(transport: dying))
        #expect(interrupted.stopped == .cancelled && interrupted.sent == 0)
        #expect(first.requests.count == 1)

        // "Restart": a new outbox reads the file, and the next flush repeats that one operation.
        let restarted = try outbox()
        #expect(await restarted.pending.map(\.id) == ["id-once", "id-twice"])
        let second = FakeMastisk()
        let result = await restarted.flush(using: MastiskAPI(transport: second))
        #expect(result.sent == 2 && result.remaining == 0)
        #expect(second.requests.map(\.idempotencyKey) == ["id-once", "id-twice"])
        #expect(first.requests.first?.idempotencyKey == second.requests.first?.idempotencyKey)
        #expect(try await outbox().pending.isEmpty)
    }
}

// MARK: Test helpers

final class Counter: Sendable {
    private let value = Mutex(0)
    /// Returns how many calls came before this one.
    func next() -> Int { value.withLock { defer { $0 += 1 }; return $0 } }
}

/// Wraps a fake to run code around a request: `before` can switch the fake offline,
/// `replace` can answer instead of it, `after` runs once the server has the request.
struct Interceptor: HubTransport {
    var wrapped: FakeMastisk
    var before: @Sendable (HubRequest) -> Void = { _ in }
    var replace: @Sendable (HubRequest) -> HubResponse? = { _ in nil }
    var after: @Sendable (HubRequest) throws -> Void = { _ in }

    init(_ wrapped: FakeMastisk, before: @escaping @Sendable (HubRequest) -> Void) { self.wrapped = wrapped; self.before = before }
    init(_ wrapped: FakeMastisk, replace: @escaping @Sendable (HubRequest) -> HubResponse?) { self.wrapped = wrapped; self.replace = replace }
    init(_ wrapped: FakeMastisk, after: @escaping @Sendable (HubRequest) throws -> Void) { self.wrapped = wrapped; self.after = after }

    func send(_ request: HubRequest) async throws -> HubResponse {
        before(request)
        if let answer = replace(request) { return answer }
        let response = try await wrapped.send(request)
        try after(request)
        return response
    }
}
