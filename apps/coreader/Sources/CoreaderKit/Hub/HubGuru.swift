import Foundation

// Guru, Mastisk's learning tutor: `/api/learning/*` (src/mastisk/routes/learning_route.py).
// Everything here asks the server; lessons and grading are model calls, so none of it is queued.

/// One lesson's worth of text: a heading and Markdown, a Mermaid diagram or a figure.
public struct GuruSection: Sendable, Equatable, Codable, Identifiable {
    public enum Kind: String, Sendable, Codable { case section, diagram, image }
    public var kind: Kind
    public var heading: String
    /// Markdown (`section`), Mermaid source (`diagram`), empty for a figure.
    public var body: String
    /// `/api/attachments/<hash>.png`, for a figure.
    public var imageURL: String?
    public var id: String { "\(kind.rawValue)|\(heading)|\(body.prefix(40))|\(imageURL ?? "")" }

    public init(kind: Kind, heading: String, body: String, imageURL: String? = nil) {
        self.kind = kind
        self.heading = heading
        self.body = body
        self.imageURL = imageURL
    }
    enum CodingKeys: String, CodingKey { case kind, heading, body = "body_md", imageURL = "image_url" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = Kind(rawValue: try c.decodeIfPresent(String.self, forKey: .kind) ?? "section") ?? .section
        heading = try c.decodeIfPresent(String.self, forKey: .heading) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        imageURL = try c.decodeIfPresent(String.self, forKey: .imageURL)
    }
}

/// One key point of the answer key and whether the answer met it, with the words that showed it.
public struct GuruEvidence: Sendable, Equatable, Codable {
    public var keyPoint: String
    public var met: Bool
    public var quote: String
    public init(keyPoint: String, met: Bool, quote: String = "") {
        self.keyPoint = keyPoint
        self.met = met
        self.quote = quote
    }
    enum CodingKeys: String, CodingKey { case keyPoint = "key_point", met, quote }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyPoint = try c.decodeIfPresent(String.self, forKey: .keyPoint) ?? ""
        met = try c.decodeIfPresent(Bool.self, forKey: .met) ?? false
        quote = try c.decodeIfPresent(String.self, forKey: .quote) ?? ""
    }
}

/// What Guru said about an answer, revealed only once it is graded.
public struct GuruGrade: Sendable, Equatable, Codable {
    /// 1 Again, 2 Hard, 3 Good, 4 Easy.
    public var rating: Int
    public var feedback: String
    public var evidence: [GuruEvidence]
    public var keyPoints: [String]
    public var modelAnswer: String
    /// "llm", "self" or "override".
    public var gradedBy: String?
    /// When the concept comes back, ISO 8601.
    public var dueAt: String?
    public var mastered: Bool
    public var conceptTitle: String?

    public var isPass: Bool { rating >= 3 }

    public init(rating: Int, feedback: String = "", evidence: [GuruEvidence] = [], keyPoints: [String] = [], modelAnswer: String = "",
                gradedBy: String? = nil, dueAt: String? = nil, mastered: Bool = false, conceptTitle: String? = nil) {
        self.rating = rating
        self.feedback = feedback
        self.evidence = evidence
        self.keyPoints = keyPoints
        self.modelAnswer = modelAnswer
        self.gradedBy = gradedBy
        self.dueAt = dueAt
        self.mastered = mastered
        self.conceptTitle = conceptTitle
    }
}

private struct Rubric: Decodable {
    var keyPoints: [String]
    var modelAnswer: String
    enum CodingKeys: String, CodingKey { case keyPoints = "key_points", modelAnswer = "model_answer" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyPoints = (try? c.decodeIfPresent([String].self, forKey: .keyPoints)) ?? []
        modelAnswer = (try? c.decodeIfPresent(String.self, forKey: .modelAnswer)) ?? ""
    }
}

public struct GuruQuestion: Sendable, Equatable, Identifiable {
    public var id: Int
    /// "check" (in the lesson that taught it), "warmup" (a due review) or what Guru calls others.
    public var kind: String
    public var question: String
    public var conceptTitle: String?
    public var answerText: String?
    /// Set once graded; the rubric and feedback come with it.
    public var grade: GuruGrade?
    public var isAnswered: Bool { grade != nil }
}

