import Foundation

// The Mastisk routes behind the "thinking" screens: Today's focus, slipping and review lists,
// journal, open questions, digest history, wiki suggestions, learning, podcasts and
// roundtables. They are read through the cache like every other list (cached first, then a
// refresh), and the few writes here (focus, snooze, journal log, mood, suggestions) go
// straight to the server: each sets an absolute state or appends one line, and the screen
// says so when Mastisk cannot be reached rather than queueing something the person
// has since changed their mind about.

private extension KeyedDecodingContainer {
    func list<T: Decodable>(_ key: Key) throws -> [T] { try decodeIfPresent([T].self, forKey: key) ?? [] }
}

// MARK: Models

/// `GET /api/slipping`: something open that has gone quiet (a stale to-do or project).
public struct HubSlipping: Sendable, Equatable, Codable, Identifiable {
    public var entityType: String
    public var entityID: String
    public var title: String
    public var subtitle: String?
    public var domain: String?
    public var staleSince: String?
    public var isMuted: Bool
    public var id: String { "\(entityType):\(entityID)" }
    enum CodingKeys: String, CodingKey {
        case entityType = "entity_type", entityID = "entity_id", title, subtitle, domain, staleSince = "stale_since", isMuted = "slipping_muted"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entityType = try c.decode(String.self, forKey: .entityType)
        entityID = try c.decode(String.self, forKey: .entityID)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        domain = try c.decodeIfPresent(String.self, forKey: .domain)
        staleSince = try c.decodeIfPresent(String.self, forKey: .staleSince)
        isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
    }
}

/// `GET /api/needs-review`: an item Mastisk wants a person to look at again.
public struct HubNeedsReview: Sendable, Equatable, Codable, Identifiable {
    public var id: Int
    public var entityType: String
    public var entityID: String
    public var reason: String?
    public var title: String
    public var excerpt: String?
    /// The app path Mastisk would open, such as `/notes/12` or `/a/slug`.
    public var link: String?
    enum CodingKeys: String, CodingKey { case id, entityType = "entity_type", entityID = "entity_id", reason, title, excerpt, link }
}

/// `GET /api/resurface/{day}`: one old thought to revisit. 204 when there is none.
public struct HubResurface: Sendable, Equatable, Codable {
    public var kind: String
    public var title: String
    public var excerpt: String?
    public var link: String?
}

/// One row of `GET /api/journal`.
public struct HubJournalSummary: Sendable, Equatable, Codable, Identifiable {
    public var date: String
    public var mood: Int?
    public var energy: Int?
    public var logCount: Int
    public var hasReflections: Bool
    public var id: String { date }
    enum CodingKeys: String, CodingKey { case date, mood, energy, logCount = "log_count", hasReflections = "has_reflections" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(String.self, forKey: .date)
        mood = try c.decodeIfPresent(Int.self, forKey: .mood)
        energy = try c.decodeIfPresent(Int.self, forKey: .energy)
        logCount = try c.decodeIfPresent(Int.self, forKey: .logCount) ?? 0
        hasReflections = try c.decodeIfPresent(Bool.self, forKey: .hasReflections) ?? false
    }
}

/// `GET /api/open-questions`: the "Open questions" paragraph of each page that has one.
public struct HubOpenQuestion: Sendable, Equatable, Codable, Identifiable {
    public var articleID: String
    public var articleTitle: String
    public var articleKind: String?
    public var heading: String?
    /// HTML, as the wiki renders it.
    public var body: String
    public var updatedAt: String?
    public var id: String { "\(articleID)#\(heading ?? "")" }
    enum CodingKeys: String, CodingKey {
        case articleID = "article_id", articleTitle = "article_title", articleKind = "article_kind", heading, body, updatedAt = "updated_at"
    }
}

public struct HubOpenQuestions: Sendable, Equatable, Codable {
    public var questions: [HubOpenQuestion]
    /// Counts for the whole set, not this page.
    public var total: Int?
    public var articles: Int?
}

