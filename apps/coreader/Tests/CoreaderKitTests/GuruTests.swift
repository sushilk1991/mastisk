import Foundation
import Testing
@testable import CoreaderKit

@Suite struct GuruTests {
    static let lessonJSON = """
    {"id": 7, "goal_id": 2, "goal_topic": "Transformers", "lesson_date": "2026-08-23", "day_number": 5, "title": "LoRA on a Mac",
     "status": "generated", "can_visualize": true,
     "sections": [
       {"kind": "section", "heading": "TL;DR", "body_md": "Short.", "body_html": "<p>Short.</p>"},
       {"kind": "diagram", "heading": "Flow", "body_md": "graph TD; A-->B", "body_html": "graph TD; A-->B"},
       {"kind": "image", "heading": "Figure", "body_md": "", "image_url": "/api/attachments/x.png"},
       {"kind": "image", "heading": "Pending figure", "body_md": "", "image_url": null}],
     "questions": [
       {"id": 11, "kind": "check", "position": 0, "question": "What is LoRA?", "concept_title": "LoRA", "answered": false, "rating": null, "confidence": null, "answer_text": null},
       {"id": 12, "kind": "warmup", "position": 1, "question": "Why quantize?", "concept_title": "Quantization", "answered": true, "rating": 2, "answer_text": "smaller",
        "rubric": {"key_points": ["memory", "speed"], "model_answer": "To fit in memory."}, "grade": {"feedback": "Partly.", "evidence": [{"key_point": "memory", "met": true, "quote": "smaller"}, {"key_point": "speed", "met": false, "quote": ""}], "source": "llm"}}]}
    """

    @Test func decodesALessonWithAnswerKeyOnlyWhenGraded() throws {
        let lesson = try JSONDecoder().decode(GuruLesson.self, from: Data(Self.lessonJSON.utf8))
        #expect(lesson.title == "LoRA on a Mac" && lesson.dayNumber == 5 && !lesson.isCompleted)
        #expect(lesson.sections.map(\.kind) == [.section, .diagram, .image, .image])
        #expect(lesson.questions[0].grade == nil)
        let graded = try #require(lesson.questions[1].grade)
        #expect(graded.evidence.map(\.met) == [true, false] && graded.evidence[0].quote == "smaller")
        #expect(graded.rating == 2 && !graded.isPass && graded.keyPoints == ["memory", "speed"] && graded.modelAnswer == "To fit in memory." && graded.feedback == "Partly.")
    }

    @Test func pagesDropFiguresWithoutAnImageAndSplitLongSections() {
        let long = (1...12).map { "Paragraph \($0) " + String(repeating: "word ", count: 30) }.joined(separator: "\n\n")
        let sections = [GuruSection(kind: .section, heading: "Big", body: long), GuruSection(kind: .image, heading: "Gone", body: ""),
                        GuruSection(kind: .image, heading: "Fig", body: "", imageURL: "/api/attachments/x.png"),
                        GuruSection(kind: .diagram, heading: "Flow", body: "graph TD; A-->B")]
        let pages = LessonPaging.pages(sections)
        #expect(pages.filter { $0.heading == "Big" }.count > 1)
        #expect(pages.filter { $0.heading == "Big" }.allSatisfy { $0.parts == pages.filter { $0.heading == "Big" }.count })
        #expect(pages.map(\.heading).contains("Gone") == false)
        #expect(pages.map(\.kind).suffix(2) == [.image, .diagram])
        #expect(pages.map(\.id) == Array(0..<pages.count))
    }

    @Test func aFencedCodeBlockIsNeverCut() {
        let code = "```python\nline one\n\nline after a blank\n```"
        let chunks = LessonPaging.split("Intro text.\n\n" + code + "\n\nOutro.", budget: 20)
        #expect(chunks.contains { $0.contains("line one") && $0.contains("line after a blank") })
    }

