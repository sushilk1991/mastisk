import Foundation

// The Mastisk routes behind the personal screens: projects, routines, people, inventory, the
// content pipeline, quotes and Today's calendar. Reads go through the cache like every other
// list. The writes here (a milestone, a routine, an interaction, a content stage) go straight
// to the server and the screen says so when it cannot be reached: each sets an absolute state
// or appends one line, and a routine toggle must not be replayed later by accident.

private extension KeyedDecodingContainer {
    func list<T: Decodable>(_ key: Key) throws -> [T] { try decodeIfPresent([T].self, forKey: key) ?? [] }
}

/// A value Mastisk keeps as free-form front matter (a person's facts): shown as text whatever
/// it was written as.
private struct LooseText: Codable, Equatable, Sendable {
    var text: String
    init(_ text: String) { self.text = text }
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let value = try? c.decode(String.self) { text = value }
        else if let value = try? c.decode(Int.self) { text = String(value) }
        else if let value = try? c.decode(Double.self) { text = String(value) }
        else if let value = try? c.decode(Bool.self) { text = value ? "yes" : "no" }
        else { text = "" }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(text)
    }
}

// MARK: Projects

/// One row of `GET /api/projects`.
public struct HubProject: Sendable, Equatable, Codable, Identifiable {
    public var slug: String
    public var name: String
    /// "project", "area" or "retainer".
    public var type: String
    public var domain: String?
    /// "active", "someday", "paused" or "done".
    public var status: String
    public var due: String?
    public var openTaskCount: Int
    public var id: String { slug }
    enum CodingKeys: String, CodingKey { case slug, name, type, domain, status, due, openTaskCount = "open_task_count" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slug = try c.decode(String.self, forKey: .slug)
        name = try c.decode(String.self, forKey: .name)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "project"
        domain = try c.decodeIfPresent(String.self, forKey: .domain)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "active"
        due = try c.decodeIfPresent(String.self, forKey: .due)
        openTaskCount = try c.decodeIfPresent(Int.self, forKey: .openTaskCount) ?? 0
    }
}

/// `GET /api/projects/{slug}`: the project with its milestones and time log. Its to-dos are
/// the To-dos list's own (`task.project == slug`), so checking one there or here is one change.
public struct HubProjectDetail: Sendable, Equatable, Codable {
    public struct Milestone: Sendable, Equatable, Codable, Identifiable {
        public var position: Int
        public var text: String
        public var done: Bool
        public var id: Int { position }
    }
    public struct TimeEntry: Sendable, Equatable, Codable, Identifiable {
        public var position: Int
        public var date: String
        public var hours: Double
        public var text: String
        public var id: Int { position }
    }
    public var project: HubProject
    public var milestones: [Milestone]
    public var timeEntries: [TimeEntry]
    public var totalHours: Double
    public var last30DaysHours: Double

    private enum Keys: String, CodingKey {
        case milestones, timeEntries = "time_entries", timeTotals = "time_totals"
    }
    private struct Totals: Codable { var totalHours: Double?; var last30DaysHours: Double?
        enum CodingKeys: String, CodingKey { case totalHours = "total_hours", last30DaysHours = "last_30_days_hours" } }

    public init(from decoder: Decoder) throws {
        project = try HubProject(from: decoder)
        let c = try decoder.container(keyedBy: Keys.self)
        milestones = try c.list(.milestones)
        timeEntries = try c.list(.timeEntries)
        let totals = try c.decodeIfPresent(Totals.self, forKey: .timeTotals)
        totalHours = totals?.totalHours ?? 0
        last30DaysHours = totals?.last30DaysHours ?? 0
    }
    public func encode(to encoder: Encoder) throws {
        try project.encode(to: encoder)
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(milestones, forKey: .milestones)
        try c.encode(timeEntries, forKey: .timeEntries)
        try c.encode(Totals(totalHours: totalHours, last30DaysHours: last30DaysHours), forKey: .timeTotals)
    }

    public var milestonesDone: Int { milestones.filter(\.done).count }
}

// MARK: Routines

