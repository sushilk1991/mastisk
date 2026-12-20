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

    static let tailnetIP = URL(string: "https://100.64.0.10:5555")!
    static let tailnetName = URL(string: "https://mac.example.ts.net:8443")!
    static let other = URL(string: "https://b.example")!

    @Test func aFirstServerIsRecordedAndTheSameOneKeepsTheMirror() async {
        let url = Self.tailnetName
        let owner = MirrorOwner.Owner(url: url, instanceID: "abc")
        #expect(await MirrorOwner.decide(stored: nil, url: url, lookup: .id("abc"), pending: { 9 }) == .keep(update: owner))
        #expect(await MirrorOwner.decide(stored: owner, url: url, lookup: .id("abc"), pending: { 9 }) == .keep(update: nil))
    }

    @Test func theSameDaemonUnderAnotherAddressKeepsTheMirror() async {
        let stored = MirrorOwner.Owner(url: Self.tailnetIP, instanceID: "abc")
        let moved = await MirrorOwner.decide(stored: stored, url: Self.tailnetName, lookup: .id("abc"), pending: { 9 })
        // Kept, with the new address remembered; nothing was wiped or asked.
        #expect(moved == .keep(update: MirrorOwner.Owner(url: Self.tailnetName, instanceID: "abc")))
        // And back again: still the same one.
        let back = await MirrorOwner.decide(stored: MirrorOwner.Owner(url: Self.tailnetName, instanceID: "abc"),
                                            url: Self.tailnetIP, lookup: .id("abc"), pending: { 9 })
        #expect(back == .keep(update: MirrorOwner.Owner(url: Self.tailnetIP, instanceID: "abc")))
    }

    @Test func aMirrorRecordedByAddressIsUpgradedToTheIdWhenTheAddressMatches() async {
        let legacy = MirrorOwner.Owner(url: Self.tailnetName, instanceID: nil)
        #expect(await MirrorOwner.decide(stored: legacy, url: Self.tailnetName, lookup: .id("abc"), pending: { 9 })
                == .keep(update: MirrorOwner.Owner(url: Self.tailnetName, instanceID: "abc")))
        #expect(await MirrorOwner.decide(stored: legacy, url: Self.tailnetName, lookup: .noID, pending: { 9 }) == .keep(update: nil))
    }

    @Test func aDaemonThatDoesNotSayWhoItIsNeverLosesTheIdWeKnow() async {
        let stored = MirrorOwner.Owner(url: Self.tailnetName, instanceID: "abc")
        #expect(await MirrorOwner.decide(stored: stored, url: Self.tailnetName, lookup: .unreachable, pending: { 9 }) == .keep(update: nil))
        #expect(await MirrorOwner.decide(stored: stored, url: Self.tailnetName, lookup: .noID, pending: { 9 }) == .keep(update: nil))
    }

    @Test func anotherDaemonResetsOnlyWhenNothingIsUnsent() async {
        let stored = MirrorOwner.Owner(url: Self.tailnetIP, instanceID: "abc")
        #expect(await MirrorOwner.decide(stored: stored, url: Self.other, lookup: .id("xyz"), pending: { 0 }) == .reset)
        #expect(await MirrorOwner.decide(stored: stored, url: Self.other, lookup: .id("xyz"), pending: { 3 }) == .ask(pending: 3))
        // A fresh daemon that took over the old address is another server too.
        #expect(await MirrorOwner.decide(stored: stored, url: Self.tailnetIP, lookup: .id("xyz"), pending: { 0 }) == .reset)
        // Two servers told apart by address when neither side has an id.
        let legacy = MirrorOwner.Owner(url: Self.tailnetIP, instanceID: nil)
        #expect(await MirrorOwner.decide(stored: legacy, url: Self.other, lookup: .noID, pending: { 0 }) == .reset)
    }

    @Test func aNewAddressThatDoesNotAnswerIsNotAGuessToWipeOn() async {
        let stored = MirrorOwner.Owner(url: Self.tailnetIP, instanceID: "abc")
        #expect(await MirrorOwner.decide(stored: stored, url: Self.tailnetName, lookup: .unreachable, pending: { 0 }) == .later)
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
