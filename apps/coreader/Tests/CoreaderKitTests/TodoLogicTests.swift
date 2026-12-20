import Foundation
import Testing
@testable import CoreaderKit

@Suite struct TodoLogicTests {
    // 2026-12-19 is a Saturday.
    let today = "2026-12-19"
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Kolkata")!; c.firstWeekday = 2; return c }
    let us = Locale(identifier: "en_GB")

    func row(_ uid: String, _ text: String, due: String? = nil, priority: String? = nil, checked: Bool = false, tags: [String] = [],
             pending: Bool = false, reminder: String? = nil) -> HubTaskRow {
        HubTaskRow(task: HubTask(uid: uid, text: text, checked: checked, due: due, priority: priority, tags: tags), isPending: pending,
                   reminder: reminder.map { HubReminder(id: 1, entityType: "task", entityID: uid, fireAt: $0) })
    }

    func agenda(_ rows: [HubTaskRow]) -> TodoAgenda { TodoAgenda(rows, today: today, calendar: cal, locale: us) }

    @Test func sectionsFollowTheDate() {
        let a = agenda([
            row("late", "Late", due: "2026-12-16", priority: "high"), row("yday", "Yesterday", due: "2026-12-18"),
            row("now", "Now", due: "2026-12-19"), row("tmrw", "Tomorrow", due: "2026-12-20T09:00:00"),
            row("mon", "Monday", due: "2026-12-21"), row("far", "Far", due: "2026-12-28"), row("far2", "Far too", due: "2027-01-03"),
            row("any", "Anytime"), row("sd", "Parked", tags: ["someday"]), row("done", "Finished", due: "2026-12-01", checked: true),
        ])
        #expect(a.today.map(\.task.uid) == ["late", "yday", "now"])
        #expect(a.upcoming.map(\.title) == ["Tomorrow", "Monday", "Mon 28 Dec", "Sun, 3 Jan 2027"])
        #expect(a.upcoming.flatMap(\.rows).map(\.task.uid) == ["tmrw", "mon", "far", "far2"])
        #expect(a.anytime.map(\.task.uid) == ["any"] && a.someday.map(\.task.uid) == ["sd"] && a.done.map(\.task.uid) == ["done"])
        #expect(a.hasDownloaded && !a.isEmptyOfOpen)
    }

    @Test func aDatedTaskTaggedSomedayStaysOnItsDate() {
        let a = agenda([row("a", "Dated", due: "2026-12-20", tags: ["someday"])])
        #expect(a.upcoming.count == 1 && a.someday.isEmpty)
    }

    @Test func tasksMadeOfflineAreQueuedAndOtherPendingChangesStayInPlace() {
        let a = agenda([row("pending-1", "Only here", pending: true), row("t", "Checked here", due: "2026-12-19", pending: true)])
        #expect(a.queued.map(\.task.uid) == ["pending-1"] && a.today.map(\.task.uid) == ["t"])
        #expect(!TodoAgenda.canChange(a.queued[0]) && TodoAgenda.canChange(a.today[0]))
        let onlyQueued = agenda([row("pending-1", "Only here", pending: true)])
        #expect(!onlyQueued.hasDownloaded)
    }

    @Test func sortByTimePriorityThenName() {
        let a = agenda([row("b", "b", due: "2026-12-19", priority: "low"), row("a", "a", due: "2026-12-19", priority: "high"),
                        row("c", "c", due: "2026-12-19T08:00:00")])
        // A plain day sorts before a time on it, as text; high before low.
        #expect(a.today.map(\.task.uid) == ["a", "b", "c"])
    }

    @Test func detailReadsForPeople() {
        let late = row("a", "x", due: "2026-12-10", priority: "high")
        #expect(TodoAgenda.detail(of: late, today: today, showsDay: true, calendar: cal, locale: us) == "Overdue, Thu 10 Dec · High priority")
        let timed = row("b", "x", due: "2026-12-19T10:30:00", tags: ["coreader", "someday", "needs-triage"], reminder: "2026-12-19T04:15:00+00:00")
        let now = ISO8601DateFormatter().date(from: "2026-12-19T01:00:00Z")!
        #expect(TodoAgenda.detail(of: timed, today: today, showsDay: false, calendar: cal, locale: us, now: now) == "10:30 · #coreader · Reminder Today 09:45")
        #expect(TodoAgenda.detail(of: row("c", "x"), today: today, showsDay: true) == "")
        #expect(TodoAgenda.isOverdue(late.task, today: today) && !TodoAgenda.isOverdue(row("d", "x", due: "2026-12-10", checked: true).task, today: today))
    }

    @Test func dayHelpers() {
        #expect(TodoDay.string(ISO8601DateFormatter().date(from: "2026-12-15T22:00:00Z")!, calendar: cal) == "2026-12-16")
        #expect(TodoDay.adding(3, to: "2026-12-30", calendar: cal) == "2027-01-02")
        #expect(TodoDay.time(of: "2026-12-19T10:30:00") == "10:30" && TodoDay.time(of: "2026-12-19") == nil)
        #expect(TodoDay.title("2026-12-24", today: today, calendar: cal, locale: us) == "Thursday")
        #expect(TodoDay.title("2026-12-25", today: today, calendar: cal, locale: us) == "Friday")
        // A week out, the weekday name would be ambiguous with today's, so it is a date.
        #expect(TodoDay.title("2026-12-26", today: today, calendar: cal, locale: us) == "Sat 26 Dec")
        #expect(TodoDay.title("2026-12-18", today: today, calendar: cal, locale: us) == "Fri 18 Dec")
    }

