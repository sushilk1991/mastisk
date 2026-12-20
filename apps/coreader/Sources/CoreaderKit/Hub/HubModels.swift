import Foundation

// Wire models for the Mastisk routes the Hub uses. Each one lists the route code it was
// read from. Decoding is deliberately tolerant: unknown keys are ignored, lists default to
// empty, and only the few fields a screen cannot do without are required. A payload that
// lacks one of those fails that single call with `HubError.badResponse`, never the app.

extension KeyedDecodingContainer {
    fileprivate func list<T: Decodable>(_ key: Key) throws -> [T] { try decodeIfPresent([T].self, forKey: key) ?? [] }
    fileprivate func flag(_ key: Key) throws -> Bool { try decodeIfPresent(Bool.self, forKey: key) ?? false }
}

/// A server timestamp as text. Mastisk writes SQLite `DATETIME` values, which arrive as
/// either ISO 8601 or `YYYY-MM-DD HH:MM:SS` (UTC, no zone).
public enum HubDate {
    public static func parse(_ text: String?) -> Date? {
        guard var text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if text.count > 10, text[text.index(text.startIndex, offsetBy: 10)] == " " {
            text = String(text.prefix(10)) + "T" + text.dropFirst(11)
        }
        let hasZone = text.hasSuffix("Z") || text.range(of: #"[+-]\d{2}:?\d{2}$"#, options: .regularExpression) != nil
        return ISODate.parse(hasZone || text.count <= 10 ? text : text + "Z")
    }
}

// MARK: Health

/// `GET /api/health`: app.py.
public struct HubHealth: Sendable, Equatable, Decodable {
    public var ok: Bool
    public var publicURL: String?
    /// The daemon's own identity, stable across address changes. Absent from older daemons.
    public var instanceID: String?
    enum CodingKeys: String, CodingKey { case ok, publicURL = "public_url", instanceID = "instance_id" }
}

// MARK: Growth

/// `GET /api/stats/growth`: routes/stats_route.py. One row per week, oldest first, with
/// weeks that had nothing present as zeros.
public struct HubGrowth: Sendable, Equatable, Codable {
    public struct Week: Sendable, Equatable, Codable {
        /// The Monday of the week, "2026-12-14" (UTC).
        public var week: String
        public var articles: Int
        public var notes: Int
        public var byKind: [String: Int]
        enum CodingKeys: String, CodingKey { case week, articles, notes, byKind = "by_kind" }
    }
    public var weeks: [Week]
}

// MARK: Digest

/// `GET /api/digest`: routes/digest_route.py.
public struct HubDigest: Sendable, Equatable, Codable {
    public struct Counter: Sendable, Equatable, Codable {
        public var label: String
        public var value: Int
    }
    public struct Thread: Sendable, Equatable, Codable, Identifiable {
        public struct Scores: Sendable, Equatable, Codable {
            public var quality: Double?
            public var interest: Double?
            public var final: Double?
        }
        public var articleID: String
        public var title: String
        public var body: String?
        public var sources: Int?
        public var links: [String]
        public var scores: Scores?
        /// "yes", "no" or nil.
        public var feedback: String?
        public var id: String { articleID }

        enum CodingKeys: String, CodingKey { case articleID = "article_id", title, body, sources, links, scores, feedback }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            articleID = try c.decode(String.self, forKey: .articleID)
            title = try c.decode(String.self, forKey: .title)
            body = try c.decodeIfPresent(String.self, forKey: .body)
            sources = try c.decodeIfPresent(Int.self, forKey: .sources)
            links = try c.list(.links)
            scores = try c.decodeIfPresent(Scores.self, forKey: .scores)
            feedback = try c.decodeIfPresent(String.self, forKey: .feedback)
        }
    }

    /// `YYYY-MM-DD` the digest is for.
    public var isoDate: String
    /// Display label such as "Tue · Dec 15".
    public var date: String?
    public var prevDate: String?
    public var nextDate: String?
    public var summary: String?
    public var counters: [Counter]
    public var threads: [Thread]
    /// Titles of what the agents have queued.
    public var queue: [String]
    /// How many pages the ranker looked at and how many it put in `threads`.
    public var meta: Meta?

    public struct Meta: Sendable, Equatable, Codable {
        public var considered: Int?
        public var selected: Int?
    }