/// One row of `GET /api/routines` (the server groups them by time of day).
public struct HubRoutine: Sendable, Equatable, Codable, Identifiable {
    public struct Streak: Sendable, Equatable, Codable {
        public var current: Int
        public var longest: Int
        /// Share of the last 30 days that were done, 0 to 1.
        public var rate30d: Double
        /// For a routine with a fixed number of days: how far along it is.
        public var daysDone: Int?
        public var targetDays: Int?
        enum CodingKeys: String, CodingKey { case current, longest, rate30d = "rate_30d", fixed }
        enum FixedKeys: String, CodingKey { case daysDone = "days_done", targetDays = "target_days" }
        public init(current: Int = 0, longest: Int = 0, rate30d: Double = 0, daysDone: Int? = nil, targetDays: Int? = nil) {
            self.current = current
            self.longest = longest
            self.rate30d = rate30d
            self.daysDone = daysDone
            self.targetDays = targetDays
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            current = try c.decodeIfPresent(Int.self, forKey: .current) ?? 0
            longest = try c.decodeIfPresent(Int.self, forKey: .longest) ?? 0
            rate30d = try c.decodeIfPresent(Double.self, forKey: .rate30d) ?? 0
            if let fixed = try? c.nestedContainer(keyedBy: FixedKeys.self, forKey: .fixed) {
                daysDone = try fixed.decodeIfPresent(Int.self, forKey: .daysDone)
                targetDays = try fixed.decodeIfPresent(Int.self, forKey: .targetDays)
            }
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(current, forKey: .current)
            try c.encode(longest, forKey: .longest)
            try c.encode(rate30d, forKey: .rate30d)
            if let daysDone, let targetDays {
                var fixed = c.nestedContainer(keyedBy: FixedKeys.self, forKey: .fixed)
                try fixed.encode(daysDone, forKey: .daysDone)
                try fixed.encode(targetDays, forKey: .targetDays)
            }
        }
    }

    public var slug: String
    public var name: String
    public var description: String?
    /// "morning", "afternoon", "evening" or "anytime".
    public var timeOfDay: String
    public var completedToday: Bool
    public var streak: Streak
    public var id: String { slug }
    enum CodingKeys: String, CodingKey { case slug, name, description, timeOfDay = "time_of_day", completedToday = "completed_today", streak }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slug = try c.decode(String.self, forKey: .slug)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        timeOfDay = try c.decodeIfPresent(String.self, forKey: .timeOfDay) ?? "anytime"
        completedToday = try c.decodeIfPresent(Bool.self, forKey: .completedToday) ?? false
        streak = try c.decodeIfPresent(Streak.self, forKey: .streak) ?? Streak()
    }

    public static let timesOfDay = ["morning", "afternoon", "evening", "anytime"]
}

// MARK: People

public struct HubInteraction: Sendable, Equatable, Codable, Identifiable {
    public var ts: String
    public var text: String
    public var id: String { "\(ts)|\(text)" }
}

/// One row of `GET /api/people`, and the head of a person's page.
public struct HubPerson: Sendable, Equatable, Codable, Identifiable {
    public var slug: String
    public var name: String
    public var birthday: String?
    public var anniversary: String?
    public var followUpAt: String?
    public var lastInteractionAt: String?
    public var birthdaySoon: Bool
    private var loose: [String: LooseText]
    public var facts: [(key: String, value: String)] { loose.sorted { $0.key < $1.key }.map { ($0.key, $0.value.text) }.filter { !$0.1.isEmpty } }
    public var id: String { slug }
    /// A follow-up was set and its time has come.
    public func isFollowUpDue(now: Date = Date()) -> Bool {
        guard let followUpAt, let when = HubCalendarEvent.parse(followUpAt) ?? TodoDay.date(TodoDay.day(of: followUpAt)) else { return false }
        return when <= now
    }
    enum CodingKeys: String, CodingKey {
        case slug, name, birthday, anniversary, followUpAt = "follow_up_at", lastInteractionAt = "last_interaction_at"
        case birthdaySoon = "birthday_soon", loose = "facts"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slug = try c.decode(String.self, forKey: .slug)
        name = try c.decode(String.self, forKey: .name)
        birthday = try c.decodeIfPresent(String.self, forKey: .birthday)
        anniversary = try c.decodeIfPresent(String.self, forKey: .anniversary)
        followUpAt = try c.decodeIfPresent(String.self, forKey: .followUpAt)
        lastInteractionAt = try c.decodeIfPresent(String.self, forKey: .lastInteractionAt)
        birthdaySoon = try c.decodeIfPresent(Bool.self, forKey: .birthdaySoon) ?? false
        loose = (try? c.decodeIfPresent([String: LooseText].self, forKey: .loose)) ?? [:]
    }
}

