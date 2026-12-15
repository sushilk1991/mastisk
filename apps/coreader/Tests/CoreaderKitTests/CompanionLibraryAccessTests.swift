import Foundation
import Testing
@testable import CoreaderKit

/// Counts scope calls so a test can tell access was ended exactly as often as it began.
private final class CountingScope: SecurityScoping, @unchecked Sendable {
    private let lock = NSLock()
    private var open: [String: Int] = [:]
    var grants = true
    func start(_ url: URL) -> Bool {
        guard grants else { return false }
        lock.withLock { open[url.path, default: 0] += 1 }
        return true
    }
    func stop(_ url: URL) { lock.withLock { open[url.path, default: 0] -= 1 } }
    var balance: Int { lock.withLock { open.values.reduce(0, +) } }
}

/// A bookmark codec whose answers the test dictates.
private struct ScriptedCodec: BookmarkCodec {
    var resolved: URL?
    var isStale = false
    var canRenew = true
    struct Failure: Error {}
    func makeBookmark(for url: URL) throws -> Data {
        guard canRenew else { throw Failure() }
        return Data("fresh:\(url.path)".utf8)
    }
    func resolve(_ data: Data) throws -> (url: URL, isStale: Bool) {
        guard let resolved else { throw Failure() }
        return (resolved, isStale)
    }
}

@MainActor
@Suite struct CompanionLibraryAccessTests {
    let temp = TempDirectory()

    /// A folder shaped like a library.
    func library(_ name: String = "Coreader") -> URL {
        let root = temp.url.appendingPathComponent(name, isDirectory: true)
        try! FileManager.default.createDirectory(at: root.appendingPathComponent("Books"), withIntermediateDirectories: true)
        return root
    }

    @Test func nothingChosenAsksForTheFolder() {
        let access = LibraryFolderAccess(codec: ScriptedCodec(), scope: CountingScope())
        access.open(override: nil, bookmark: nil)
        #expect(access.state == .notChosen && access.state.root == nil)
    }

    @Test func debugOverrideWinsOverTheBookmarkAndStartsNoScope() {
        let scope = CountingScope()
        let root = library()
        let access = LibraryFolderAccess(codec: ScriptedCodec(resolved: URL(fileURLWithPath: "/nope")), scope: scope)
        access.open(override: root.path, bookmark: Data("x".utf8))
        #expect(access.state == .ready(root) && scope.balance == 0)
        access.open(override: "relative/path", bookmark: nil)
        #expect(access.state == .notChosen)
    }

    @Test func aGoodBookmarkIsReadyAndAccessIsBalanced() {
        let scope = CountingScope()
        let root = library()
        let access = LibraryFolderAccess(codec: ScriptedCodec(resolved: root), scope: scope)
        let outcome = access.open(override: nil, bookmark: Data("b".utf8))
        #expect(access.state == .ready(root) && outcome == .init() && scope.balance == 1)
        access.close()
        #expect(scope.balance == 0 && access.state == .notChosen)
        // Opening twice does not leak a second grant.
        access.open(override: nil, bookmark: Data("b".utf8))
        access.open(override: nil, bookmark: Data("b".utf8))
        #expect(scope.balance == 1)
    }

    @Test func aStaleBookmarkThatStillLeadsToTheFolderIsRenewed() {
        let root = library()
        let access = LibraryFolderAccess(codec: ScriptedCodec(resolved: root, isStale: true), scope: CountingScope())
        let outcome = access.open(override: nil, bookmark: Data("old".utf8))
        #expect(access.state == .ready(root))
        #expect(outcome.renewedBookmark == Data("fresh:\(root.path)".utf8) && !outcome.discardBookmark)
    }

    @Test func aStaleBookmarkThatCannotBeRenewedStillWorksAndIsKept() {
        let root = library()
        let access = LibraryFolderAccess(codec: ScriptedCodec(resolved: root, isStale: true, canRenew: false), scope: CountingScope())
        let outcome = access.open(override: nil, bookmark: Data("old".utf8))
        #expect(access.state == .ready(root) && outcome == .init())
    }

    @Test func aBookmarkThatNoLongerResolvesMeansChooseAgain() {
        let access = LibraryFolderAccess(codec: ScriptedCodec(resolved: nil), scope: CountingScope())
        let outcome = access.open(override: nil, bookmark: Data("gone".utf8))
        guard case .notReachable(let why) = access.state else { Issue.record("expected notReachable, got \(access.state)"); return }
        #expect(why.contains("Choose it again") && outcome.discardBookmark)
    }

    @Test func aStaleBookmarkToAMissingFolderIsDiscardedAndAccessEnds() {
        let scope = CountingScope()
        let access = LibraryFolderAccess(codec: ScriptedCodec(resolved: temp.url.appendingPathComponent("deleted"), isStale: true), scope: scope)
        let outcome = access.open(override: nil, bookmark: Data("old".utf8))
        #expect(outcome.discardBookmark && scope.balance == 0)
        #expect(access.state.root == nil)
    }

    @Test func aFolderThatIsOnlyOfflineKeepsItsBookmark() {
        let access = LibraryFolderAccess(codec: ScriptedCodec(resolved: temp.url.appendingPathComponent("unmounted")), scope: CountingScope())
        let outcome = access.open(override: nil, bookmark: Data("b".utf8))
        guard case .notReachable = access.state else { Issue.record("expected notReachable"); return }
        #expect(!outcome.discardBookmark && outcome.renewedBookmark == nil)
    }

    @Test func pickingTheLibraryFolderAdoptsItAndGivesABookmark() throws {
        let scope = CountingScope()
        let root = library()
        let access = LibraryFolderAccess(codec: ScriptedCodec(), scope: scope)
        let bookmark = try access.adopt(picked: root)
        #expect(access.state == .ready(root) && bookmark == Data("fresh:\(root.path)".utf8) && scope.balance == 1)
    }

    @Test func pickingICloudDriveWithCoreaderInsideFindsTheLibrary() throws {
        let drive = temp.url.appendingPathComponent("iCloud Drive", isDirectory: true)
        let inner = drive.appendingPathComponent("Coreader", isDirectory: true)
        try FileManager.default.createDirectory(at: inner.appendingPathComponent("Books"), withIntermediateDirectories: true)
        let access = LibraryFolderAccess(codec: ScriptedCodec(), scope: CountingScope())
        _ = try access.adopt(picked: drive)
        #expect(access.state == .ready(inner))
    }

    @Test func pickingAnUnrelatedFolderIsRefusedAndKeepsWhatWorked() throws {
        let scope = CountingScope()
        let good = library()
        let access = LibraryFolderAccess(codec: ScriptedCodec(), scope: scope)
        _ = try access.adopt(picked: good)
        let other = temp.url.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(throws: LibraryFolderError.self) { try access.adopt(picked: other) }
        #expect(access.state == .ready(good) && scope.balance == 1)
    }

    @Test func pickingAFolderThatCannotBeRememberedReleasesIt() {
        let scope = CountingScope()
        let access = LibraryFolderAccess(codec: ScriptedCodec(canRenew: false), scope: scope)
        #expect(throws: LibraryFolderError.self) { try access.adopt(picked: library()) }
        #expect(scope.balance == 0 && access.state == .notChosen)
    }

    @Test func theSystemCodecRoundTripsARealFolder() throws {
        let root = library()
        let codec = SystemBookmarkCodec()
        let resolved = try codec.resolve(try codec.makeBookmark(for: root))
        #expect(resolved.url.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path && !resolved.isStale)
    }
}