extension GuruQuestion: Decodable {
    enum CodingKeys: String, CodingKey {
        case id, kind, question, conceptTitle = "concept_title", answered, rating, answerText = "answer_text", rubric, grade
    }
    private struct Stored: Decodable {
        var feedback: String?
        var evidence: [GuruEvidence]?
        var source: String?
        enum CodingKeys: String, CodingKey { case feedback, evidence, source }
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "check"
        question = try c.decode(String.self, forKey: .question)
        conceptTitle = try c.decodeIfPresent(String.self, forKey: .conceptTitle)
        answerText = try c.decodeIfPresent(String.self, forKey: .answerText)
        if let rating = try c.decodeIfPresent(Int.self, forKey: .rating) {
            let rubric = (try? c.decodeIfPresent(Rubric.self, forKey: .rubric)) ?? nil
            let stored = (try? c.decodeIfPresent(Stored.self, forKey: .grade)) ?? nil
            grade = GuruGrade(rating: rating, feedback: stored?.feedback ?? "", evidence: stored?.evidence ?? [],
                              keyPoints: rubric?.keyPoints ?? [], modelAnswer: rubric?.modelAnswer ?? "",
                              gradedBy: stored?.source, conceptTitle: conceptTitle)
        } else {
            grade = nil
        }
    }
}

/// `GET /api/learning/lessons/{id}` and the `lesson` of `GET /api/learning/today`.
public struct GuruLesson: Sendable, Equatable, Decodable, Identifiable {
    public var id: Int
    public var goalID: Int
    public var goalTopic: String?
    public var lessonDate: String
    public var dayNumber: Int
    public var title: String
    /// "generated" or "completed".
    public var status: String
    public var sections: [GuruSection]
    public var questions: [GuruQuestion]
    public var canVisualize: Bool
    public var isCompleted: Bool { status == "completed" }

    enum CodingKeys: String, CodingKey {
        case id, goalID = "goal_id", goalTopic = "goal_topic", lessonDate = "lesson_date", dayNumber = "day_number", title, status
        case sections, questions, canVisualize = "can_visualize"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        goalID = try c.decodeIfPresent(Int.self, forKey: .goalID) ?? 0
        goalTopic = try c.decodeIfPresent(String.self, forKey: .goalTopic)
        lessonDate = try c.decodeIfPresent(String.self, forKey: .lessonDate) ?? ""
        dayNumber = try c.decodeIfPresent(Int.self, forKey: .dayNumber) ?? 1
        title = try c.decode(String.self, forKey: .title)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "generated"
        sections = try c.decodeIfPresent([GuruSection].self, forKey: .sections) ?? []
        questions = try c.decodeIfPresent([GuruQuestion].self, forKey: .questions) ?? []
        canVisualize = try c.decodeIfPresent(Bool.self, forKey: .canVisualize) ?? false
    }
}

/// `GET /api/learning/today`.
public struct GuruToday: Sendable, Equatable, Decodable {
    public var date: String
    public var lesson: GuruLesson?
    public var dueReviews: Int
    public var activeGoals: Int
    public var streak: Int
    enum CodingKeys: String, CodingKey { case date, lesson, dueReviews = "due_reviews", activeGoals = "active_goals", streak }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decodeIfPresent(String.self, forKey: .date) ?? ""
        lesson = try c.decodeIfPresent(GuruLesson.self, forKey: .lesson)
        dueReviews = try c.decodeIfPresent(Int.self, forKey: .dueReviews) ?? 0
        activeGoals = try c.decodeIfPresent(Int.self, forKey: .activeGoals) ?? 0
        streak = try c.decodeIfPresent(Int.self, forKey: .streak) ?? 0
    }
}

public struct GuruLessonStub: Sendable, Equatable, Codable, Identifiable {
    public var id: Int
    public var lessonDate: String
    public var dayNumber: Int
    public var title: String
    public var status: String
    public var isCompleted: Bool { status == "completed" }
    enum CodingKeys: String, CodingKey { case id, lessonDate = "lesson_date", dayNumber = "day_number", title, status }
}

