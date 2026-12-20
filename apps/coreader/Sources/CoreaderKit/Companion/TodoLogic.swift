import Foundation

/// To-do dates are plain days (`YYYY-MM-DD`), optionally with a time (`YYYY-MM-DDTHH:MM:SS`).
/// Days compare as text; the helpers here turn them into words in the person's calendar.
public enum TodoDay {
    /// `YYYY-MM-DD` of `date` in the person's calendar.
    public static func string(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func day(of due: String) -> String { String(due.prefix(10)) }

    /// `HH:MM` of a due datetime; nil for a plain day.
    public static func time(of due: String) -> String? {
        guard due.count >= 16, due[due.index(due.startIndex, offsetBy: 10)] == "T" else { return nil }
        let start = due.index(due.startIndex, offsetBy: 11)
        return String(due[start..<due.index(start, offsetBy: 5)])
    }

    public static func date(_ day: String, calendar: Calendar = .current) -> Date? {
        let parts = day.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    public static func adding(_ days: Int, to day: String, calendar: Calendar = .current) -> String {
        guard let date = date(day, calendar: calendar), let moved = calendar.date(byAdding: .day, value: days, to: date) else { return day }
        return string(moved, calendar: calendar)
    }

    /// "Today", "Tomorrow", a weekday for the rest of the week ("Thursday"), then "Mon 28 Dec"
    /// (with the year when it is not this one). Days before today read as dates.
    public static func title(_ day: String, today: String, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if day == today { return "Today" }
        if day == adding(1, to: today, calendar: calendar) { return "Tomorrow" }
        if day > today, day <= adding(6, to: today, calendar: calendar), let date = date(day, calendar: calendar) {
            return format(date, "EEEE", calendar: calendar, locale: locale)
        }
        return short(day, today: today, calendar: calendar, locale: locale)
    }

    /// "Sun 20 Dec", with the year when it is not this one.
    public static func short(_ day: String, today: String, calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let date = date(day, calendar: calendar) else { return day }
        let sameYear = day.prefix(4) == today.prefix(4)
        return format(date, sameYear ? "EEE d MMM" : "EEE d MMM yyyy", calendar: calendar, locale: locale)
    }

    /// "Today 18:30" or "Mon 22 Dec 10:15": when a reminder will fire, from the server's ISO 8601 time.
    public static func reminderText(_ fireAt: String, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String? {
        guard let moment = ISO8601DateFormatter().date(from: fireAt) else { return nil }
        let time = format(moment, "jm", calendar: calendar, locale: locale)
        let today = string(now, calendar: calendar)
        let when = title(string(moment, calendar: calendar), today: today, calendar: calendar, locale: locale)
        return "\(when) \(time)"
    }

    /// ISO 8601 with offset, for a reminder (`fire_at`).
    public static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    private static func format(_ date: Date, _ pattern: String, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate(pattern)
        return formatter.string(from: date)
    }
}

/// The To-dos page: Things-style sections. Open tasks sort by day, time, priority, then name.
public struct TodoAgenda: Sendable, Equatable {
    public struct DayGroup: Sendable, Equatable, Identifiable {
        public var day: String
        public var title: String
        public var rows: [HubTaskRow]
        public var id: String { day }
    }

    /// Tasks made on this phone that Mastisk has not got yet; they cannot be changed until sent.
    public var queued: [HubTaskRow]
    /// Due today, with what is overdue on top.
    public var today: [HubTaskRow]
    public var upcoming: [DayGroup]
    /// Open, no date, not parked.
    public var anytime: [HubTaskRow]
    /// Open, no date, tagged `someday`.
    public var someday: [HubTaskRow]
    /// Done: the logbook.
    public var done: [HubTaskRow]
    /// What Mastisk itself sent: false while only queued tasks exist.
    public var hasDownloaded: Bool

    /// The tag that parks a to-do. Mastisk has no such state of its own, so it is a tag.
    public static let somedayTag = "someday"

    public init(_ rows: [HubTaskRow], today todayDay: String, calendar: Calendar = .current, locale: Locale = .current) {
        func rank(_ priority: String?) -> Int {
            switch priority?.lowercased() { case "high": 0; case "medium": 1; case "low": 2; default: 3 }
        }
        func before(_ l: HubTaskRow, _ r: HubTaskRow) -> Bool {
            let ld = l.task.due ?? "9999-99-99", rd = r.task.due ?? "9999-99-99"
            if ld != rd { return ld < rd }
            let lp = rank(l.task.priority), rp = rank(r.task.priority)
            if lp != rp { return lp < rp }
            return l.task.text.localizedStandardCompare(r.task.text) == .orderedAscending
        }
        queued = rows.filter { !Self.canChange($0) }.sorted(by: before)
        let settled = rows.filter(Self.canChange)
        hasDownloaded = !settled.isEmpty
        let open = settled.filter { !$0.task.checked }.sorted(by: before)
        func dueDay(_ row: HubTaskRow) -> String? { row.task.due.map(TodoDay.day(of:)) }
        today = open.filter { dueDay($0).map { $0 <= todayDay } ?? false }
        let later = open.filter { dueDay($0).map { $0 > todayDay } ?? false }
        var groups: [DayGroup] = []
        for row in later {
            let day = dueDay(row)!
            if let last = groups.indices.last, groups[last].day == day {
                groups[last].rows.append(row)
            } else {
                groups.append(DayGroup(day: day, title: TodoDay.title(day, today: todayDay, calendar: calendar, locale: locale), rows: [row]))
            }
        }
        upcoming = groups
        let undated = open.filter { $0.task.due == nil }
        someday = undated.filter(Self.isSomeday)
        anytime = undated.filter { !Self.isSomeday($0) }
        done = settled.filter { $0.task.checked }.sorted { ($0.task.due ?? "") > ($1.task.due ?? "") }
    }

    public var isEmptyOfOpen: Bool { today.isEmpty && upcoming.isEmpty && anytime.isEmpty && someday.isEmpty && queued.filter { !$0.task.checked }.isEmpty }

    /// A task made offline has no uid on the server yet; it cannot be changed until sent.
    public static func canChange(_ row: HubTaskRow) -> Bool { !row.task.uid.hasPrefix("pending-") }

    public static func isSomeday(_ row: HubTaskRow) -> Bool { row.task.tags.contains { $0.lowercased() == somedayTag } }

    public static func isOverdue(_ task: HubTask, today: String) -> Bool {
        guard !task.checked, let due = task.due else { return false }
        return TodoDay.day(of: due) < today
    }

    /// The tags worth showing: the system ones (`someday`, `needs-triage`) have their own place.
    public static func visibleTags(_ task: HubTask) -> [String] {
        task.tags.filter { $0.lowercased() != somedayTag && $0.lowercased() != "needs-triage" }
    }

    /// The small print under a to-do. `showsDay` when the section does not already say which day it is.
    public static func detail(of row: HubTaskRow, today: String, showsDay: Bool, calendar: Calendar = .current,
                              locale: Locale = .current, now: Date = Date()) -> String {
        var parts: [String] = []
        let task = row.task
        if let due = task.due {
            let day = TodoDay.day(of: due)
            if isOverdue(task, today: today) {
                parts.append("Overdue, \(TodoDay.short(day, today: today, calendar: calendar, locale: locale))")
            } else if showsDay {
                parts.append(TodoDay.title(day, today: today, calendar: calendar, locale: locale))
            }
            if let time = TodoDay.time(of: due) { parts.append(time) }
        }
        if let priority = task.priority, !priority.isEmpty { parts.append(priority.capitalized + " priority") }
        if let recurrence = task.recurrence, !recurrence.isEmpty { parts.append("Repeats \(recurrence)") }
        if let project = task.project, !project.isEmpty { parts.append(project) }
        parts.append(contentsOf: visibleTags(task).map { "#\($0)" })
        if let reminder = row.reminder, let text = TodoDay.reminderText(reminder.fireAt, now: now, calendar: calendar, locale: locale) {
            parts.append("Reminder \(text)")
        }
        return parts.joined(separator: " · ")
    }
}

/// A date at the end of what the person typed ("call Sam tomorrow", "send the deck fri"), read
/// as the day it means and removed from the title.
public struct QuickDate: Sendable, Equatable {
    public var title: String
    /// `YYYY-MM-DD`.
    public var day: String
    /// What was read, as typed ("tomorrow", "next fri").
    public var phrase: String

    private static let weekdays: [(names: [String], index: Int)] = [
        (["sunday", "sun"], 1), (["monday", "mon"], 2), (["tuesday", "tues", "tue"], 3), (["wednesday", "wed"], 4),
        (["thursday", "thurs", "thur", "thu"], 5), (["friday", "fri"], 6), (["saturday", "sat"], 7),
    ]

    /// nil when the text does not end in a date phrase, or is nothing but one.
    public static func parse(_ input: String, today: String, calendar: Calendar = .current) -> QuickDate? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = weekdays.flatMap(\.names).sorted { $0.count > $1.count }.joined(separator: "|")
        let pattern = "(?:^|\\s)(?:on\\s+|by\\s+)?((?:next\\s+)?(?:\(names))|next\\s+week|tomorrow|tmrw|tmr|tonight|today|in\\s+\\d{1,3}\\s+(?:day|days|week|weeks))\\s*$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let phraseRange = Range(match.range(at: 1), in: text), let whole = Range(match.range, in: text),
              let base = TodoDay.date(today, calendar: calendar) else { return nil }
        let phrase = String(text[phraseRange])
        let lowered = phrase.lowercased().split(separator: " ").joined(separator: " ")
        let day: String?
        switch lowered {
        case "today", "tonight": day = today
        case "tomorrow", "tmrw", "tmr": day = TodoDay.adding(1, to: today, calendar: calendar)
        case "next week":
            let weekday = calendar.component(.weekday, from: base)
            // The coming Monday.
            day = TodoDay.adding(((9 - weekday) % 7) == 0 ? 7 : (9 - weekday) % 7, to: today, calendar: calendar)
        default:
            if lowered.hasPrefix("in ") {
                let parts = lowered.split(separator: " ")
                let amount = Int(parts[1]) ?? 0
                day = TodoDay.adding(parts[2].hasPrefix("week") ? amount * 7 : amount, to: today, calendar: calendar)
            } else {
                let next = lowered.hasPrefix("next ")
                let name = next ? String(lowered.dropFirst(5)) : lowered
                guard let target = weekdays.first(where: { $0.names.contains(name) })?.index else { return nil }
                var ahead = (target - calendar.component(.weekday, from: base) + 7) % 7
                if next && ahead == 0 { ahead = 7 }
                day = TodoDay.adding(ahead, to: today, calendar: calendar)
            }
        }
        guard let day else { return nil }
        let title = String(text[..<whole.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        return QuickDate(title: title, day: day, phrase: phrase)
    }
}

/// What Capture says before anything is sent: what will happen to the text, as far as is known.
public enum CaptureHint {
    /// `preview` is what Mastisk answered for this text (nil while it has not, or offline).
    /// `picked` is the kind the person chose; `due` the date they chose for a to-do.
    public static func text(preview: HubCapturePreview?, picked: HubCaptureKind?, due: String?, today: String,
                            isOffline: Bool, calendar: Calendar = .current, locale: Locale = .current) -> String {
        func day(_ value: String) -> String { TodoDay.short(TodoDay.day(of: value), today: today, calendar: calendar, locale: locale) }
        var line: String
        switch picked {
        case .task?:
            if let due { line = "Becomes a to-do, due \(day(due))." }
            else if let found = preview?.due { line = "Becomes a to-do, due \(day(found)), read from your words." }
            else { line = "Becomes a to-do with no date." }
        case .note?:
            line = "Saved as a note. Mastisk sorts it, and may later turn it into an article."
        case .journal?:
            line = "Added as a line in today's journal (\(day(today)))."
        case nil:
            if let kind = preview?.kind {
                line = "This reads as a command, so Mastisk files it as \(label(kind))"
                line += kind == "task" ? (preview?.due.map { ", due \(day($0))." } ?? ".") : "."
            } else if let found = preview?.due {
                line = "Mastisk decides: a to-do, a journal line or a note. It found a date (\(day(found))), used if this becomes a to-do."
            } else {
                line = "Mastisk reads it and files it as a to-do, a journal line or a note. If it is unsure, it waits in the Inbox on the To-dos page."
            }
        }
        if isOffline {
            line += picked == nil ? " Offline: it is kept on this phone, and Mastisk decides when it arrives." : " Offline: it is kept on this phone and sent when Mastisk can be reached."
        }
        return line
    }

    static func label(_ kind: String) -> String {
        switch kind {
        case "task": "a to-do"
        case "journal": "a journal line"
        case "project_update": "a project log entry"
        case "quote": "a saved quote"
        case "inventory": "an inventory item"
        case "content": "a content idea"
        case "routine_done": "a routine check-in"
        default: "a note"
        }
    }
}

/// What a capture came to, in words, with what the person can do next.
public struct CaptureReceipt: Sendable, Equatable {
    public enum Place: Sendable, Equatable { case todos, notes, journal(day: String) }

    public var headline: String
    public var detail: String
    /// Where "Open" leads; nil when there is nowhere to go.
    public var open: Place?
    /// The kinds it can be changed to, empty when Mastisk gave no way to change it.
    public var changeTo: [HubCaptureKind]
    public var triageID: String?
    /// Mastisk was not sure what it is.
    public var isUnsure: Bool
    /// What it was filed as; nil when Mastisk was unsure or filed it as something else.
    public var current: HubCaptureKind?

    public init(_ result: HubCaptureResult, today: String, calendar: Calendar = .current, locale: Locale = .current) {
        let body = result.body.map { "“\(HubRows.clipped($0, 90))”" }
        triageID = result.triageID
        isUnsure = result.needsTriage == true
        switch result.type {
        case "task"?:
            current = .task
            headline = "Added to your to-dos"
            let when = result.due.map { "Due \(TodoDay.short(TodoDay.day(of: $0), today: today, calendar: calendar, locale: locale))" + (TodoDay.time(of: $0).map { " at \($0)" } ?? "") } ?? "No date"
            detail = [body, when].compactMap { $0 }.joined(separator: "\n")
                + (isUnsure ? "\nMastisk was not sure about this one. It is in your Inbox until you confirm it." : "")
            open = .todos
        case "journal"?:
            current = .journal
            headline = "Added to today's journal"
            detail = [body, isUnsure ? "Mastisk was not sure about this one. It is in your Inbox until you confirm it." : nil].compactMap { $0 }.joined(separator: "\n")
            open = .journal(day: result.id ?? today)
        case "note"?:
            current = .note
            headline = "Saved as a note"
            detail = [body, "Mastisk sorts notes, and may later turn one into an article."].compactMap { $0 }.joined(separator: "\n")
            open = .notes
        case "inbox"?:
            current = nil
            headline = "Saved, but Mastisk was not sure what it is"
            detail = [body, "It is in the Inbox at the top of To-dos, kept as a note. Choose what it should be."].compactMap { $0 }.joined(separator: "\n")
            open = .todos
        case let other?:
            current = nil
            headline = "Filed as \(CaptureHint.label(other).replacingOccurrences(of: "a ", with: "").replacingOccurrences(of: "an ", with: ""))"
            detail = body ?? ""
            open = nil
        case nil:
            current = nil
            headline = "Sent to Mastisk"
            detail = "It has been filed. Open To-dos or Notes to see where."
            open = nil
        }
        let now = current
        changeTo = result.triageID == nil ? [] : HubCaptureKind.allCases.filter { $0 != now }
    }
}