/// `GET /api/people/{slug}`: the person, the notes about them and the interactions, newest first.
public struct HubPersonDetail: Sendable, Equatable, Codable {
    public var person: HubPerson
    public var body: String
    public var interactions: [HubInteraction]
    private enum Keys: String, CodingKey { case body, interactions }
    public init(from decoder: Decoder) throws {
        person = try HubPerson(from: decoder)
        let c = try decoder.container(keyedBy: Keys.self)
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        interactions = try c.list(.interactions)
    }
    public func encode(to encoder: Encoder) throws {
        try person.encode(to: encoder)
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(body, forKey: .body)
        try c.encode(interactions, forKey: .interactions)
    }
}

// MARK: Inventory

public struct HubInventoryItem: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var acquired: String?
    public var value: Double?
    /// "owned", "sold" or "discarded".
    public var status: String
    public var location: String?
    enum CodingKeys: String, CodingKey { case id, name, acquired, value, status, location }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        acquired = try c.decodeIfPresent(String.self, forKey: .acquired)
        value = try c.decodeIfPresent(Double.self, forKey: .value)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "owned"
        location = try c.decodeIfPresent(String.self, forKey: .location)
    }
}

/// `GET /api/inventory`: every item and what the owned ones are worth together.
public struct HubInventory: Sendable, Equatable, Codable {
    public var items: [HubInventoryItem]
    public var totalValue: Double
    enum CodingKeys: String, CodingKey { case items, totalValue = "total_value" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.list(.items)
        totalValue = try c.decodeIfPresent(Double.self, forKey: .totalValue) ?? 0
    }
}

public struct HubInventoryDetail: Sendable, Equatable, Codable {
    public var item: HubInventoryItem
    public var notes: String
    private enum Keys: String, CodingKey { case body }
    public init(from decoder: Decoder) throws {
        item = try HubInventoryItem(from: decoder)
        notes = try decoder.container(keyedBy: Keys.self).decodeIfPresent(String.self, forKey: .body) ?? ""
    }
    public func encode(to encoder: Encoder) throws {
        try item.encode(to: encoder)
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(notes, forKey: .body)
    }
}

// MARK: Content

public struct HubContentItem: Sendable, Equatable, Codable, Identifiable {
    public var slug: String
    public var title: String
    /// "video", "article", "podcast" or "newsletter".
    public var kind: String
    public var status: String
    public var domain: String?
    public var channel: String?
    public var url: String?
    public var publishDate: String?
    public var needsTriage: Bool
    public var id: String { slug }
    enum CodingKeys: String, CodingKey {
        case slug, title, kind, status, domain, channel, url, publishDate = "publish_date", needsTriage = "needs_triage"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slug = try c.decode(String.self, forKey: .slug)
        title = try c.decode(String.self, forKey: .title)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "article"
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "idea"
        domain = try c.decodeIfPresent(String.self, forKey: .domain)
        channel = try c.decodeIfPresent(String.self, forKey: .channel)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        publishDate = try c.decodeIfPresent(String.self, forKey: .publishDate)
        needsTriage = try c.decodeIfPresent(Bool.self, forKey: .needsTriage) ?? false
    }

    /// The pipeline, first stage to last. The web board has the same six columns.
    public static let stages = ["idea", "outline", "editing", "waiting", "published", "done"]
}

public struct HubContentDetail: Sendable, Equatable, Codable {
    public var item: HubContentItem
    public var body: String
    private enum Keys: String, CodingKey { case body }
    public init(from decoder: Decoder) throws {
        item = try HubContentItem(from: decoder)
        body = try decoder.container(keyedBy: Keys.self).decodeIfPresent(String.self, forKey: .body) ?? ""
    }
    public func encode(to encoder: Encoder) throws {
        try item.encode(to: encoder)
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(body, forKey: .body)
    }
}

// MARK: Quotes