/// `GET /api/suggestions`: a concept the wiki mentions but has no page for.
public struct HubWikiSuggestion: Sendable, Equatable, Codable, Identifiable {
    public var slug: String
    public var title: String
    public var kind: String?
    public var occurrences: Int
    public var status: String
    public var referrers: [String]
    public var id: String { slug }
    enum CodingKeys: String, CodingKey { case slug, title, kind, occurrences, status, referrers }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slug = try c.decode(String.self, forKey: .slug)
        title = try c.decode(String.self, forKey: .title)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        occurrences = try c.decodeIfPresent(Int.self, forKey: .occurrences) ?? 1
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "pending"
        referrers = try c.list(.referrers)
    }
}

public enum HubSuggestionAction: String, Sendable { case promote, dismiss, restore }

/// `GET /api/learning/goals`: a topic being studied.
public struct HubLearningGoal: Sendable, Equatable, Codable, Identifiable {
    public var id: Int
    public var topic: String
    public var level: String?
    public var status: String
    public var targetDate: String?
    public var totalConcepts: Int
    public var taughtConcepts: Int
    public var masteredConcepts: Int
    public var dueReviews: Int
    /// Why Guru could not plan the syllabus; nil when it has or is still at it.
    public var syllabusError: String?
    public var isPlanning: Bool { status == "pending" && syllabusError == nil }
    enum CodingKeys: String, CodingKey {
        case id, topic, level, status, targetDate = "target_date", totalConcepts = "total_concepts"
        case taughtConcepts = "taught_concepts", masteredConcepts = "mastered_concepts", dueReviews = "due_reviews", syllabusError = "syllabus_error"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        topic = try c.decode(String.self, forKey: .topic)
        level = try c.decodeIfPresent(String.self, forKey: .level)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "active"
        targetDate = try c.decodeIfPresent(String.self, forKey: .targetDate)
        totalConcepts = try c.decodeIfPresent(Int.self, forKey: .totalConcepts) ?? 0
        taughtConcepts = try c.decodeIfPresent(Int.self, forKey: .taughtConcepts) ?? 0
        masteredConcepts = try c.decodeIfPresent(Int.self, forKey: .masteredConcepts) ?? 0
        dueReviews = try c.decodeIfPresent(Int.self, forKey: .dueReviews) ?? 0
        let error = try c.decodeIfPresent(String.self, forKey: .syllabusError)
        syllabusError = (error?.isEmpty ?? true) ? nil : error
    }
}

public struct HubLearning: Sendable, Equatable, Codable {
    public var goals: [HubLearningGoal]
    public var streak: Int
    public var dueReviews: Int
    /// What is the lesson of the day, when there is one.
    public var lessonTitle: String?
    public init(goals: [HubLearningGoal], streak: Int, dueReviews: Int, lessonTitle: String?) {
        self.goals = goals
        self.streak = streak
        self.dueReviews = dueReviews
        self.lessonTitle = lessonTitle
    }
}

/// `GET /api/learning/goals/{id}`: the goal and its syllabus.
public struct HubLearningGoalDetail: Sendable, Equatable, Codable {
    public struct Concept: Sendable, Equatable, Codable, Identifiable {
        public var id: Int
        public var title: String
        public var definition: String?
        public var tier: Int?
        /// "pending", "taught", "mastered".
        public var status: String
        public var dueAt: String?
        enum CodingKeys: String, CodingKey { case id, title, definition, tier, status, dueAt = "due_at" }
    }
    public var goal: HubLearningGoal
    public var syllabus: [Concept]
    public var description: String?
    /// Newest first, at most 30.
    public var lessons: [GuruLessonStub]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        goal = try HubLearningGoal(from: decoder)
        syllabus = try c.decodeIfPresent([Concept].self, forKey: .syllabus) ?? []
        description = try c.decodeIfPresent(String.self, forKey: .description)
        lessons = try c.decodeIfPresent([GuruLessonStub].self, forKey: .lessons) ?? []
    }
    public func encode(to encoder: Encoder) throws {
        try goal.encode(to: encoder)
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(syllabus, forKey: .syllabus)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encode(lessons, forKey: .lessons)
    }
    private enum Keys: String, CodingKey { case syllabus, description, lessons }
}