    enum CodingKeys: String, CodingKey { case isoDate = "iso_date", date, prevDate = "prev_date", nextDate = "next_date", summary, counters, threads, queue, meta }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isoDate = try c.decode(String.self, forKey: .isoDate)
        date = try c.decodeIfPresent(String.self, forKey: .date)
        prevDate = try c.decodeIfPresent(String.self, forKey: .prevDate)
        nextDate = try c.decodeIfPresent(String.self, forKey: .nextDate)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        counters = try c.list(.counters)
        threads = try c.list(.threads)
        queue = try c.list(.queue)
        meta = try? c.decodeIfPresent(Meta.self, forKey: .meta)
    }
}

// MARK: Articles

/// One row of `GET /api/articles` (`{"articles": [...]}`): routes/articles.py, a raw
/// `articles` table row. The body is left out; fetch the article for that.
public struct HubArticleSummary: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var kind: String
    public var title: String
    public var summary: String?
    public var updatedAt: String?
    public var readingMinutes: Int?
    public var heroImageURL: String?
    enum CodingKeys: String, CodingKey {
        case id, kind, title, summary, updatedAt = "updated_at", readingMinutes = "reading_minutes", heroImageURL = "hero_image_url"
    }
}

/// One kind of wiki page and how many there are.
public struct HubKindCount: Sendable, Equatable, Codable {
    public var kind: String
    public var count: Int
    public init(kind: String, count: Int) { self.kind = kind; self.count = count }
}

/// `GET /api/vault/file`.
public struct HubVaultFile: Sendable, Equatable, Decodable {
    public var path: String
    public var content: String
    public var sha256: String
    enum CodingKeys: String, CodingKey { case path, content, sha256 = "content_sha256" }
}

/// `GET /api/articles/{id}`: routes/articles.py via db/queries.py `get_article`.
public struct HubArticle: Sendable, Equatable, Codable, Identifiable {
    public struct Section: Sendable, Equatable, Codable {
        public var h: String?
        public var body: String?
        public var kind: String?
    }
    public struct Related: Sendable, Equatable, Codable {
        public var id: String
        public var label: String?
        public var weight: Double?
        public init(id: String, label: String?, weight: Double? = nil) { self.id = id; self.label = label; self.weight = weight }
    }
    public struct Source: Sendable, Equatable, Codable {
        public var kind: String?
        public var title: String?
        public var url: String?
        public var date: String?
    }
    /// A page that links here.
    public struct Backlink: Sendable, Equatable, Codable {
        public var id: String
        public var title: String?
    }
    public var id: String
    public var kind: String
    public var title: String
    public var summary: String?
    public var bodyMarkdown: String
    public var updatedAt: String?
    /// "3 min" (the server formats it).
    public var readingTime: String?
    public var heroImageURL: String?
    public var sections: [Section]
    public var related: [Related]
    public var backlinks: [Backlink]
    public var sourceList: [Source]

    enum CodingKeys: String, CodingKey {
        case id, kind, title, summary, bodyMarkdown = "body_md", updatedAt = "updated_at", readingTime, heroImageURL = "heroImageUrl", sections, related, backlinks = "backlinkList", sourceList
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        title = try c.decode(String.self, forKey: .title)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        bodyMarkdown = try c.decodeIfPresent(String.self, forKey: .bodyMarkdown) ?? ""
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
        readingTime = try c.decodeIfPresent(String.self, forKey: .readingTime)
        heroImageURL = try c.decodeIfPresent(String.self, forKey: .heroImageURL)
        sections = try c.list(.sections)
        related = try c.list(.related)
        backlinks = try c.list(.backlinks)
        sourceList = try c.list(.sourceList)
    }
}

// MARK: Tweet threads

/// `/api/tweet-threads`: a draft X thread Mastisk writes from the wiki. Nothing here posts anywhere.
public struct HubTweetThread: Sendable, Equatable, Decodable, Identifiable {
    public enum Status: String, Sendable, Decodable { case pending, running, done, failed }
    public struct Source: Sendable, Equatable, Decodable {
        public var title: String?
        public var url: String?
    }
    public var id: Int
    public var title: String?
    public var theme: String
    public var status: Status
    /// One string per post.
    public var posts: [String]
    public var sources: [Source]
    public var error: String?
    public var createdAt: String

