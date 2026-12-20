import Foundation
import Testing
@testable import CoreaderKit

@Suite("Library mirror ownership")
struct MirrorOwnerTests {
    @Test func theSameServerWrittenTwoWaysIsOneKey() {
        let a = MirrorOwner.key(for: URL(string: "https://Mac.example.ts.net:443/")!)
        let b = MirrorOwner.key(for: URL(string: "https://mac.example.ts.net")!)
        #expect(a == b)
        #expect(MirrorOwner.key(for: URL(string: "https://mac.example.ts.net:8443")!) != a)
    }

    @Test func aFirstOrSameServerKeepsTheMirror() async {
        let key = MirrorOwner.key(for: URL(string: "https://a.example")!)
        #expect(await MirrorOwner.decide(stored: nil, current: key, pending: { 9 }) == .keep(remember: true))
        #expect(await MirrorOwner.decide(stored: key, current: key, pending: { 9 }) == .keep(remember: false))
    }

    @Test func aDifferentServerResetsOnlyWhenNothingIsUnsent() async {
        let old = MirrorOwner.key(for: URL(string: "https://a.example")!)
        let new = MirrorOwner.key(for: URL(string: "https://b.example")!)
        #expect(await MirrorOwner.decide(stored: old, current: new, pending: { 0 }) == .reset)
        #expect(await MirrorOwner.decide(stored: old, current: new, pending: { 3 }) == .ask(pending: 3))
    }

    @Test func resettingEmptiesTheMirrorAndKeepsUserData() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("mirror-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let storage = CompanionStorage(applicationSupport: base, caches: base)
        let book = storage.libraryRoot.appendingPathComponent("Books/test-book", isDirectory: true)
        try FileManager.default.createDirectory(at: book, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: book.appendingPathComponent("notes.md"))
        try Data("{}".utf8).write(to: storage.librarySyncState)
        try FileManager.default.createDirectory(at: storage.conflictBackups, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: storage.outboxFile)

        try storage.resetLibraryMirror()

        #expect(!FileManager.default.fileExists(atPath: book.path))
        #expect(!FileManager.default.fileExists(atPath: storage.librarySyncState.path))
        #expect(FileManager.default.fileExists(atPath: storage.libraryRoot.appendingPathComponent("Books").path))
        #expect(FileManager.default.fileExists(atPath: storage.outboxFile.path))
        #expect(FileManager.default.fileExists(atPath: storage.conflictBackups.path))
    }
}
