import Foundation
import Synchronization
import Testing
@testable import CoreaderKit

final class TestClock: Sendable {
    private let value = Mutex(date("2026-12-15T10:00:00Z"))
    var now: Date { value.withLock { $0 } }
    func set(_ iso: String) { value.withLock { $0 = date(iso) } }
}

@Suite struct HubStoreTests {
    let temp = TempDirectory()
    let clock = TestClock()
    var cacheDirectory: URL { temp.url.appendingPathComponent("cache") }
    var outboxFile: URL { temp.url.appendingPathComponent("outbox.json") }

    /// A store over a fresh fake server; calling it again simulates restarting the app.
    func makeStore(_ server: any HubTransport) throws -> HubStore {
        let clock = clock
        return HubStore(api: MastiskAPI(transport: server),
                        cache: HubCache(directory: cacheDirectory, now: { clock.now }),
                        outbox: try HubOutbox(fileURL: outboxFile, now: { clock.now }),
                        now: { clock.now })
    }

    // MARK: Reads

    @Test func refreshFetchesCachesAndReportsFresh() async throws {
        let store = try makeStore(FakeMastisk())
        let digest = try await store.refreshDigest()
        #expect(digest.value.isoDate == "2026-12-15" && digest.fetchedAt == clock.now && !digest.isOffline)
        let notes = try await store.refreshNotes()
        #expect(notes.value.map(\.text) == ["Buy milk"] && notes.value.allSatisfy { !$0.isPending })
        let tasks = try await store.refreshTasks()
        #expect(tasks.value.map(\.task.uid) == ["t-1a2b"])
        let articles = try await store.refreshArticles()
        #expect(articles.value.map(\.id) == ["agent-skill-composition"])

        let status = await store.status()
        #expect(status.isReachable == true && status.lastSync == clock.now && status.pendingCount == 0 && status.failedCount == 0)
    }

    @Test func offlineShowsTheCacheWithItsAgeEvenAfterARestart() async throws {
        let server = FakeMastisk()
        let online = try makeStore(server)
        _ = try await online.refreshNotes()
        _ = try await online.refreshTasks()
        _ = try await online.refreshDigest()
        let fetched = clock.now

        clock.set("2026-12-15T18:00:00Z")
        server.setOffline(true)
        let offline = try await online.refreshNotes()
        #expect(offline.isOffline && offline.fetchedAt == fetched && offline.value.map(\.text) == ["Buy milk"])
        #expect(await online.status().isReachable == false)

        // A new run of the app, still offline: cached() answers at once, with the age.
        let restarted = try makeStore(server)
        let cachedTasks = try #require(await restarted.cachedTasks())
        #expect(cachedTasks.fetchedAt == fetched && cachedTasks.value.map(\.task.uid) == ["t-1a2b"])
        let cachedDigest = try #require(await restarted.cachedDigest())
        #expect(cachedDigest.fetchedAt == fetched)
        #expect(await restarted.cachedArticles() == nil)
        #expect(server.requests.filter { $0.path == "/api/tasks" }.count == 1)

        // Nothing cached and nothing reachable is an error, not an empty list.
        await #expect(throws: HubError.unreachable("offline")) { try await restarted.refreshArticles() }
    }

    @Test func aServerErrorIsAnErrorNotOffline() async throws {
        let server = FakeMastisk()
        let store = try makeStore(server)
        _ = try await store.refreshDigest()
        server.mutate { $0.canned["GET /api/digest"] = .json(500, "boom") }
        await #expect(throws: HubError.http(status: 500, message: "internal server error")) { try await store.refreshDigest() }
        #expect(await store.status().isReachable == true)
    }

