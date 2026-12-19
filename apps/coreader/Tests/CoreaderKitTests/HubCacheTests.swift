import Foundation
import Testing
@testable import CoreaderKit

@Suite struct HubCacheTests {
    @Test func missThenHitWithTheTimeItWasFetched() {
        let temp = TempDirectory()
        let cache = HubCache(directory: temp.url.appendingPathComponent("cache"), now: { date("2026-12-15T10:00:00Z") })
        #expect(cache.read("notes") == nil)
        cache.write("notes", body: Data(HubJSON.notes.utf8))
        let entry = cache.read("notes")
        #expect(entry?.body == Data(HubJSON.notes.utf8))
        #expect(entry?.fetchedAt == date("2026-12-15T10:00:00Z"))
        // The next write replaces it.
        cache.write("notes", body: Data("[]".utf8))
        #expect(cache.read("notes")?.body == Data("[]".utf8))
    }

    @Test func aCorruptEntryReadsAsAMissAndIsDeleted() throws {
        let temp = TempDirectory()
        let directory = temp.url.appendingPathComponent("cache")
        let cache = HubCache(directory: directory)
        cache.write("tasks", body: Data("[]".utf8))
        let file = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        try Data("{ not json".utf8).write(to: file)
        #expect(cache.read("tasks") == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func keysAreSafeFileNamesAndRemovalIsScoped() throws {
        let temp = TempDirectory()
        let directory = temp.url.appendingPathComponent("cache")
        let cache = HubCache(directory: directory)
        cache.write("article/../x", body: Data("1".utf8))
        cache.write("digest", body: Data("2".utf8))
        let stray = temp.file("cache/README.txt", "not mine")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".json") }.count == 2)
        #expect(!FileManager.default.fileExists(atPath: temp.url.appendingPathComponent("x.json").path))

        cache.remove("digest")
        #expect(cache.read("digest") == nil && cache.read("article/../x") != nil)
        cache.removeAll()
        #expect(cache.read("article/../x") == nil)
        #expect(FileManager.default.fileExists(atPath: stray.path))
    }

    @Test func pruneKeepsTheNewestEntriesOfOneKindOfKey() throws {
        let temp = TempDirectory()
        let directory = temp.url.appendingPathComponent("cache")
        let clock = TestClock()
        let cache = HubCache(directory: directory, now: { clock.now })
        for (day, id) in [("01", "a"), ("04", "b"), ("02", "c"), ("05", "d"), ("03", "e")] {
            clock.set("2026-12-\(day)T10:00:00Z")
            cache.write("article:\(id)", body: Data(id.utf8))
        }
        clock.set("2026-11-01T10:00:00Z")
        cache.write("digest", body: Data("old but not an article".utf8))
        try Data("{ torn".utf8).write(to: directory.appendingPathComponent("article%3Abroken.json"))

        cache.prune(keepingNewest: 2, keysWithPrefix: "article:")
        let kept = ["a", "b", "c", "d", "e"].filter { cache.read("article:\($0)") != nil }
        #expect(kept == ["b", "d"])
        #expect(cache.read("digest") != nil)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("article%3Abroken.json").path))

        cache.prune(keepingNewest: 0)
        #expect(cache.read("digest") == nil && cache.read("article:d") == nil)
    }

    @Test func anEmptyOrMissingFolderIsJustAnEmptyCache() {
        let cache = HubCache(directory: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/cache"))
        #expect(cache.read("anything") == nil)
        cache.removeAll()
        cache.remove("anything")
    }
}