/// `GET /api/podcasts`: an article made from a podcast episode or a video.
public struct HubPodcast: Sendable, Equatable, Codable, Identifiable {
    public var articleID: String
    public var articleTitle: String
    /// HTML.
    public var articleSummary: String?
    public var sourceKind: String?
    public var sourceTitle: String?
    public var sourceAuthor: String?
    public var sourcePublishedAt: String?
    public var durationSeconds: Int?
    public var id: String { articleID }
    enum CodingKeys: String, CodingKey {
        case articleID = "article_id", articleTitle = "article_title", articleSummary = "article_summary", sourceKind = "source_kind"
        case sourceTitle = "source_title", sourceAuthor = "source_author", sourcePublishedAt = "source_published_at", durationSeconds = "source_duration_sec"
    }
}

/// `GET /api/roundtables`: several models asked the same question, and the synthesis.
public struct HubRoundtable: Sendable, Equatable, Codable, Identifiable {
    public var id: Int
    public var inputType: String?
    public var status: String
    public var preview: String?
    public var createdAt: String?
    public var prompt: String?
    public var synthesis: String?
    public var perspectives: [Perspective]

    public struct Perspective: Sendable, Equatable, Codable, Identifiable {
        public var id: Int
        public var backend: String
        public var model: String?
        public var content: String?
    }

    enum CodingKeys: String, CodingKey {
        case id, inputType = "input_type", status, preview = "synthesis_preview", createdAt = "created_at", prompt, synthesis, perspectives
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        inputType = try c.decodeIfPresent(String.self, forKey: .inputType)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "done"
        preview = try c.decodeIfPresent(String.self, forKey: .preview)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt)
        synthesis = try c.decodeIfPresent(String.self, forKey: .synthesis)
        perspectives = try c.list(.perspectives)
    }
}

// MARK: Client

extension MastiskAPI {
    /// One day's digest: `date` is `YYYY-MM-DD`.
    public func digest(date: String) async throws -> HubDigest {
        try await get(HubDigest.self, "/api/digest", query: ["date": date])
    }

    /// Days of `month` that have a digest.
    public func digestDays(year: Int, month: Int) async throws -> [String] {
        struct Page: Decodable { var activeDates: [String]; enum CodingKeys: String, CodingKey { case activeDates = "active_dates" } }
        return try await get(Page.self, "/api/digest/calendar", query: ["year": String(year), "month": String(month)]).activeDates
    }

    public func focus(day: String) async throws -> [HubTask] {
        try await get([HubTask].self, "/api/focus/\(HubRequest.segment(day))")
    }

    @discardableResult
    public func addFocus(day: String, taskUID: String) async throws -> [HubTask] {
        struct Body: Encodable { var task_uid: String }
        return try await decode([HubTask].self, from: send(.post, "/api/focus/\(HubRequest.segment(day))", body: json(Body(task_uid: taskUID))))
    }

    @discardableResult
    public func removeFocus(day: String, taskUID: String) async throws -> [HubTask] {
        try await decode([HubTask].self, from: send(.delete, "/api/focus/\(HubRequest.segment(day))/\(HubRequest.segment(taskUID))"))
    }

    public func slipping() async throws -> [HubSlipping] {
        try await get([HubSlipping].self, "/api/slipping")
    }

    public func snooze(_ item: HubSlipping, days: Int = 7) async throws {
        struct Body: Encodable { var days: Int }
        _ = try await send(.post, slippingPath(item, "snooze"), body: json(Body(days: days)))
    }

