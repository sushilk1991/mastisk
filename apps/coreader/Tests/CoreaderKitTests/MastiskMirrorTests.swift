import Foundation
import Testing
@testable import CoreaderKit

@Suite("MastiskMirror")
struct MastiskMirrorTests {
    let support = URL(fileURLWithPath: "/tmp/support", isDirectory: true)

    @Test func mirrorIsOneFolderPerServerAndPort() {
        let a = URL(string: "https://anvitis-mac-mini.tailnet.ts.net:8444")!
        let b = URL(string: "https://anvitis-mac-mini.tailnet.ts.net")!
        #expect(MastiskMirror.root(for: a, support: support).path == "/tmp/support/Mirror/anvitis-mac-mini.tailnet.ts.net-8444")
        #expect(MastiskMirror.root(for: b, support: support).lastPathComponent == "anvitis-mac-mini.tailnet.ts.net-443")
        #expect(MastiskMirror.stateFile(for: a, support: support).path == "/tmp/support/Mirror/anvitis-mac-mini.tailnet.ts.net-8444.sync.json")
    }

    @Test func displayNameIsTheShortMachineName() {
        #expect(MastiskMirror.displayName(of: URL(string: "https://anvitis-mac-mini.tailnet.ts.net:8444")!) == "anvitis-mac-mini")
        #expect(MastiskMirror.displayName(of: URL(string: "http://127.0.0.1:5555")!) == "this Mac")
    }

    @Test func configKeepsTheMastiskChoiceAndTheMacFolder() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("config.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let server = URL(string: "https://host.example:8444")!
        try LibraryConfig(libraryRoot: URL(fileURLWithPath: "/tmp/Coreader"), mastiskLibrary: server).save(to: file)
        let loaded = LibraryConfig.load(from: file)
        #expect(loaded.mastiskLibrary == server)
        #expect(loaded.libraryRoot.path == "/tmp/Coreader")
        // An older config without the key is "This Mac".
        try LibraryConfig(libraryRoot: URL(fileURLWithPath: "/tmp/Coreader")).save(to: file)
        #expect(LibraryConfig.load(from: file).mastiskLibrary == nil)
        #expect(!String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("mastiskLibrary"))
    }
}
