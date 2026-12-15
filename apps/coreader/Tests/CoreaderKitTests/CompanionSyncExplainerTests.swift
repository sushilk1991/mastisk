import Foundation
import Testing
@testable import CoreaderKit

@Suite struct CompanionSyncExplainerTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func ago(_ seconds: Double) -> Date { now.addingTimeInterval(-seconds) }
    func text(_ e: SyncExplanation) -> String { ([e.headline] + e.lines).joined(separator: "\n") }

    @Test func neverTriedSaysSoAndClaimsNothingWasSent() {
        let e = SyncExplainer.explain(isReachable: nil, pending: 2, failed: 0, lastContact: nil, lastAttempt: nil, address: "mastisk.example:443", now: now)
        #expect(e.state == .neverTried && e.headline == "Not tried yet." && e.troubleshooting.isEmpty)
        #expect(text(e).contains("2 changes are saved on this phone and not yet in Mastisk"))
        #expect(!text(e).contains("have been sent") && !text(e).contains("Everything"))
    }

    @Test func unreachableWithQueuedChangesExplainsWhatIsTrue() {
        let e = SyncExplainer.explain(isReachable: false, pending: 3, failed: 0, lastContact: ago(7200), lastAttempt: ago(5), address: "mastisk.example:5555", now: now)
        #expect(e.state == .unreachable && e.headline == "Mastisk did not answer.")
        let all = text(e)
        #expect(all.contains("Tried just now; it failed."))
        #expect(all.contains("It last answered 2 h ago."))
        #expect(all.contains("3 changes are saved on this phone and not yet in Mastisk."))
        #expect(all.contains("kept, even if the app is closed, and sent automatically when Mastisk answers"))
        #expect(all.contains("Address tried: mastisk.example:5555"))
        #expect(e.troubleshooting.count == 4 && e.troubleshooting[0].contains("Tailscale") && e.offersSettings)
        // Nothing says that anything went out.
        #expect(!all.contains("Everything") && !all.contains("have been sent") && !all.contains("Last contact"))
    }

    @Test func unreachableWithNoHistory() {
        let e = SyncExplainer.explain(isReachable: false, pending: 1, failed: 0, lastContact: nil, lastAttempt: nil, address: nil, now: now)
        let all = text(e)
        #expect(all.contains("The last try failed.") && all.contains("It has not answered since the app opened."))
        #expect(all.contains("1 change is saved on this phone") && all.contains("It is kept"))
        #expect(all.contains("No Mastisk address is set.") && e.offersSettings)
    }

    @Test func reachableSaysWhenItAnsweredAndHasNoTroubleshooting() {
        let e = SyncExplainer.explain(isReachable: true, pending: 0, failed: 0, lastContact: ago(120), lastAttempt: ago(120), address: "host", now: now)
        #expect(e.state == .reachable && e.headline == "Mastisk answered 2 min ago." && e.troubleshooting.isEmpty && !e.offersSettings)
        #expect(e.lines.contains("No changes are waiting.") && e.lines.contains("Address: host"))
        let waiting = SyncExplainer.explain(isReachable: true, pending: 1, failed: 0, lastContact: nil, lastAttempt: nil, address: "host", now: now)
        #expect(waiting.headline == "Mastisk answered." && waiting.lines.contains("1 change is saved on this phone and will be sent automatically."))
    }

    @Test func refusedChangesAreCountedSeparately() {
        let e = SyncExplainer.explain(isReachable: true, pending: 0, failed: 2, lastContact: ago(10), lastAttempt: ago(10), address: "host", now: now)
        #expect(e.lines.contains("2 changes were refused by Mastisk. They stay saved here until you retry or discard them."))
        #expect(!e.lines.contains("No changes are waiting."))
        let one = SyncExplainer.explain(isReachable: false, pending: 1, failed: 1, lastContact: nil, lastAttempt: ago(1), address: "h", now: now)
        #expect(one.lines.contains("1 change was refused by Mastisk. It stays saved here until you retry or discard it."))
    }

    @Test func addressShowsHostAndPortOnly() {
        #expect(SyncExplainer.display(address: URL(string: "https://Mac.tail1234.ts.net:5555/api")!) == "mac.tail1234.ts.net:5555")
        #expect(SyncExplainer.display(address: URL(string: "https://mac.example")!) == "mac.example")
    }

    @Test func theReadButtonFitsTheBook() {
        var book = Book(title: "T", authors: [], format: .epub, status: .toRead, progress: 0, addedAt: date("2026-01-01T00:00:00Z"), fileName: "T.epub")
        #expect(ReadAction.title(for: book) == "Start reading")
        book.progress = 0.4
        #expect(ReadAction.title(for: book) == "Continue reading" && !ReadAction.startsFromTheTop(book))
        book.status = .read
        #expect(ReadAction.title(for: book) == "Read again" && ReadAction.startsFromTheTop(book))
        book.progress = 0
        #expect(ReadAction.title(for: book) == "Read again")
    }

    @Test func removalNoticeOnlyForNonZeroCounts() {
        #expect(RemovalNotice.text(removed: 0, kept: 0) == nil)
        #expect(RemovalNotice.text(removed: 3, kept: 0) == "3 notes removed on another device were removed here.")
        #expect(RemovalNotice.text(removed: 1, kept: 0) == "1 note removed on another device was removed here.")
        #expect(RemovalNotice.text(removed: 0, kept: 2) == "2 notes removed on another device were kept because they were edited here.")
        #expect(RemovalNotice.text(removed: 2, kept: 1)?.contains("kept because it was edited here.") == true)
        #expect(CompanionSync.Report().notice == nil)
        // The core's growth warning is shown as it is, after the removal sentence.
        let warning = RemovalRecord.growthWarning(count: RemovalRecord.growthWarningCount, book: "Dune")
        #expect(warning != nil)
        var report = CompanionSync.Report()
        report.growthWarning = warning
        #expect(report.notice == warning)
        report.notesRemoved = 2
        #expect(report.notice == "2 notes removed on another device were removed here.\n" + (warning ?? ""))
        #expect(RemovalRecord.growthWarning(count: RemovalRecord.growthWarningCount - 1) == nil)
    }
}