    /// Still being written: the screen polls until it is not.
    public var isWorking: Bool { status == .pending || status == .running }

    public var createdDate: Date? { HubDate.parse(createdAt) }

    /// The thread as one text, a blank line between posts.
    public var allText: String { posts.joined(separator: "\n\n") }

    enum CodingKeys: String, CodingKey { case id, title, theme, status, posts = "thread", sources, error, createdAt = "created_at" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? ""
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? .failed
        posts = try c.list(.posts)
        sources = try c.list(.sources)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
    }
}

// MARK: Search

/// One hit of `GET /api/search`: routes/search.py, shaped by db/queries.py `_search_result`.
/// `snippet` marks matches with STX (U+0002) before and ETX (U+0003) after.
public struct HubSearchResult: Sendable, Equatable, Decodable, Identifiable {
    public var kind: String
    /// The id within its kind: a note id and an article slug can look alike.
    public var targetID: String
    public var title: String
    public var subtitle: String?
    public var snippet: String?
    public var linkTarget: String?
    public var score: Double?
    public var id: String { "\(kind):\(targetID)" }
    enum CodingKeys: String, CodingKey { case kind, targetID = "id", title, subtitle, snippet, linkTarget = "link_target", score }
}

// MARK: Notes

/// A note from `GET /api/notes` (summary) or `GET /api/notes/{id}` (adds `body` and links):
/// routes/notes.py `_note_summary` / `_note_detail`.
public struct HubNote: Sendable, Equatable, Codable, Identifiable {
    public struct Link: Sendable, Equatable, Codable {
        public var articleID: String
        public var title: String?
        enum CodingKeys: String, CodingKey { case articleID = "article_id", title }
    }
    public var id: Int
    public var slug: String?
    /// The note's file in the vault, which is what an edit writes to.
    public var path: String?
    public var source: String?
    public var createdAt: String?
    public var classification: String?
    public var summary: String?
    public var tags: [String]
    public var escalationState: String?
    /// Only in the detail answer.
    public var body: String?
    public var deletedAt: String?
    public var relatedArticles: [Link]

    public var createdDate: Date? { HubDate.parse(createdAt) }

    enum CodingKeys: String, CodingKey {
        case id, slug, path, source, createdAt = "created_at", classification, summary, tags
        case escalationState = "escalation_state", body, deletedAt = "deleted_at", relatedArticles = "related_articles"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        slug = try c.decodeIfPresent(String.self, forKey: .slug)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        classification = try c.decodeIfPresent(String.self, forKey: .classification)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        tags = try c.list(.tags)
        escalationState = try c.decodeIfPresent(String.self, forKey: .escalationState)
        body = try c.decodeIfPresent(String.self, forKey: .body)
        deletedAt = try c.decodeIfPresent(String.self, forKey: .deletedAt)
        relatedArticles = try c.list(.relatedArticles)
    }
}

/// `POST /api/notes` answer: routes/notes.py `capture_note`. Nothing in it is needed to
/// treat the write as done, so nothing is required.
public struct HubCreatedNote: Sendable, Equatable, Decodable {
    public var id: Int?
    public var slug: String?
    public var createdAt: String?
    enum CodingKeys: String, CodingKey { case id, slug, createdAt = "created_at" }
}

/// What `POST /api/notes` accepts as `source`.
public enum HubNoteSource: String, Sendable, Codable { case pwa, cli }

/// What a note answers: the page and the question on it (`POST /api/notes` `context`).
public struct HubNoteContext: Sendable, Equatable, Codable {
    public var articleID: String
    public var sectionHeading: String
    public var questionHTML: String
    public init(articleID: String, sectionHeading: String, questionHTML: String) {
        self.articleID = articleID
        self.sectionHeading = sectionHeading
        self.questionHTML = questionHTML
    }
    enum CodingKeys: String, CodingKey { case articleID = "article_id", sectionHeading = "section_heading", questionHTML = "question_html" }
}

// MARK: Tasks

/// A task from `/api/tasks`: tasks/sync.py `_task_row` (a `tasks` table row).
public struct HubTask: Sendable, Equatable, Codable, Identifiable {
    public var uid: String
    public var text: String
    public var checked: Bool
    /// "open" or "done".
    public var status: String?
    public var hostPath: String?
    public var due: String?
    public var scheduled: String?
    public var priority: String?
    public var domain: String?
    public var project: String?
    public var recurrence: String?
    public var tags: [String]
    public var links: [String]
    public var needsTriage: Bool
    public var id: String { uid }

