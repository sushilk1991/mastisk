import Foundation
import Testing
@testable import CoreaderKit

@Suite struct HubLinkTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hublink-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func writesThenReadsTheAddress() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let address = URL(string: "https://desk.example.ts.net:8443")!
        #expect(try HubLink.write(address, toLibrary: root))
        #expect(HubLink.read(fromLibrary: root)?.mastiskURL == address)
    }

    @Test func anUnchangedAddressIsNotWrittenAgain() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let address = URL(string: "https://desk.example.ts.net:8443")!
        try HubLink.write(address, toLibrary: root, now: Date(timeIntervalSince1970: 1_700_000_000))
        let before = try Data(contentsOf: HubLink.fileURL(inLibrary: root))
        #expect(try HubLink.write(address, toLibrary: root) == false)
        #expect(try Data(contentsOf: HubLink.fileURL(inLibrary: root)) == before)
        #expect(try HubLink.write(URL(string: "https://other.example.ts.net")!, toLibrary: root))
    }

    @Test(arguments: ["http://127.0.0.1:5555", "http://localhost:5555", "file:///tmp/x", "https://user:secret@desk.example.ts.net", "coreader://open"])
    func addressesOtherDevicesCannotUseAreNeverShared(_ text: String) throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try HubLink.write(URL(string: text)!, toLibrary: root) == false)
        #expect(!FileManager.default.fileExists(atPath: HubLink.fileURL(inLibrary: root).path))
    }

    @Test func aMissingOrForeignFileReadsAsNothing() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(HubLink.read(fromLibrary: root) == nil)
        try Data("not json".utf8).write(to: HubLink.fileURL(inLibrary: root))
        #expect(HubLink.read(fromLibrary: root) == nil)
        try Data(#"{"mastiskURL":"http://127.0.0.1:5555","updated":"2026-12-01T00:00:00Z"}"#.utf8).write(to: HubLink.fileURL(inLibrary: root))
        #expect(HubLink.read(fromLibrary: root) == nil)
    }
}