    public func setMuted(_ item: HubSlipping, _ muted: Bool) async throws {
        _ = try await send(.post, slippingPath(item, muted ? "mute" : "unmute"))
    }

    private func slippingPath(_ item: HubSlipping, _ action: String) -> String {
        "/api/slipping/\(HubRequest.segment(item.entityType))/\(HubRequest.segment(item.entityID))/\(action)"
    }

    public func needsReview() async throws -> [HubNeedsReview] {
        try await get([HubNeedsReview].self, "/api/needs-review")
    }

    public func dismissNeedsReview(id: Int) async throws {
        _ = try await send(.post, "/api/needs-review/\(id)/dismiss")
    }

    /// Nil when Mastisk has nothing to resurface that day (204).
    public func resurface(day: String) async throws -> HubResurface? {
        let response = try await send(.get, "/api/resurface/\(HubRequest.segment(day))")
        return response.body.isEmpty ? nil : try decode(HubResurface.self, from: response)
    }

    public func journal(limit: Int = 60) async throws -> [HubJournalSummary] {
        try await get([HubJournalSummary].self, "/api/journal", query: ["limit": String(limit)])
    }

    /// Adds a timestamped line under the day's Log (creating the day when needed).
    public func appendJournalLog(day: String, text: String) async throws {
        struct Body: Encodable { var text: String }
        _ = try await send(.post, "/api/journal/\(HubRequest.segment(day))/log", body: json(Body(text: text)))
    }

    /// Sets the day's mood and energy (1 to 5). A nil leaves that one as it is.
    public func setJournalMood(day: String, mood: Int?, energy: Int?) async throws {
        struct Body: Encodable { var mood: Int?; var energy: Int?
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: Keys.self)
                try c.encodeIfPresent(mood, forKey: .mood)
                try c.encodeIfPresent(energy, forKey: .energy)
            }
            enum Keys: String, CodingKey { case mood, energy }
        }
        _ = try await send(.patch, "/api/journal/\(HubRequest.segment(day))", body: json(Body(mood: mood, energy: energy)))
    }

    /// `kind` is a page kind ("Concept"), `text` narrows by page title or question; both need a
    /// Mastisk that has them (older ones ignore them and answer with everything).
    public func openQuestions(limit: Int = 100, offset: Int = 0, kind: String? = nil, text: String? = nil) async throws -> HubOpenQuestions {
        var query = ["limit": String(limit), "offset": String(offset)]
        if let kind { query["kind"] = kind }
        if let text, !text.isEmpty { query["q"] = text }
        return try await get(HubOpenQuestions.self, "/api/open-questions", query: query, timeout: 30)
    }

    public func wikiSuggestions(status: String = "pending") async throws -> [HubWikiSuggestion] {
        struct Page: Decodable { var suggestions: [HubWikiSuggestion] }
        return try await get(Page.self, "/api/suggestions", query: ["status": status]).suggestions
    }

    public func decide(suggestion slug: String, _ action: HubSuggestionAction) async throws {
        _ = try await send(.post, "/api/suggestions/\(HubRequest.segment(slug))/\(action.rawValue)")
    }

    public func learning() async throws -> HubLearning {
        struct Today: Decodable {
            struct Lesson: Decodable { var title: String? }
            var lesson: Lesson?
            var dueReviews: Int?
            var streak: Int?
            enum CodingKeys: String, CodingKey { case lesson, dueReviews = "due_reviews", streak }
        }
        struct Goals: Decodable { var goals: [HubLearningGoal] }
        let goals = try await get(Goals.self, "/api/learning/goals").goals
        let today = try? await get(Today.self, "/api/learning/today")
        return HubLearning(goals: goals, streak: today?.streak ?? 0, dueReviews: today?.dueReviews ?? goals.reduce(0) { $0 + $1.dueReviews },
                           lessonTitle: today?.lesson?.title)
    }

    public func learningGoal(id: Int) async throws -> HubLearningGoalDetail {
        try await get(HubLearningGoalDetail.self, "/api/learning/goals/\(id)")
    }

    public func podcasts(limit: Int = 100) async throws -> [HubPodcast] {
        struct Page: Decodable { var items: [HubPodcast] }
        return try await get(Page.self, "/api/podcasts", query: ["limit": String(limit)]).items
    }

    public func roundtables(limit: Int = 50) async throws -> [HubRoundtable] {
        try await get([HubRoundtable].self, "/api/roundtables", query: ["limit": String(limit)])
    }

    public func roundtable(id: Int) async throws -> HubRoundtable {
        try await get(HubRoundtable.self, "/api/roundtables/\(id)")
    }
}