/// A saved quote from `GET /api/quotes`: the wiki's own, not a highlight in a Coreader book.
public struct HubQuote: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var text: String
    /// "book", "article", "podcast" or "conversation".
    public var sourceType: String
    /// Where it came from: a book's title, a person, a page.
    public var sourceRef: String?
    public var tags: [String]
    enum CodingKeys: String, CodingKey { case id, text, sourceType = "source_type", sourceRef = "source_ref", tags }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        sourceType = try c.decodeIfPresent(String.self, forKey: .sourceType) ?? "conversation"
        sourceRef = try c.decodeIfPresent(String.self, forKey: .sourceRef)
        tags = try c.list(.tags)
    }
}

public struct HubQuoteDetail: Sendable, Equatable, Codable {
    public var quote: HubQuote
    public var thoughts: [HubInteraction]
    private enum Keys: String, CodingKey { case thoughts }
    public init(from decoder: Decoder) throws {
        quote = try HubQuote(from: decoder)
        thoughts = try decoder.container(keyedBy: Keys.self).list(.thoughts)
    }
    public func encode(to encoder: Encoder) throws {
        try quote.encode(to: encoder)
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(thoughts, forKey: .thoughts)
    }
}

/// Searching and filtering the quotes list: the same words as the web Library's Quotes tab,
/// plus a filter by the book (or other source) a quote came from.
public enum HubQuoteFilter {
    public static func apply(_ quotes: [HubQuote], search: String, sourceType: String?, source: String?) -> [HubQuote] {
        let words = search.lowercased().split(whereSeparator: \.isWhitespace)
        return quotes.filter { quote in
            if let sourceType, quote.sourceType != sourceType { return false }
            if let source, quote.sourceRef != source { return false }
            guard !words.isEmpty else { return true }
            let haystack = ([quote.text, quote.sourceRef ?? ""] + quote.tags).joined(separator: " ").lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    /// The sources that quotes of `sourceType` name, most quoted first.
    public static func sources(_ quotes: [HubQuote], sourceType: String) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for quote in quotes where quote.sourceType == sourceType {
            if let ref = quote.sourceRef, !ref.isEmpty { counts[ref, default: 0] += 1 }
        }
        return counts.map { ($0.key, $0.value) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
    }
}

// MARK: Calendar

/// One event of `GET /api/calendar/today`.
public struct HubCalendarEvent: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var calendarID: String
    public var summary: String
    /// RFC 3339 with an offset; a plain date for an all-day event.
    public var start: String
    public var end: String
    public var allDay: Bool
    public var location: String?
    /// What Mastisk wrote to prepare for the meeting.
    public var prep: String?
    enum CodingKeys: String, CodingKey { case id, calendarID = "calendar_id", summary, start, end, allDay = "all_day", location, prep }
    enum PrepKeys: String, CodingKey { case brief }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        calendarID = try c.decodeIfPresent(String.self, forKey: .calendarID) ?? ""
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? "(No title)"
        start = try c.decodeIfPresent(String.self, forKey: .start) ?? ""
        end = try c.decodeIfPresent(String.self, forKey: .end) ?? ""
        allDay = try c.decodeIfPresent(Bool.self, forKey: .allDay) ?? false
        location = try c.decodeIfPresent(String.self, forKey: .location)
        prep = (try? c.nestedContainer(keyedBy: PrepKeys.self, forKey: .prep))?.decodeOptional(.brief)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(calendarID, forKey: .calendarID)
        try c.encode(summary, forKey: .summary)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encode(allDay, forKey: .allDay)
        try c.encodeIfPresent(location, forKey: .location)
        if let prep { var nested = c.nestedContainer(keyedBy: PrepKeys.self, forKey: .prep); try nested.encode(prep, forKey: .brief) }
    }

    /// The start as a moment; nil for an all-day event or text that is not a date.
    public var startDate: Date? { allDay ? nil : Self.parse(start) }
    public var endDate: Date? { allDay ? nil : Self.parse(end) }

    static func parse(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return plain.date(from: text) ?? fractional.date(from: text)
    }
}

private extension KeyedDecodingContainer {
    func decodeOptional(_ key: Key) -> String? { try? decodeIfPresent(String.self, forKey: key) }
}

/// `GET /api/calendar/today`.
public struct HubCalendarToday: Sendable, Equatable, Codable {
    public var date: String
    /// "connected", "not_synced", "disconnected" or "unconfigured".
    public var status: String
    public var error: String?
    public var events: [HubCalendarEvent]