    @Test func quizTracksProgressAndMissedConcepts() throws {
        let lesson = try JSONDecoder().decode(GuruLesson.self, from: Data(Self.lessonJSON.utf8))
        var quiz = LessonQuiz(lesson.questions)
        #expect(quiz.next?.id == 11 && quiz.answered == 1 && !quiz.isDone)
        quiz.record(GuruGrade(rating: 4), for: 11, answer: "low-rank adapters")
        #expect(quiz.isDone && quiz.passed == 1 && quiz.missed == ["Quantization"])
    }

    @Test func answerSendsSelfRatingAndReadsTheRubric() async throws {
        let (api, server) = HubAPITests.api(.post, "/api/learning/questions/11/answer", .json("""
            {"rating": 3, "feedback": "Good.", "evidence": [{"key_point": "a", "met": true, "quote": "q"}], "rubric": {"key_points": ["a"], "model_answer": "M"}, "graded_by": "self",
             "due_at": "2026-12-23T00:00:00+00:00", "recall_successes": 1, "mastered": false, "concept_slug": "lora", "concept_title": "LoRA"}
            """))
        let grade = try await api.answer(question: 11, text: "my words", selfRating: 3)
        #expect(grade.rating == 3 && grade.modelAnswer == "M" && grade.gradedBy == "self" && grade.conceptTitle == "LoRA")
        let body = String(decoding: try #require(server.requests(.post, "/api/learning/questions/11/answer").first?.body), as: UTF8.self)
        #expect(body.contains("\"self_rating\":3") && body.contains("my words"))
    }

    @Test func goalCarriesItsSyllabusErrorAndLessons() async throws {
        let detail = try await HubAPITests.api("/api/learning/goals/9", .json("""
            {"id": 9, "topic": "Rust", "status": "pending", "syllabus_error": "no model answered", "syllabus": [],
             "lessons": [{"id": 3, "lesson_date": "2026-12-01", "day_number": 1, "title": "Ownership", "status": "completed"}]}
            """)).0.learningGoal(id: 9)
        #expect(detail.goal.syllabusError == "no model answered" && !detail.goal.isPlanning)
        #expect(detail.lessons.first?.isCompleted == true)
        let planning = try await HubAPITests.api("/api/learning/goals/9", .json(#"{"id": 9, "topic": "Rust", "status": "pending", "syllabus_error": null}"#)).0.learningGoal(id: 9)
        #expect(planning.goal.isPlanning)
    }

    @Test func generatingTwiceInADayIsAConflict() async throws {
        let (api, _) = HubAPITests.api(.post, "/api/learning/generate-now", .json(409, #"{"detail": "today's lesson already exists"}"#))
        await #expect(throws: HubError.self) { _ = try await api.generateLesson() }
    }
}

@Suite struct QuestionDeckTests {
    @Test func aSectionBecomesOneCardPerParagraph() {
        let section = HubOpenQuestion(articleID: "a1", articleTitle: "A", articleKind: "Source", heading: "Open questions",
                                      body: "<p>What share of the $220 billion is contracted?</p><p>Who pays for the probe calls &amp; how often?</p><p>ok</p>", updatedAt: nil)
        let cards = OpenQuestionCards.cards(from: section)
        #expect(cards.count == 2 && cards[1].text == "Who pays for the probe calls & how often?")
        #expect(Set(cards.map(\.id)).count == 2 && cards[0].id.hasPrefix("a1#"))
        #expect(cards == OpenQuestionCards.cards(from: section))
        let plain = HubOpenQuestion(articleID: "a2", articleTitle: "B", articleKind: nil, heading: nil, body: "A bare question with no markup at all?", updatedAt: nil)
        #expect(OpenQuestionCards.cards(from: plain).count == 1)
    }

    @Test func triageHidesCountsAndUndoes() {
        let cal = Calendar(identifier: .gregorian)
        let day1 = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 9))!
        var triage = QuestionTriage()
        triage.record(.dismissed, for: "a", now: day1, calendar: cal)
        triage.record(.snoozed, for: "b", now: day1, calendar: cal)
        triage.record(.answered, for: "c", now: day1, calendar: cal)
        #expect(triage.doneToday(now: day1, calendar: cal) == 3 && triage.quotaToday(now: day1, calendar: cal) == 15)
        #expect(["a", "b", "c"].allSatisfy { triage.isHidden($0, now: day1, calendar: cal) })

        // The snooze runs out after 14 days; the others stay away.
        let later = cal.date(byAdding: .day, value: 14, to: day1)!
        #expect(!triage.isHidden("b", now: later, calendar: cal) && triage.isHidden("a", now: later, calendar: cal))

        #expect(triage.undo() == "c" && !triage.isHidden("c", now: day1, calendar: cal) && triage.doneToday(now: day1, calendar: cal) == 2)
        triage.addBatch(now: day1, calendar: cal)
        #expect(triage.quotaToday(now: day1, calendar: cal) == 30)
    }

    @Test func swipeRightAnswersLeftSnoozesUpDismisses() {
        func outcome(_ w: Double, _ h: Double) -> QuestionTriage.Outcome? { QuestionTriage.swipeOutcome(width: w, height: h) }
        #expect(outcome(200, 10) == .answered)
        #expect(outcome(-200, -30) == .snoozed)
        #expect(outcome(10, -200) == .dismissed)
        #expect(outcome(-30, -200) == .dismissed)
        // Short drags and a drag down decide nothing; a diagonal goes the way it is mostly going.
        #expect(outcome(100, 0) == nil && outcome(-100, 0) == nil && outcome(0, -100) == nil && outcome(0, 300) == nil)
        #expect(outcome(150, -140) == .answered && outcome(-150, -140) == .snoozed)
    }

    @Test func undoReachesTwentyDecisionsAndSurvivesAReload() throws {
        var triage = QuestionTriage()
        for n in 0..<25 { triage.record(.dismissed, for: "q\(n)") }
        #expect(triage.recent.count == QuestionTriage.undoDepth)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("triage-\(UUID().uuidString)/t.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = QuestionTriageStore(fileURL: file)
        store.save(triage)
        #expect(store.load() == triage)
        #expect(QuestionTriageStore(fileURL: file.deletingLastPathComponent().appendingPathComponent("none.json")).load() == QuestionTriage())
    }

    @Test func answeringAQuestionPostsANoteWithItsContext() async throws {
        let (api, server) = HubAPITests.api(.post, "/api/notes", .json(#"{"id": 5, "slug": "n"}"#))
        _ = try await api.createNote(text: "my take", context: HubNoteContext(articleID: "a1", sectionHeading: "Open questions", questionHTML: "<p>Why?</p>"), idempotencyKey: "k")
        let body = String(decoding: try #require(server.requests(.post, "/api/notes").first?.body), as: UTF8.self)
        #expect(body.contains("\"article_id\":\"a1\"") && body.contains("\"question_html\"") && body.contains("my take"))
    }

    @Test func filtersGoToTheServer() async throws {
        let (api, server) = HubAPITests.api(.get, "/api/open-questions", .json(#"{"questions": [], "total": 0, "articles": 0}"#))
        _ = try await api.openQuestions(limit: 20, offset: 40, kind: "Concept", text: "agents")
        let query = try #require(server.requests(.get, "/api/open-questions").first?.query)
        #expect(query["kind"] == "Concept" && query["q"] == "agents" && query["offset"] == "40")
    }
}

@Suite struct ReviewPromptTests {
    @Test func theFrontHidesTheEndOfThePassage() {
        let quote = "Habits are the compound interest of self-improvement and the same way that money multiplies through compound interest"
        let front = ReviewPrompt.front(of: quote)
        #expect(front.hasSuffix(" …") && front.count < quote.count && quote.hasPrefix(front.dropLast(2)))
        #expect(ReviewPrompt.front(of: "Too short").hasSuffix(" …"))
        #expect(ReviewPrompt.grade(.again) == .forgot && ReviewPrompt.grade(.easy) == .easy)
    }
}
