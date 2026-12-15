import Foundation
import Testing
@testable import CoreaderKit

/// One conflict version for one file, standing in for iCloud.
private final class OneConflict: FileVersionProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [String: [ConflictVersion]] = [:]
    func add(_ version: ConflictVersion, to file: URL) { lock.withLock { pending[file.path, default: []].append(version) } }
    func unresolvedConflicts(of file: URL) -> [ConflictVersion] { lock.withLock { pending[file.path] ?? [] } }
    func markResolvedAndRemove(_ versions: [ConflictVersion], of file: URL) throws {
        lock.withLock { pending[file.path] = [] }
    }
}

@Suite struct CompanionStorageTests {
    let storage = CompanionStorage(applicationSupport: URL(fileURLWithPath: "/data/Application Support"), caches: URL(fileURLWithPath: "/data/Caches"))

    @Test func userDataGoesToApplicationSupportAndTheCacheToCaches() {
        #expect(storage.outboxFile.path == "/data/Application Support/Coreader/hub-outbox.json")
        #expect(storage.conflictBackups.path.hasPrefix("/data/Application Support/Coreader/"))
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
    let lib = TestLibrary()
    let temp = TempDirectory()

    func hub(_ server: FakeMastisk) throws -> HubStore {
        try HubStore(transport: server, cacheDirectory: temp.url.appendingPathComponent("cache"), outboxFile: temp.url.appendingPathComponent("outbox.json"))
    }

    @Test func aRunMergesLibraryConflictsThenSyncsTheHub() async throws {
        let entry = try lib.add("Dune")
        // Another device finished the book while this one rated it.
        var other = entry.book
        other.status = .read
        other.finishedAt = date("2026-12-14T10:00:00Z")
        let versionFile = temp.url.appendingPathComponent("other-book.json")
        try LibraryJSON.encoder().encode(other).write(to: versionFile)
        let versions = OneConflict()
        versions.add(ConflictVersion(url: versionFile, modified: date("2026-12-14T10:00:00Z"), deviceName: "Mac"), to: entry.metadataURL)

        let server = FakeMastisk()
        let store = try hub(server)
        _ = try await store.addNote("queued while offline")   // reachable: goes straight out
        let sync = CompanionSync(resolver: ConflictResolver(versions: versions))
        let report = await sync.run(library: lib.store, backupRoot: temp.url.appendingPathComponent("backups"), hub: store)

        #expect(report.conflictsMerged == 1 && report.libraryChanged && !report.skipped)
        #expect(report.hub?.isReachable == true && report.hub?.pendingCount == 0)
        let merged = try lib.store.entry(id: entry.id)
        #expect(merged?.book.status == .read)
        #expect(FileManager.default.fileExists(atPath: temp.url.appendingPathComponent("backups").path))
    }

    @Test func aRunWithMastiskDownLeavesTheQueueAndReportsIt() async throws {
        let server = FakeMastisk()
        let store = try hub(server)
        server.setOffline(true)
        let outcome = try await store.addTask(HubTaskDraft(text: "Send invoice"))
        guard case .queued = outcome else { Issue.record("expected queued, got \(outcome)"); return }
        let report = await CompanionSync().run(library: lib.store, backupRoot: temp.url.appendingPathComponent("backups"), hub: store)
        #expect(report.hub?.isReachable == false && report.hub?.pendingCount == 1 && !report.libraryChanged)
        // Back online: the next run sends it.
        server.setOffline(false)
        let again = await CompanionSync().run(library: nil, backupRoot: temp.url, hub: store)
        #expect(again.hub?.pendingCount == 0 && server.read { $0.tasks.count } == 2)
    }

    @Test func aRunWithNeitherLibraryNorHubIsEmpty() async {
        let report = await CompanionSync().run(library: nil, backupRoot: temp.url, hub: nil)
        #expect(report == CompanionSync.Report() && !report.libraryChanged)
    }

    @Test func aSecondRunWhileOneIsGoingIsDropped() async throws {
        let gate = Gate()
        let store = try hub(FakeMastisk(gate: gate))
        let sync = CompanionSync()
        let first = Task { await sync.run(library: nil, backupRoot: temp.url, hub: store) }
        await gate.waitForArrival()
        let second = await sync.run(library: nil, backupRoot: temp.url, hub: store)
        #expect(second.skipped)
        await gate.open()
        let finished = await first.value
        #expect(!finished.skipped)
    }
}