    enum CodingKeys: String, CodingKey { case date, status, events }
    enum StatusKeys: String, CodingKey { case status, error }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decodeIfPresent(String.self, forKey: .date) ?? ""
        let s = try c.nestedContainer(keyedBy: StatusKeys.self, forKey: .status)
        status = try s.decodeIfPresent(String.self, forKey: .status) ?? "unconfigured"
        error = try s.decodeIfPresent(String.self, forKey: .error)
        events = try c.list(.events)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(date, forKey: .date)
        var s = c.nestedContainer(keyedBy: StatusKeys.self, forKey: .status)
        try s.encode(status, forKey: .status)
        try s.encodeIfPresent(error, forKey: .error)
        try c.encode(events, forKey: .events)
    }

    /// What Today shows. Nothing until the calendar is connected and has synced: the setup
    /// (Google sign-in) is done on the Mac, and an empty "Calendar" box on the phone would
    /// only ask for something the phone cannot do.
    public enum Panel: Equatable, Sendable {
        case hidden
        case events([HubCalendarEvent])
        /// Google access ran out; the message says what Mastisk reported.
        case disconnected(String)
    }

    public var panel: Panel {
        switch status {
        case "connected": .events(events)
        case "disconnected": .disconnected(error ?? "Google Calendar needs to be connected again.")
        default: .hidden
        }
    }
}

// MARK: Client

extension MastiskAPI {
    public func projects() async throws -> [HubProject] {
        try await get([HubProject].self, "/api/projects")
    }

    public func project(slug: String) async throws -> HubProjectDetail {
        try await get(HubProjectDetail.self, "/api/projects/\(HubRequest.segment(slug))")
    }

    /// Ticks or unticks a milestone. `expectedText` is what the person saw: Mastisk refuses (409)
    /// when the line at that position has changed since.
    public func setMilestone(project slug: String, position: Int, done: Bool, expectedText: String) async throws {
        struct Body: Encodable { var done: Bool; var expected_text: String }
        _ = try await send(.patch, "/api/projects/\(HubRequest.segment(slug))/milestones/\(position)", body: json(Body(done: done, expected_text: expectedText)))
    }

    /// The routines of the day, morning first.
    public func routines() async throws -> [HubRoutine] {
        let groups = try await get([String: [HubRoutine]].self, "/api/routines")
        let known = HubRoutine.timesOfDay.flatMap { groups[$0] ?? [] }
        return known + groups.filter { !HubRoutine.timesOfDay.contains($0.key) }.values.flatMap { $0 }
    }

    /// Marks the routine done today, or takes it back: Mastisk flips it.
    @discardableResult
    public func toggleRoutine(slug: String) async throws -> HubRoutine {
        try await decode(HubRoutine.self, from: send(.post, "/api/routines/\(HubRequest.segment(slug))/toggle"))
    }

    /// The days of the last `days` on which the routine was done, `YYYY-MM-DD`.
    public func routineDays(slug: String, days: Int = 30) async throws -> [String] {
        struct Progress: Decodable { var completionDates: [String]; enum CodingKeys: String, CodingKey { case completionDates = "completion_dates" } }
        return try await get(Progress.self, "/api/routines/\(HubRequest.segment(slug))/progress", query: ["days": String(days)]).completionDates
    }

    public func people() async throws -> [HubPerson] {
        try await get([HubPerson].self, "/api/people")
    }

    public func person(slug: String) async throws -> HubPersonDetail {
        try await get(HubPersonDetail.self, "/api/people/\(HubRequest.segment(slug))")
    }

    /// Adds a line to the person's interactions, stamped now.
    public func addInteraction(person slug: String, text: String) async throws {
        struct Body: Encodable { var text: String }
        _ = try await send(.post, "/api/people/\(HubRequest.segment(slug))/interactions", body: json(Body(text: text)))
    }

    public func inventory() async throws -> HubInventory {
        try await get(HubInventory.self, "/api/inventory")
    }

    public func inventoryItem(id: String) async throws -> HubInventoryDetail {
        try await get(HubInventoryDetail.self, "/api/inventory/\(HubRequest.segment(id))")
    }

    public func contentItems() async throws -> [HubContentItem] {
        struct Page: Decodable { var items: [HubContentItem] }
        return try await get(Page.self, "/api/content").items
    }