    public init(uid: String, text: String, checked: Bool = false, status: String? = nil, hostPath: String? = nil, due: String? = nil,
                scheduled: String? = nil, priority: String? = nil, domain: String? = nil, project: String? = nil,
                recurrence: String? = nil, tags: [String] = [], links: [String] = [], needsTriage: Bool = false) {
        self.uid = uid
        self.text = text
        self.checked = checked
        self.status = status
        self.hostPath = hostPath
        self.due = due
        self.scheduled = scheduled
        self.priority = priority
        self.domain = domain
        self.project = project
        self.recurrence = recurrence
        self.tags = tags
        self.links = links
        self.needsTriage = needsTriage
    }

    enum CodingKeys: String, CodingKey {
        case uid, text, checked, status, hostPath = "host_path", due, scheduled, priority, domain, project, recurrence
        case tags, links, needsTriage = "needs_triage"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uid = try c.decode(String.self, forKey: .uid)
        text = try c.decode(String.self, forKey: .text)
        checked = try c.decode(Bool.self, forKey: .checked)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        hostPath = try c.decodeIfPresent(String.self, forKey: .hostPath)
        due = try c.decodeIfPresent(String.self, forKey: .due)
        scheduled = try c.decodeIfPresent(String.self, forKey: .scheduled)
        priority = try c.decodeIfPresent(String.self, forKey: .priority)
        domain = try c.decodeIfPresent(String.self, forKey: .domain)
        project = try c.decodeIfPresent(String.self, forKey: .project)
        recurrence = try c.decodeIfPresent(String.self, forKey: .recurrence)
        tags = try c.list(.tags)
        links = try c.list(.links)
        needsTriage = try c.flag(.needsTriage)
    }
}

/// Body of `POST /api/tasks`: routes/tasks.py `TaskCreate` (`host_path` is left out; the
/// server files the task in today's journal or the project).
public struct HubTaskDraft: Sendable, Equatable, Codable {
    public var text: String
    public var project: String?
    public var due: String?
    public var scheduled: String?
    public var recurrence: String?
    /// "high", "medium" or "low".
    public var priority: String?
    public var tags: [String]
    public var links: [String]

    public init(text: String, project: String? = nil, due: String? = nil, scheduled: String? = nil,
                recurrence: String? = nil, priority: String? = nil, tags: [String] = [], links: [String] = []) {
        self.text = text
        self.project = project
        self.due = due
        self.scheduled = scheduled
        self.recurrence = recurrence
        self.priority = priority
        self.tags = tags
        self.links = links
    }
}

/// One field of a task patch: leave alone (nil in `HubTaskPatch`), set, or clear. The server
/// tells "absent" from "null", so the difference has to survive encoding.
public enum HubFieldChange<Value: Sendable & Equatable & Codable>: Sendable, Equatable {
    case set(Value)
    case clear
}

/// Body of `PATCH /api/tasks/{uid}`: routes/tasks.py `TaskPatch`. Checking a task is not
/// here; that is `MastiskAPI.setChecked`.
public struct HubTaskPatch: Sendable, Equatable, Codable {
    /// New wording; nil leaves it alone (it cannot be cleared).
    public var text: String?
    /// All the tags the task should have after the change; nil leaves them alone, empty clears.
    public var tags: [String]?
    public var due: HubFieldChange<String>?
    public var scheduled: HubFieldChange<String>?
    public var recurrence: HubFieldChange<String>?
    public var priority: HubFieldChange<String>?
    public var stalenessDays: HubFieldChange<Int>?

    public init(text: String? = nil, tags: [String]? = nil, due: HubFieldChange<String>? = nil, scheduled: HubFieldChange<String>? = nil,
                recurrence: HubFieldChange<String>? = nil, priority: HubFieldChange<String>? = nil, stalenessDays: HubFieldChange<Int>? = nil) {
        self.text = text
        self.tags = tags
        self.due = due
        self.scheduled = scheduled
        self.recurrence = recurrence
        self.priority = priority
        self.stalenessDays = stalenessDays
    }

