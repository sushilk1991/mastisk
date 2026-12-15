import Foundation
import Testing
@testable import CoreaderKit

@Suite struct CompanionFileAvailabilityTests {
    let temp = TempDirectory()

    @Test func theRuleBehindTheStates() {
        func c(_ exists: Bool, placeholder: Bool = false, cloud: Bool = false, _ status: URLUbiquitousItemDownloadingStatus? = nil, loading: Bool = false) -> FileAvailability {
            CloudFiles.classify(exists: exists, placeholderExists: placeholder, isUbiquitous: cloud, status: status, isDownloading: loading)
        }
        #expect(c(true) == .local)
        #expect(c(true, cloud: true, .current) == .local)
        #expect(c(true, cloud: true, .downloaded) == .local)
        #expect(c(true, cloud: true, .notDownloaded) == .notDownloaded)
        #expect(c(true, cloud: true, .notDownloaded, loading: true) == .downloading)
        #expect(c(false, placeholder: true) == .notDownloaded)
        #expect(c(false, placeholder: true, loading: true) == .downloading)
        #expect(c(false) == .missing)
    }

    @Test func realFilesOnDisk() {
        let file = temp.file("Books/dune/dune.epub", "x")
        #expect(CloudFiles.availability(of: file) == .local)
        #expect(CloudFiles.availability(of: temp.url.appendingPathComponent("nope.epub")) == .missing)
        _ = temp.file("Books/emma/.emma.epub.icloud", "")
        #expect(CloudFiles.availability(of: temp.url.appendingPathComponent("Books/emma/emma.epub")) == .notDownloaded)
    }

    @Test func waitingForALocalFileReturnsAtOnceAndAMissingOneGivesUp() async {
        let file = temp.file("a.epub", "x")
        let states = StateLog()
        let arrived = await CloudFiles.ensureLocal(file, onChange: { states.add($0) })
        #expect(arrived)
        #expect(states.all == [.local])
        let gone = await CloudFiles.ensureLocal(temp.url.appendingPathComponent("gone.epub"))
        #expect(!gone)
    }

    @Test func aFileThatNeverArrivesTimesOut() async {
        _ = temp.file(".late.epub.icloud", "")
        let ok = await CloudFiles.ensureLocal(temp.url.appendingPathComponent("late.epub"), timeout: .milliseconds(700))
        #expect(!ok)
    }
}

private final class StateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [FileAvailability] = []
    func add(_ s: FileAvailability) { lock.withLock { states.append(s) } }
    var all: [FileAvailability] { lock.withLock { states } }
}