    @Test func anUnreadableCacheEntryIsAMiss() async throws {
        let server = FakeMastisk()
        _ = try await makeStore(server).refreshDigest()
        for file in try FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            try Data("garbage".utf8).write(to: file)
        }
        #expect(try await makeStore(server).cachedDigest() == nil)
    }

    // MARK: Articles and journal, offline

    @Test func anArticleReadOnlineIsCachedAndReadableOffline() async throws {
        let server = FakeMastisk()
        let store = try makeStore(server)
        #expect(await store.cachedArticle(id: "a1") == nil)
        let fresh = try await store.refreshArticle(id: "a1")
        #expect(!fresh.isOffline && fresh.fetchedAt == clock.now && fresh.value.title == "Article a1")
        #expect(await store.cachedArticle(id: "a1")?.value == fresh.value)

        clock.set("2026-12-15T18:00:00Z")
        server.setOffline(true)
        let offline = try await store.refreshArticle(id: "a1")
        #expect(offline.isOffline && offline.value == fresh.value && offline.fetchedAt == fresh.fetchedAt)

        // Survives a restart, and is per id.
        let restarted = try makeStore(server)
        #expect(await restarted.cachedArticle(id: "a1")?.value.bodyMarkdown == "# a1")
        #expect(await restarted.cachedArticle(id: "a2") == nil)
        await #expect(throws: HubError.unreachable("offline")) { try await restarted.refreshArticle(id: "a2") }
    }

    @Test func aJournalDayCachesTheSameWay() async throws {
        let server = FakeMastisk()
        let store = try makeStore(server)
        let fresh = try await store.refreshJournalDay("2026-12-15")
        #expect(fresh.value.sections["Log"] == "- 09:00 coffee")
        server.setOffline(true)
        let offline = try await store.refreshJournalDay("2026-12-15")
        #expect(offline.isOffline && offline.value == fresh.value)
        #expect(await store.cachedJournalDay("2026-12-14") == nil)
    }

    @Test func prefetchStoresOnlyTheMissingArticles() async throws {
        let server = FakeMastisk()
        server.mutate { $0.canned["GET /api/digest"] = .json(HubJSON.digest(articles: ["a", "b", "c", "d"])) }
        let store = try makeStore(server)
        #expect(await store.prefetchDigestArticles() == 0)   // no digest yet: nothing to do
        #expect(server.requests.isEmpty)

        _ = try await store.refreshDigest()
        _ = try await store.refreshArticle(id: "b")
        #expect(await store.prefetchDigestArticles() == 3)
        let fetched = server.requests.filter { $0.path.hasPrefix("/api/articles/") }.map(\.path)
        #expect(fetched == ["/api/articles/b", "/api/articles/a", "/api/articles/c", "/api/articles/d"])
        for id in ["a", "b", "c", "d"] { #expect(await store.cachedArticle(id: id) != nil) }

        // Everything is cached now, so a second call asks for nothing.
        let before = server.requests.count
        #expect(await store.prefetchDigestArticles() == 0)
        #expect(server.requests.count == before)
    }

    @Test func prefetchHonoursItsLimitAndSkipsArticlesThatFail() async throws {
        let server = FakeMastisk()
        server.mutate { $0.canned["GET /api/digest"] = .json(HubJSON.digest(articles: ["gone-1", "a", "b", "c"])) }
        let store = try makeStore(server)
        _ = try await store.refreshDigest()
        // Only the first three threads count; the first of them no longer exists.
        #expect(await store.prefetchDigestArticles(limit: 3) == 2)
        #expect(await store.cachedArticle(id: "gone-1") == nil)
        #expect(await store.cachedArticle(id: "c") == nil)
    }

    @Test func prefetchStopsQuietlyAtTheFirstUnreachable() async throws {
        let server = FakeMastisk()
        server.mutate { $0.canned["GET /api/digest"] = .json(HubJSON.digest(articles: ["a", "b", "c"])) }
        let dropping = Interceptor(server, before: { request in
            if request.path == "/api/articles/b" { server.setOffline(true) }
        })
        let store = try makeStore(dropping)
        _ = try await store.refreshDigest()

        #expect(await store.prefetchDigestArticles() == 1)
        #expect(await store.cachedArticle(id: "a") != nil)
        #expect(await store.cachedArticle(id: "b") == nil)
        #expect(server.requests.filter { $0.path.hasPrefix("/api/articles/") }.map(\.path) == ["/api/articles/a", "/api/articles/b"])
        #expect(await store.status().isReachable == false)
    }

    @Test func prefetchKeepsOnlyTheNewest200Articles() async throws {
        let server = FakeMastisk()
        server.mutate { $0.canned["GET /api/digest"] = .json(HubJSON.digest(articles: ["fresh"])) }
        let store = try makeStore(server)
        _ = try await store.refreshDigest()
        let cache = HubCache(directory: cacheDirectory, now: { date("2026-12-01T00:00:00Z") })
        for number in 0..<200 { cache.write("article:old-\(number)", body: Data(HubJSON.article(id: "old-\(number)").utf8)) }
        cache.write("notes", body: Data("[]".utf8))

        clock.set("2026-12-15T12:00:00Z")
        #expect(await store.prefetchDigestArticles() == 1)
        let files = try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path)
        #expect(files.filter { $0.hasPrefix("article%3A") }.count == 200)
        #expect(files.contains("article%3Afresh.json") && files.contains("notes.json") && files.contains("digest.json"))
    }

    // MARK: Optimistic overlay

    @Test func queuedWritesShowImmediatelyAndAreFlaggedPending() async throws {
        let server = FakeMastisk()
        let store = try makeStore(server)
        _ = try await store.refreshNotes()
        _ = try await store.refreshTasks()
        server.setOffline(true)

        // The first write finds out the server is gone; the rest do not wait for it.
        let first = try await store.addNote("Call Anna")
        let queued = try #require(await store.pendingOperations().first)
        #expect(first == .queued(operationID: queued.id))
        let attempts = server.requests.count
        _ = try await store.quickCapture("pick up parcel tomorrow")
        _ = try await store.setTaskChecked(uid: "t-1a2b", true)
        _ = try await store.patchTask(uid: "t-1a2b", HubTaskPatch(due: .clear, priority: .set("low")))
        _ = try await store.deleteNote(id: 12)
        _ = try await store.addTask(HubTaskDraft(text: "Water plants", due: "2026-12-17"))
        #expect(server.requests.count == attempts)

        let notes = try #require(await store.cachedNotes())
        #expect(notes.value.map(\.text) == ["pick up parcel tomorrow", "Call Anna"])
        #expect(notes.value.allSatisfy(\.isPending) && notes.value.allSatisfy { $0.note == nil })
        #expect(notes.isOffline)

        let tasks = try #require(await store.cachedTasks()).value
        #expect(tasks.map(\.task.text) == ["Water plants", "Send invoice"])
        #expect(tasks[0].isPending && tasks[0].task.uid.hasPrefix("pending-") && tasks[0].task.due == "2026-12-17")
        #expect(tasks[1].isPending && tasks[1].task.checked && tasks[1].task.status == "done")
        #expect(tasks[1].task.due == nil && tasks[1].task.priority == "low")

        let status = await store.status()
        #expect(status.pendingCount == 6 && status.failedCount == 0 && status.isReachable == false)
    }

    @Test func aFreshStartWithOnlyQueuedWritesStillShowsThem() async throws {
        let server = FakeMastisk()
        server.setOffline(true)
        let store = try makeStore(server)
        #expect(await store.cachedNotes() == nil)
        _ = try await store.addNote("first thought")
        let notes = try #require(await store.cachedNotes())
        #expect(notes.fetchedAt == nil && notes.value.map(\.text) == ["first thought"])
    }

    // MARK: Writes

    @Test func anOnlineWriteIsDoneAndTheListIncludesIt() async throws {
        let server = FakeMastisk()
        let store = try makeStore(server)
        _ = try await store.refreshNotes()
        #expect(try await store.addNote("Buy bread") == .done)

        let notes = try #require(await store.cachedNotes())
        #expect(notes.value.map(\.text) == ["Buy bread", "Buy milk"] && notes.value.allSatisfy { !$0.isPending })
        let post = try #require(server.requests(.post, "/api/notes").first)
        #expect(post.idempotencyKey != nil)
        #expect(await store.status().pendingCount == 0)
    }

    @Test func writeOfflineThenSyncNowDeliversOnceAndClearsThePending() async throws {
        let server = FakeMastisk()
        let store = try makeStore(server)
        _ = try await store.refreshNotes()
        server.setOffline(true)
        let outcome = try await store.addNote("Buy bread")
        guard case .queued(let operationID) = outcome else { Issue.record("expected queued, got \(outcome)"); return }
        #expect(await store.status().pendingCount == 1)

        // Back online. The store does not know yet, and says so rather than guessing.
        server.setOffline(false)
        clock.set("2026-12-15T11:00:00Z")
        let status = await store.syncNow()
        #expect(status.pendingCount == 0 && status.isReachable == true && status.lastSync == clock.now)

        let posts = server.requests(.post, "/api/notes")
        #expect(posts.count == 2)   // the failed attempt, then the delivery
        #expect(posts.last?.idempotencyKey == operationID)
        #expect(server.read { $0.notes.map(\.text) } == ["Buy bread", "Buy milk"])
        let notes = try #require(await store.cachedNotes())
        #expect(notes.value.map(\.text) == ["Buy bread", "Buy milk"] && !notes.isOffline && notes.value.allSatisfy { !$0.isPending })
    }

    @Test func syncNowWhileOfflineChangesNothing() async throws {
        let server = FakeMastisk()
        let store = try makeStore(server)
        server.setOffline(true)
        _ = try await store.setTaskChecked(uid: "t-1a2b", true)
        let before = server.requests.count
        let status = await store.syncNow()
        #expect(status.pendingCount == 1 && status.isReachable == false)
        // One probe to flush; the refreshes are skipped because they would only repeat it.
        #expect(server.requests.count == before + 1)
    }

    @Test func syncNowWithNothingQueuedWhileOfflineIsNotASync() async throws {
        let server = FakeMastisk()
        let store = try makeStore(server)
        server.setOffline(true)
        let status = await store.syncNow()
        // An empty queue sends nothing, so it proves nothing: the refreshes find out.
        #expect(status.isReachable == false && status.lastSync == nil && status.pendingCount == 0)
    }

    @Test func aSyncThatOnlyRefreshesStillCountsAsContact() async throws {
        let server = FakeMastisk()
        let store = try makeStore(server)
        let status = await store.syncNow()
        #expect(status.isReachable == true && status.lastSync == clock.now)
    }

    @Test func aRefusedWriteIsReportedAndKeptForAPersonToDecide() async throws {
        let server = FakeMastisk()
        server.mutate { $0.rejectWrites = 422 }
        let store = try makeStore(server)
        let outcome = try await store.addNote(" ")
        #expect(outcome == .rejected(status: 422, message: "text must be non-blank"))
        var status = await store.status()
        #expect(status.pendingCount == 0 && status.failedCount == 1)

        let failed = try #require(await store.failedOperations().first)
        try await store.discard(operationID: failed.id)
        status = await store.status()
        #expect(status.failedCount == 0)
    }

    @Test func aLaterWriteNeverOvertakesAnEarlierQueuedOne() async throws {
        let server = FakeMastisk()
        let store = try makeStore(server)
        server.setOffline(true)
        _ = try await store.addNote("first")
        _ = try await store.deleteNote(id: 12)
        server.setOffline(false)

        // The store still believes the server is down, so this queues behind the others.
        let second = try await store.addNote("second")
        #expect(second == .queued(operationID: await store.pendingOperations()[2].id))
        await store.syncNow()
        let posts = server.requests.filter { $0.method == .post && $0.path == "/api/notes" && $0.idempotencyKey != nil }
        let delivered = posts.compactMap { $0.body.flatMap { String(data: $0, encoding: .utf8) } }.suffix(2)
        #expect(delivered.first?.contains("first") == true && delivered.last?.contains("second") == true)
        #expect(await store.status().pendingCount == 0)
    }

    @Test func checkingAndUncheckingWhileOfflineSendsOnlyTheLastState() async throws {
        let server = FakeMastisk()
        let store = try makeStore(server)
        server.setOffline(true)
        _ = try await store.setTaskChecked(uid: "t-1a2b", true)
        _ = try await store.setTaskChecked(uid: "t-1a2b", false)
        _ = try await store.setTaskChecked(uid: "t-1a2b", true)
        #expect(await store.pendingOperations().count == 1)
        server.setOffline(false)
        let before = server.requests(.patch, "/api/tasks/t-1a2b").count
        await store.syncNow()
        #expect(server.requests(.patch, "/api/tasks/t-1a2b").count == before + 1)
        #expect(server.read { $0.tasks[0].checked } == true)
    }

    // MARK: Start-up

    @Test func anUnreadableQueueFileIsSurfacedInTheStatus() async throws {
        _ = temp.file("outbox.json", "not json at all")
        let store = try HubStore(transport: FakeMastisk(), cacheDirectory: cacheDirectory, outboxFile: outboxFile)
        let status = await store.status()
        let backup = try #require(status.outboxRecoveredFrom)
        #expect(try String(contentsOf: backup, encoding: .utf8) == "not json at all")
        #expect(status.pendingCount == 0 && status.isReachable == nil && status.lastSync == nil)
    }
}