public struct GuruChatMessage: Sendable, Equatable, Codable, Identifiable {
    public var id: Int
    /// "user" or "assistant".
    public var role: String
    public var content: String
    public var isGuru: Bool { role == "assistant" }
    public init(id: Int, role: String, content: String) {
        self.id = id
        self.role = role
        self.content = content
    }
}

/// The level choices of the goal sheet. Mastisk keeps the level as free text.
public enum GuruLevel: String, Sendable, CaseIterable, Identifiable {
    case beginner = "Beginner", practitioner = "Practitioner", expert = "Expert"
    public var id: String { rawValue }
}

/// Where a background job Guru was asked for has got to.
public struct GuruJob: Sendable, Equatable, Decodable {
    /// "queued", "running", "done" or "failed".
    public var status: String
    public var error: String?
    public var isFinished: Bool { status == "done" || status == "failed" }
}

extension MastiskAPI {
    public func guruToday() async throws -> GuruToday {
        try await get(GuruToday.self, "/api/learning/today", timeout: 20)
    }

    public func guruLesson(id: Int) async throws -> GuruLesson {
        try await get(GuruLesson.self, "/api/learning/lessons/\(id)", timeout: 20)
    }

    /// Creates a goal; Guru plans its syllabus in the background (poll `learningGoal`).
    public func createGoal(topic: String, level: GuruLevel?, days: Int?) async throws -> Int {
        struct Body: Encodable { var topic: String; var level: String?; var timeline_days: Int? }
        struct Created: Decodable { var id: Int }
        return try await decode(Created.self, from: send(.post, "/api/learning/goals", body: json(Body(topic: topic, level: level?.rawValue, timeline_days: days)))).id
    }

    public func regenerateSyllabus(goalID: Int) async throws {
        _ = try await send(.post, "/api/learning/goals/\(goalID)/regenerate-syllabus")
    }

    public func setGoal(id: Int, paused: Bool) async throws {
        _ = try await send(.post, "/api/learning/goals/\(id)/\(paused ? "pause" : "resume")")
    }

    /// Queues today's lesson. A lesson that exists already answers 409; the job id is for `guruJob`.
    public func generateLesson() async throws -> Int? {
        struct Queued: Decodable { var jobID: Int?; enum CodingKeys: String, CodingKey { case jobID = "job_id" } }
        return try await decode(Queued.self, from: send(.post, "/api/learning/generate-now")).jobID
    }

    public func guruJob(id: Int) async throws -> GuruJob {
        struct Wrapped: Decodable { var job: GuruJob }
        return try await get(Wrapped.self, "/api/jobs/\(id)").job
    }

    public func completeLesson(id: Int) async throws {
        _ = try await send(.post, "/api/learning/lessons/\(id)/complete")
    }

    /// Grades a free-text answer (a model call: allow it time). 503 means no model answered:
    /// retry with `selfRating`.
    public func answer(question id: Int, text: String, selfRating: Int? = nil) async throws -> GuruGrade {
        struct Body: Encodable { var answer: String; var self_rating: Int? }
        struct Result: Decodable {
            var rating: Int
            var feedback: String?
            var evidence: [GuruEvidence]?
            var rubric: Rubric?
            var gradedBy: String?
            var dueAt: String?
            var mastered: Bool?
            var conceptTitle: String?
            enum CodingKeys: String, CodingKey {
                case rating, feedback, evidence, rubric, gradedBy = "graded_by", dueAt = "due_at", mastered, conceptTitle = "concept_title"
            }
        }
        let r = try await decode(Result.self, from: send(.post, "/api/learning/questions/\(id)/answer",
                                                         body: json(Body(answer: text, self_rating: selfRating)), timeout: 120))
        return GuruGrade(rating: r.rating, feedback: r.feedback ?? "", evidence: r.evidence ?? [], keyPoints: r.rubric?.keyPoints ?? [],
                         modelAnswer: r.rubric?.modelAnswer ?? "", gradedBy: r.gradedBy, dueAt: r.dueAt, mastered: r.mastered ?? false,
                         conceptTitle: r.conceptTitle)
    }