    public func contentItem(slug: String) async throws -> HubContentDetail {
        try await get(HubContentDetail.self, "/api/content/\(HubRequest.segment(slug))")
    }

    /// Moves a piece to another stage of the pipeline.
    public func moveContent(slug: String, to stage: String) async throws {
        struct Body: Encodable { var status: String }
        _ = try await send(.patch, "/api/content/\(HubRequest.segment(slug))", body: json(Body(status: stage)))
    }

    public func quotes() async throws -> [HubQuote] {
        try await get([HubQuote].self, "/api/quotes")
    }

    public func quote(id: String) async throws -> HubQuoteDetail {
        try await get(HubQuoteDetail.self, "/api/quotes/\(HubRequest.segment(id))")
    }

    public func calendarToday(day: String) async throws -> HubCalendarToday {
        try await get(HubCalendarToday.self, "/api/calendar/today", query: ["date": day])
    }
}

// MARK: Store

extension HubStore {
    public func cachedProjects() -> HubSnapshot<[HubProject]>? { cached("projects") }
    public func refreshProjects() async throws -> HubSnapshot<[HubProject]> {
        try await refreshed("projects") { try await api.projects() }
    }
    public func cachedProject(_ slug: String) -> HubSnapshot<HubProjectDetail>? { cached("project:\(slug)") }
    public func refreshProject(_ slug: String) async throws -> HubSnapshot<HubProjectDetail> {
        try await refreshed("project:\(slug)") { try await api.project(slug: slug) }
    }

    public func cachedRoutines() -> HubSnapshot<[HubRoutine]>? { cached("routines") }
    public func refreshRoutines() async throws -> HubSnapshot<[HubRoutine]> {
        try await refreshed("routines") { try await api.routines() }
    }

    public func cachedPeople() -> HubSnapshot<[HubPerson]>? { cached("people") }
    public func refreshPeople() async throws -> HubSnapshot<[HubPerson]> {
        try await refreshed("people") { try await api.people() }
    }
    public func cachedPerson(_ slug: String) -> HubSnapshot<HubPersonDetail>? { cached("person:\(slug)") }
    public func refreshPerson(_ slug: String) async throws -> HubSnapshot<HubPersonDetail> {
        try await refreshed("person:\(slug)") { try await api.person(slug: slug) }
    }

    public func cachedInventory() -> HubSnapshot<HubInventory>? { cached("inventory") }
    public func refreshInventory() async throws -> HubSnapshot<HubInventory> {
        try await refreshed("inventory") { try await api.inventory() }
    }
    public func cachedInventoryItem(_ id: String) -> HubSnapshot<HubInventoryDetail>? { cached("inventory:\(id)") }
    public func refreshInventoryItem(_ id: String) async throws -> HubSnapshot<HubInventoryDetail> {
        try await refreshed("inventory:\(id)") { try await api.inventoryItem(id: id) }
    }

    public func cachedContent() -> HubSnapshot<[HubContentItem]>? { cached("content") }
    public func refreshContent() async throws -> HubSnapshot<[HubContentItem]> {
        try await refreshed("content") { try await api.contentItems() }
    }
    public func cachedContentItem(_ slug: String) -> HubSnapshot<HubContentDetail>? { cached("content:\(slug)") }
    public func refreshContentItem(_ slug: String) async throws -> HubSnapshot<HubContentDetail> {
        try await refreshed("content:\(slug)") { try await api.contentItem(slug: slug) }
    }

    public func cachedQuotes() -> HubSnapshot<[HubQuote]>? { cached("quotes") }
    public func refreshQuotes() async throws -> HubSnapshot<[HubQuote]> {
        try await refreshed("quotes") { try await api.quotes() }
    }
    public func cachedQuote(_ id: String) -> HubSnapshot<HubQuoteDetail>? { cached("quote:\(id)") }
    public func refreshQuote(_ id: String) async throws -> HubSnapshot<HubQuoteDetail> {
        try await refreshed("quote:\(id)") { try await api.quote(id: id) }
    }

    public func cachedCalendar(day: String) -> HubSnapshot<HubCalendarToday>? { cached("calendar:\(day)") }
    public func refreshCalendar(day: String) async throws -> HubSnapshot<HubCalendarToday> {
        try await refreshed("calendar:\(day)") { try await api.calendarToday(day: day) }
    }
}
