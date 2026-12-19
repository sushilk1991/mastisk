import Foundation
import Testing
@testable import CoreaderKit

@Suite struct CompanionStorageTests {
    let storage = CompanionStorage(applicationSupport: URL(fileURLWithPath: "/data/Application Support"), caches: URL(fileURLWithPath: "/data/Caches"))

    @Test func userDataGoesToApplicationSupportAndTheCacheToCaches() {
        #expect(storage.outboxFile.path == "/data/Application Support/Coreader/hub-outbox.json")
        #expect(storage.conflictBackups.path.hasPrefix("/data/Application Support/Coreader/"))
        #expect(storage.libraryRoot.path == "/data/Application Support/Coreader/Library")
        #expect(storage.librarySyncState.path == "/data/Application Support/Coreader/library-sync.json")
        // The mirror's state is never inside the mirror, or it would be synced as a library file.
        #expect(!storage.librarySyncState.path.hasPrefix(storage.libraryRoot.path + "/"))
        #expect(storage.hubCache(for: URL(string: "https://mini.example.ts.net:8443")!).path.hasPrefix("/data/Caches/Coreader/hub/"))
    }

    @Test func eachServerGetsItsOwnCacheFolder() {
        let a = storage.hubCache(for: URL(string: "https://mini.example.ts.net:8443")!)
        let b = storage.hubCache(for: URL(string: "https://mini.example.ts.net")!)
        let c = storage.hubCache(for: URL(string: "https://other.example.ts.net:8443")!)
        #expect(Set([a, b, c]).count == 3)
        #expect(a == storage.hubCache(for: URL(string: "https://mini.example.ts.net:8443/")!) || a.lastPathComponent == "mini-example-ts-net-8443")
    }

    @Test func theStandardLocationsAreRealFolders() {
        let standard = CompanionStorage.standard()
        #expect(standard.applicationSupport != standard.caches)
    }
}

@Suite struct CompanionSyncTests {
    let temp = TempDirectory()

    func hub(_ server: FakeMastisk) throws -> HubStore {
        try HubStore(transport: server, cacheDirectory: temp.url.appendingPathComponent("cache"), outboxFile: temp.url.appendingPathComponent("outbox.json"))
    }

    @Test func aRunWithMastiskDownLeavesTheQueueAndReportsIt() async throws {
        let server = FakeMastisk()
        let store = try hub(server)
        server.setOffline(true)
        let outcome = try await store.addTask(HubTaskDraft(text: "Send invoice"))
        guard case .queued = outcome else { Issue.record("expected queued, got \(outcome)"); return }
        let report = await CompanionSync().run(hub: store)
        #expect(report.hub?.isReachable == false && report.hub?.pendingCount == 1)
        // Back online: the next run sends it.
        server.setOffline(false)
        let again = await CompanionSync().run(hub: store)
        #expect(again.hub?.pendingCount == 0 && server.read { $0.tasks.count } == 2)
    }

    @Test func aRunWithoutAHubIsEmpty() async {
        let report = await CompanionSync().run(hub: nil)
        #expect(report == CompanionSync.Report())
    }

    @Test func aSecondRunWhileOneIsGoingIsDropped() async throws {
        let gate = Gate()
        let store = try hub(FakeMastisk(gate: gate))
        let sync = CompanionSync()
        let first = Task { await sync.run(hub: store) }
        await gate.waitForArrival()
        let second = await sync.run(hub: store)
        #expect(second.skipped)
        await gate.open()
        let finished = await first.value
        #expect(!finished.skipped)
    }
}