    public func lessonChat(lessonID: Int) async throws -> [GuruChatMessage] {
        struct Page: Decodable { var messages: [GuruChatMessage] }
        return try await get(Page.self, "/api/learning/lessons/\(lessonID)/chat").messages
    }

    /// Sends a question about the lesson and returns the two new messages (yours, Guru's).
    public func sendLessonChat(lessonID: Int, message: String) async throws -> [GuruChatMessage] {
        struct Body: Encodable { var message: String }
        struct Page: Decodable { var messages: [GuruChatMessage] }
        return try await decode(Page.self, from: send(.post, "/api/learning/lessons/\(lessonID)/chat", body: json(Body(message: message)), timeout: 180)).messages
    }
}

// MARK: Reading a lesson a page at a time

/// One screen of a lesson. Long sections are cut at paragraph boundaries so no page needs
/// more than a thumb or two of scrolling.
public struct LessonPage: Sendable, Hashable, Identifiable {
    public var id: Int
    public var heading: String
    /// 1-based part of a long section, and how many parts it has.
    public var part: Int
    public var parts: Int
    public var kind: GuruSection.Kind
    public var body: String
    public var imageURL: String?
}

public enum LessonPaging {
    /// About how many characters of text one page holds.
    public static let pageBudget = 1300

    public static func pages(_ sections: [GuruSection], budget: Int = pageBudget) -> [LessonPage] {
        var out: [LessonPage] = []
        for section in sections {
            switch section.kind {
            case .diagram, .image:
                guard section.kind == .diagram ? !section.body.isEmpty : section.imageURL != nil else { continue }
                out.append(LessonPage(id: out.count, heading: section.heading, part: 1, parts: 1, kind: section.kind, body: section.body, imageURL: section.imageURL))
            case .section:
                let chunks = split(section.body, budget: budget)
                for (index, chunk) in chunks.enumerated() {
                    out.append(LessonPage(id: out.count, heading: section.heading, part: index + 1, parts: chunks.count, kind: .section, body: chunk, imageURL: nil))
                }
            }
        }
        return out
    }

    /// Blocks are separated by blank lines; a fenced code block is never cut. A block bigger
    /// than the budget stands alone.
    static func split(_ markdown: String, budget: Int) -> [String] {
        var blocks: [String] = []
        var current: [String] = []
        var fenced = false
        for line in markdown.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { fenced.toggle() }
            if line.trimmingCharacters(in: .whitespaces).isEmpty, !fenced {
                if !current.isEmpty { blocks.append(current.joined(separator: "\n")); current = [] }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { blocks.append(current.joined(separator: "\n")) }
        guard !blocks.isEmpty else { return [] }

        var chunks: [String] = []
        var run: [String] = []
        var size = 0
        for block in blocks {
            if !run.isEmpty, size + block.count > budget {
                chunks.append(run.joined(separator: "\n\n"))
                run = []
                size = 0
            }
            run.append(block)
            size += block.count
        }
        if !run.isEmpty { chunks.append(run.joined(separator: "\n\n")) }
        return chunks
    }
}

/// The quiz at the end of a lesson: which question is next and how the lesson went.
public struct LessonQuiz: Sendable, Equatable {
    public var questions: [GuruQuestion]
    public init(_ questions: [GuruQuestion]) { self.questions = questions }

    public var next: GuruQuestion? { questions.first { !$0.isAnswered } }
    public var answered: Int { questions.filter(\.isAnswered).count }
    public var isDone: Bool { !questions.isEmpty && next == nil }
    public var passed: Int { questions.filter { $0.grade?.isPass == true }.count }
    /// Concepts answered below Good: Guru brings them back tomorrow.
    public var missed: [String] { questions.filter { $0.grade.map { !$0.isPass } ?? false }.compactMap(\.conceptTitle) }

    public mutating func record(_ grade: GuruGrade, for id: Int, answer: String) {
        guard let index = questions.firstIndex(where: { $0.id == id }) else { return }
        questions[index].grade = grade
        questions[index].answerText = answer
    }
}
