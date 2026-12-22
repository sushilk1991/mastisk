#if os(macOS)
import Foundation
import Testing
@testable import CoreaderKit

@Suite struct BookFinderTests {
    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("finder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, _ path: String, in home: URL) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test func findsBooksAndLeavesTheRest() async throws {
        let home = try temporary()
        defer { try? FileManager.default.removeItem(at: home) }
        try write("one", "Downloads/It's a \"book\" $HOME.epub", in: home)
        try write("four", "Downloads/Deep/er/Paper.PDF", in: home)
        for other in ["Downloads/photo.jpg", "Downloads/.hidden/x.pdf", "Downloads/CoReader/Books/a/a.epub", "Downloads/Some.app/help.pdf"] {
            try write("x", other, in: home)
        }
        let finder = BookFinder(home: home)
        let found = try await finder.find(in: .downloads)
        #expect(Set(found.map(\.name)) == ["It's a \"book\" $HOME", "Paper"])
        let paper = try #require(found.first { $0.format == .pdf })
        #expect(paper.folder == "Deep/er" && paper.size == 4 && paper.downloaded)

        let book = try #require(found.first { $0.format == .epub })
        let target = try temporary()
        defer { try? FileManager.default.removeItem(at: target) }
        let copy = try await finder.fetch(book, to: target)
        #expect(copy.lastPathComponent == book.fileName)
        #expect(try String(contentsOf: copy, encoding: .utf8) == "one")
        // A file that is not the size it was listed with is refused.
        var grown = book
        grown.size = 99
        await #expect(throws: BookFinderError.self) { try await finder.fetch(grown, to: target) }
    }

    @Test func anEmptyFolderHasNothingAndAMissingOneSaysSo() async throws {
        let home = try temporary()
        defer { try? FileManager.default.removeItem(at: home) }
        await #expect(throws: BookFinderError.noFolder) { try await BookFinder(home: home).find(in: .downloads) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        #expect(try await BookFinder(home: home).find(in: .downloads).isEmpty)
    }

    @Test func filesStillInICloudAreMarked() {
        let listing = "/h/D\n10\t1700000000\t1073741824\t/h/D/a.epub\n10\t1800000000\t0\t/h/D/sub/b.pdf\nnoise\n"
        let found = BookFinder.parse(Data(listing.utf8))
        #expect(found.map(\.name) == ["b", "a"])
        #expect(found.map(\.downloaded) == [true, false])
    }

    @Test func refusedAndSilentMacsAreToldApart() async throws {
        let folder = try temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        func finder(_ says: String) throws -> BookFinder {
            let ssh = folder.appendingPathComponent(UUID().uuidString)
            try Data("#!/bin/sh\ncat >/dev/null\necho '\(says)' >&2\nexit 255\n".utf8).write(to: ssh)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
            return try #require(BookFinder(mac: OtherMac(name: "Mini", host: "mini"), user: "sam", ssh: ssh))
        }
        await #expect(throws: BookFinderError.signIn) { try await finder("sam@mini: Permission denied (publickey).").find(in: .downloads) }
        await #expect(throws: BookFinderError.unreachable) { try await finder("connect to host mini port 22: Operation timed out").find(in: .downloads) }
    }

    @Test func onlyMacsThatAreOnlineAndSafeNamesAreOffered() {
        let status = """
        {"Self":{"HostName":"Me","DNSName":"me.t.ts.net.","OS":"macOS","Online":true},"Peer":{
        "a":{"HostName":"Mini","DNSName":"mini.t.ts.net.","OS":"macOS","Online":true,"TailscaleIPs":["100.1.1.1"]},
        "b":{"HostName":"Air","DNSName":"air.t.ts.net.","OS":"macOS","Online":true,"TailscaleIPs":["100.1.1.2"]},
        "c":{"HostName":"Old","DNSName":"old.t.ts.net.","OS":"macOS","Online":false},
        "d":{"HostName":"Phone","DNSName":"phone.t.ts.net.","OS":"iOS","Online":true},
        "e":{"HostName":"Bad","DNSName":"-oProxyCommand=x","OS":"macOS","Online":true}}}
        """
        let config = "Host *\n  User me\nHost box studio\n  HostName 100.1.1.1\n"
        #expect(OtherMac.online(tailscaleStatus: Data(status.utf8), sshConfig: config)
            == [OtherMac(name: "Air", host: "air.t.ts.net"), OtherMac(name: "Mini", host: "box")])
        #expect(OtherMac.online(tailscaleStatus: nil).isEmpty)
        #expect(BookFinder(mac: OtherMac(name: "Mini", host: "box"), user: "-oProxyCommand=x") == nil)
        #expect(BookFinder(mac: OtherMac(name: "Mini", host: "box"), user: "sam")?.target == "sam@box")
    }
}
#endif