    enum CodingKeys: String, CodingKey { case text, tags, due, scheduled, recurrence, priority, stalenessDays = "staleness_days" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        tags = try c.decodeIfPresent([String].self, forKey: .tags)
        func field<V: Sendable & Equatable & Codable>(_ key: CodingKeys) throws -> HubFieldChange<V>? {
            guard c.contains(key) else { return nil }
            return try c.decodeNil(forKey: key) ? .clear : .set(try c.decode(V.self, forKey: key))
        }
        due = try field(.due)
        scheduled = try field(.scheduled)
        recurrence = try field(.recurrence)
        priority = try field(.priority)
        stalenessDays = try field(.stalenessDays)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(tags, forKey: .tags)
        func put<V: Sendable & Equatable & Codable>(_ change: HubFieldChange<V>?, _ key: CodingKeys) throws {
            switch change {
            case nil: break
            case .clear?: try c.encodeNil(forKey: key)
            case .set(let value)?: try c.encode(value, forKey: key)
            }
        }
        try put(due, .due)
        try put(scheduled, .scheduled)
        try put(recurrence, .recurrence)
        try put(priority, .priority)
        try put(stalenessDays, .stalenessDays)
    }

    public var isEmpty: Bool { self == HubTaskPatch() }
}

// MARK: Capture

/// What a capture is filed as, when the person chooses; nil lets Mastisk decide.
public enum HubCaptureKind: String, Sendable, Codable, CaseIterable, Identifiable {
    case task, note, journal
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .task: "To-do"
        case .note: "Note"
        case .journal: "Journal"
        }
    }
}

/// `POST /api/quick-capture` answer: routes/capture.py. The server files a capture as a
/// note, task, journal line and more; `id` is a note id, task uid, date or slug.
public struct HubCaptureResult: Sendable, Equatable, Decodable {
    public var id: String?
    /// "task", "journal", "note", "inbox" (the router was not sure), or another file type
    /// ("person", "quote", "project_update"...).
    public var type: String?
    public var destination: String?
    public var needsTriage: Bool?
    /// The text as it was filed.
    public var body: String?
    /// A to-do's due date or datetime.
    public var due: String?
    /// Names this item for `POST /api/triage/{id}/reclassify`, which works right after filing.
    public var triageID: String?
    enum CodingKeys: String, CodingKey { case id, type, destination, needsTriage = "needs_triage", body, due, triageID = "triage_id" }

    public init(id: String? = nil, type: String? = nil, destination: String? = nil, needsTriage: Bool? = nil,
                body: String? = nil, due: String? = nil, triageID: String? = nil) {
        self.id = id
        self.type = type
        self.destination = destination
        self.needsTriage = needsTriage
        self.body = body
        self.due = due
        self.triageID = triageID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let text = try? c.decodeIfPresent(String.self, forKey: .id) {
            id = text
        } else if let number = try? c.decodeIfPresent(Int.self, forKey: .id) {
            id = String(number)
        }
        type = try c.decodeIfPresent(String.self, forKey: .type)
        destination = try c.decodeIfPresent(String.self, forKey: .destination)
        needsTriage = try c.decodeIfPresent(Bool.self, forKey: .needsTriage)
        body = try c.decodeIfPresent(String.self, forKey: .body)
        due = try c.decodeIfPresent(String.self, forKey: .due)
        triageID = try c.decodeIfPresent(String.self, forKey: .triageID)
    }
}

/// `POST /api/quick-capture/preview` answer: what the server can say without asking a model.
public struct HubCapturePreview: Sendable, Equatable, Decodable {
    /// Set only when a command phrase ("remind me to", "log that") fixes the kind: "task",
    /// "journal", "project_update", "quote", "inventory", "content" or "routine_done".
    public var kind: String?
    /// The date or datetime the text resolves to (a to-do's due date if it becomes one).
    public var due: String?
    public init(kind: String? = nil, due: String? = nil) {
        self.kind = kind
        self.due = due
    }
}