// MARK: Store

extension HubStore {
    public func cachedFocus(day: String) -> HubSnapshot<[HubTask]>? { cached("focus:\(day)") }
    public func refreshFocus(day: String) async throws -> HubSnapshot<[HubTask]> {
        try await refreshed("focus:\(day)") { try await api.focus(day: day) }
    }

    public func cachedSlipping() -> HubSnapshot<[HubSlipping]>? { cached("slipping") }
    public func refreshSlipping() async throws -> HubSnapshot<[HubSlipping]> {
        try await refreshed("slipping") { try await api.slipping() }
    }

    public func cachedNeedsReview() -> HubSnapshot<[HubNeedsReview]>? { cached("needs-review") }
    public func refreshNeedsReview() async throws -> HubSnapshot<[HubNeedsReview]> {
        try await refreshed("needs-review") { try await api.needsReview() }
    }

    public func cachedJournalList() -> HubSnapshot<[HubJournalSummary]>? { cached("journal-list") }
    public func refreshJournalList() async throws -> HubSnapshot<[HubJournalSummary]> {
        try await refreshed("journal-list") { try await api.journal() }
    }

    public func cachedOpenQuestions() -> HubSnapshot<HubOpenQuestions>? { cached("open-questions") }
    public func refreshOpenQuestions() async throws -> HubSnapshot<HubOpenQuestions> {
        try await refreshed("open-questions") { try await api.openQuestions() }
    }

    public func cachedDigest(date: String) -> HubSnapshot<HubDigest>? { cached("digest:\(date)") }
    public func refreshDigest(date: String) async throws -> HubSnapshot<HubDigest> {
        try await refreshed("digest:\(date)") { try await api.digest(date: date) }
    }

    public func cachedDigestDays(year: Int, month: Int) -> HubSnapshot<[String]>? { cached("digest-days:\(year)-\(month)") }
    public func refreshDigestDays(year: Int, month: Int) async throws -> HubSnapshot<[String]> {
        try await refreshed("digest-days:\(year)-\(month)") { try await api.digestDays(year: year, month: month) }
    }

    public func cachedWikiSuggestions() -> HubSnapshot<[HubWikiSuggestion]>? { cached("wiki-suggestions") }
    public func refreshWikiSuggestions() async throws -> HubSnapshot<[HubWikiSuggestion]> {
        try await refreshed("wiki-suggestions") { try await api.wikiSuggestions() }
    }

    public func cachedLearning() -> HubSnapshot<HubLearning>? { cached("learning") }
    public func refreshLearning() async throws -> HubSnapshot<HubLearning> {
        try await refreshed("learning") { try await api.learning() }
    }

    public func cachedPodcasts() -> HubSnapshot<[HubPodcast]>? { cached("podcasts") }
    public func refreshPodcasts() async throws -> HubSnapshot<[HubPodcast]> {
        try await refreshed("podcasts") { try await api.podcasts() }
    }

    public func cachedRoundtables() -> HubSnapshot<[HubRoundtable]>? { cached("roundtables") }
    public func refreshRoundtables() async throws -> HubSnapshot<[HubRoundtable]> {
        try await refreshed("roundtables") { try await api.roundtables() }
    }
}