    @Test func aDateAtTheEndBecomesTheDueDay() {
        func parse(_ text: String) -> QuickDate? { QuickDate.parse(text, today: today, calendar: cal) }
        #expect(parse("Call mum tomorrow") == QuickDate(title: "Call mum", day: "2026-12-20", phrase: "tomorrow"))
        #expect(parse("send the deck on Fri")?.day == "2026-12-25" && parse("send the deck on Fri")?.title == "send the deck")
        // Today is a Saturday: "sat" is today, "next sat" a week on.
        #expect(parse("water plants sat")?.day == "2026-12-19" && parse("water plants next sat")?.day == "2026-12-26")
        #expect(parse("plan next week")?.day == "2026-12-21")
        #expect(parse("renew in 3 days")?.day == "2026-12-22" && parse("renew in 2 weeks")?.day == "2027-01-02")
        #expect(parse("Dinner TONIGHT")?.day == today)
        #expect(parse("tomorrow") == nil && parse("buy tomorrowland tickets") == nil && parse("monday blues") == nil)
        #expect(parse("") == nil)
    }

    @Test func hintsSayWhatWillHappen() {
        func hint(_ preview: HubCapturePreview? = nil, _ picked: HubCaptureKind? = nil, due: String? = nil, offline: Bool = false) -> String {
            CaptureHint.text(preview: preview, picked: picked, due: due, today: today, isOffline: offline, calendar: cal, locale: us)
        }
        #expect(hint().contains("Inbox"))
        #expect(hint(HubCapturePreview(kind: "task", due: "2026-12-20")) == "This reads as a command, so Mastisk files it as a to-do, due Sun 20 Dec.")
        #expect(hint(HubCapturePreview(kind: "journal")) == "This reads as a command, so Mastisk files it as a journal line.")
        #expect(hint(HubCapturePreview(due: "2026-12-20")).contains("found a date (Sun 20 Dec)"))
        #expect(hint(nil, .task, due: "2026-12-22") == "Becomes a to-do, due Tue 22 Dec.")
        #expect(hint(HubCapturePreview(due: "2026-12-20"), .task) == "Becomes a to-do, due Sun 20 Dec, read from your words.")
        #expect(hint(nil, .task) == "Becomes a to-do with no date.")
        #expect(hint(nil, .journal).contains("today's journal (Sat 19 Dec)"))
        #expect(hint(nil, .note).hasPrefix("Saved as a note"))
        #expect(hint(nil, .note, offline: true).hasSuffix("sent when Mastisk can be reached."))
        #expect(hint(offline: true).contains("Mastisk decides when it arrives"))
    }

    @Test func receiptsSayExactlyWhatItBecame() {
        func receipt(_ result: HubCaptureResult) -> CaptureReceipt { CaptureReceipt(result, today: today, calendar: cal, locale: us) }
        let task = receipt(HubCaptureResult(id: "ab12", type: "task", needsTriage: false, body: "call mum", due: "2026-12-20", triageID: "task:ab12"))
        #expect(task.headline == "Added to your to-dos" && task.detail == "“call mum”\nDue Sun 20 Dec" && task.open == .todos)
        #expect(task.changeTo == [.note, .journal] && task.triageID == "task:ab12" && !task.isUnsure)
        let undated = receipt(HubCaptureResult(type: "task", body: "x"))
        #expect(undated.detail.hasSuffix("No date") && undated.changeTo.isEmpty)
        let timed = receipt(HubCaptureResult(type: "task", body: "x", due: "2026-12-20T09:30:00"))
        #expect(timed.detail.hasSuffix("Due Sun 20 Dec at 09:30"))
        let journal = receipt(HubCaptureResult(id: "2026-12-19", type: "journal", body: "ran 5k", triageID: "journal:2026-12-19:7"))
        #expect(journal.headline == "Added to today's journal" && journal.open == .journal(day: "2026-12-19") && journal.changeTo == [.task, .note])
        let note = receipt(HubCaptureResult(id: "5", type: "note", body: "lamps", triageID: "note:5"))
        #expect(note.headline == "Saved as a note" && note.open == .notes && note.changeTo == [.task, .journal])
        let unsure = receipt(HubCaptureResult(id: "6", type: "inbox", needsTriage: true, body: "hmm", triageID: "note:6"))
        #expect(unsure.isUnsure && unsure.headline.contains("not sure") && unsure.changeTo == [.task, .note, .journal])
        let flagged = receipt(HubCaptureResult(type: "task", needsTriage: true, body: "maybe", triageID: "task:q"))
        #expect(flagged.detail.contains("in your Inbox"))
        let quote = receipt(HubCaptureResult(type: "quote", body: "q"))
        #expect(quote.headline == "Filed as saved quote" && quote.open == nil && quote.changeTo.isEmpty)
        #expect(receipt(HubCaptureResult()).headline == "Sent to Mastisk")
    }
}