/// A reminder from `GET /api/reminders`: reminders.py. A to-do's own is `entityType == "task"`.
public struct HubReminder: Sendable, Equatable, Codable, Identifiable {
    public var id: Int
    public var entityType: String?
    public var entityID: String?
    /// ISO 8601 with offset, UTC.
    public var fireAt: String
    /// "task_due" (made from the due time) or "custom" (set by hand).
    public var kind: String
    public var status: String
    public init(id: Int, entityType: String? = nil, entityID: String? = nil, fireAt: String, kind: String = "custom", status: String = "pending") {
        self.id = id
        self.entityType = entityType
        self.entityID = entityID
        self.fireAt = fireAt
        self.kind = kind
        self.status = status
    }
    enum CodingKeys: String, CodingKey { case id, entityType = "entity_type", entityID = "entity_id", fireAt = "fire_at", kind, status }
}

/// One capture the router was unsure about, from `GET /api/triage`: capture/triage.py.
public struct HubTriageItem: Sendable, Equatable, Codable, Identifiable {
    /// "task:<uid>", "note:<id>", "journal:<date>:<line>", "content:<slug>"...
    public var id: String
    /// What it is stored as: "task", "note", "journal", "project_update", "content".
    public var kind: String
    /// What the router guessed: "task", "inbox", "quote"...
    public var detectedType: String
    public var originalText: String
    enum CodingKeys: String, CodingKey { case id, kind, detectedType = "detected_type", originalText = "original_text" }
    public init(id: String, kind: String, detectedType: String, originalText: String) {
        self.id = id
        self.kind = kind
        self.detectedType = detectedType
        self.originalText = originalText
    }
}

/// Where `POST /api/triage/{id}/reclassify` can file an item. `dismiss` keeps it as it is
/// and stops asking.
public enum HubTriageTarget: String, Sendable, Codable, CaseIterable {
    case task, note, journal, dismiss
}

// MARK: Ask

/// `POST /api/ask` answer: routes/ask.py. `sources` are the ones the answer cites.
public struct HubAnswer: Sendable, Equatable, Decodable {
    public struct Source: Sendable, Equatable, Decodable {
        /// "S7": what the answer's `[S7]` marker points at.
        public var ref: String?
        public var id: String?
        public var kind: String?
        public var title: String?
        public var href: String?
        public var excerpt: String?
    }
    public var answer: String
    public var provider: String?
    public var researchStatus: String?
    public var sources: [Source]
    public var conversationID: String?

    enum CodingKeys: String, CodingKey { case answer, provider, researchStatus = "research_status", sources, conversationID = "conversation_id" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        answer = try c.decode(String.self, forKey: .answer)
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        researchStatus = try c.decodeIfPresent(String.self, forKey: .researchStatus)
        sources = try c.list(.sources)
        conversationID = try c.decodeIfPresent(String.self, forKey: .conversationID)
    }
}

/// What an Ask thread is about: an article, a raw note, a Coreader book or a digest day.
/// The server keeps it on the conversation (`scope` in `/api/ask/conversations`) and takes
/// it back on each question as `article_id`, `note_id`, `book_slug` or `digest_date`.
public struct HubAskScope: Sendable, Equatable, Hashable, Codable {
    public enum Kind: String, Sendable, Codable { case article, note, book, digest }

    public var kind: Kind
    /// Article id, note id, the book's folder name, or `YYYY-MM-DD`.
    public var id: String
    /// What the chip shows: the title, or the start of the note.
    public var label: String

    public init(kind: Kind, id: String, label: String) {
        self.kind = kind
        self.id = id
        self.label = label
    }

    public static func article(id: String, title: String) -> HubAskScope { .init(kind: .article, id: id, label: title) }
    public static func note(id: Int, label: String) -> HubAskScope { .init(kind: .note, id: String(id), label: label) }
    public static func digest(isoDate: String, label: String?) -> HubAskScope {
        .init(kind: .digest, id: isoDate, label: label.map { "Digest \($0)" } ?? "Digest \(isoDate)")
    }
    /// A book of the Coreader library, named by its folder (the server's `slug`).
    public static func book(_ entry: BookEntry) -> HubAskScope {
        .init(kind: .book, id: entry.folder.lastPathComponent, label: entry.book.title)
    }
}

/// `GET /api/ask/conversations`: routes/ask.py `list_ask_conversations`.
public struct HubConversationSummary: Sendable, Equatable, Identifiable, Decodable {
    public var id: String
    public var title: String
    /// "wiki" or "research" (live web); the Mac's Ask lists only the first.
    public var mode: String?
    public var updatedAt: Date?
    public var messageCount: Int
    public var scope: HubAskScope?
    /// The last message, for the list row.
    public var preview: String

    enum CodingKeys: String, CodingKey { case id, title, mode, updatedAt = "updated_at", messageCount = "message_count", scope, preview }
    public init(id: String, title: String, mode: String? = "wiki", updatedAt: Date? = nil, messageCount: Int = 2,
                scope: HubAskScope? = nil, preview: String = "") {
        self.id = id
        self.title = title
        self.mode = mode
        self.updatedAt = updatedAt
        self.messageCount = messageCount
        self.scope = scope
        self.preview = preview
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        updatedAt = HubDate.parse(try c.decodeIfPresent(String.self, forKey: .updatedAt))
        messageCount = try c.decodeIfPresent(Int.self, forKey: .messageCount) ?? 0
        // A scope kind this build does not know is no scope, not a failed list.
        scope = try? c.decodeIfPresent(HubAskScope.self, forKey: .scope)
        preview = try c.decodeIfPresent(String.self, forKey: .preview) ?? ""
    }
}

/// `GET /api/ask/conversations/{id}`: every turn in order. An assistant message carries the
/// whole answer as it was given (`response`), sources included.
public struct HubConversation: Sendable, Equatable, Decodable {
    public struct Message: Sendable, Equatable, Decodable {
        public var role: String
        public var content: String
        public var response: HubAnswer?

        enum CodingKeys: String, CodingKey { case role, content, response }
        public init(role: String, content: String, response: HubAnswer? = nil) {
            self.role = role
            self.content = content
            self.response = response
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            role = try c.decode(String.self, forKey: .role)
            content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
            // One answer that does not decode still shows its text.
            response = try? c.decodeIfPresent(HubAnswer.self, forKey: .response)
        }
    }

    public var id: String
    public var messages: [Message]
    public var mode: String?
    public var scope: HubAskScope?

    enum CodingKeys: String, CodingKey { case id, messages, mode, scope }
    public init(id: String, messages: [Message], mode: String? = nil, scope: HubAskScope? = nil) {
        self.id = id
        self.messages = messages
        self.mode = mode
        self.scope = scope
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        messages = try c.decode([Message].self, forKey: .messages)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        scope = try? c.decodeIfPresent(HubAskScope.self, forKey: .scope)
    }
}

// MARK: Journal, feed, Coreader

/// `GET /api/journal/{day}`: routes/journal.py via journal/sync.py `assemble_journal_day`.
public struct HubJournalDay: Sendable, Equatable, Codable {
    public var date: String
    public var mood: Int?
    public var energy: Int?
    public var logCount: Int?
    public var bodyMarkdown: String?
    /// Section heading ("Tasks", "Log", "Reflections") to its Markdown.
    public var sections: [String: String]
    public var tasks: [HubTask]

    enum CodingKeys: String, CodingKey { case date, mood, energy, logCount = "log_count", bodyMarkdown = "body_md", sections, tasks }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(String.self, forKey: .date)
        mood = try c.decodeIfPresent(Int.self, forKey: .mood)
        energy = try c.decodeIfPresent(Int.self, forKey: .energy)
        logCount = try c.decodeIfPresent(Int.self, forKey: .logCount)
        bodyMarkdown = try c.decodeIfPresent(String.self, forKey: .bodyMarkdown)
        sections = try c.decodeIfPresent([String: String].self, forKey: .sections) ?? [:]
        tasks = try c.list(.tasks)
    }
}

/// One line of `GET /api/feed`: routes/feed_route.py via db/queries.py `_feed_row_for_ui`.
/// `age` is the server's own short form ("5m", "2h").
public struct HubFeedEntry: Sendable, Equatable, Decodable {
    public var age: String?
    public var agent: String
    public var verb: String
    public var object: String
    public var touchedPages: Int?
    enum CodingKeys: String, CodingKey { case age = "t", agent, verb, object = "obj", touchedPages = "touched" }
}

/// `GET /api/coreader`: routes/coreader.py via coreader/sync.py `status`.
public struct HubCoreaderStatus: Sendable, Equatable, Decodable {
    public var enabled: Bool
    public var libraryRoot: String?
    public var libraryExists: Bool?
    public var books: Int?
    enum CodingKeys: String, CodingKey { case enabled, libraryRoot = "library_root", libraryExists = "library_exists", books }
}
