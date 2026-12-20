import Foundation

/// One open question: a single paragraph of a page's "Open questions" section.
public struct OpenQuestionCard: Sendable, Equatable, Identifiable {
    public var id: String
    public var articleID: String
    public var articleTitle: String
    public var articleKind: String?
    public var heading: String
    /// The paragraph as the wiki stores it, sent back with an answer.
    public var html: String
    public var text: String
}

public enum OpenQuestionCards {
    /// A section holds several questions as `<p>`s (or `<li>`s); each becomes a card. A body
    /// with neither is one card. Pieces too short to be a question are dropped.
    public static func cards(from section: HubOpenQuestion) -> [OpenQuestionCard] {
        var pieces = matches(in: section.body, pattern: #"<p\b[^>]*>.*?</p>"#)
        if pieces.isEmpty { pieces = matches(in: section.body, pattern: #"<li\b[^>]*>.*?</li>"#) }
        if pieces.isEmpty { pieces = [section.body] }
        return pieces.compactMap { html in
            let text = HubText.plain(html: html)
            guard text.count >= 12 else { return nil }
            return OpenQuestionCard(id: section.articleID + "#" + hash(text), articleID: section.articleID, articleTitle: section.articleTitle,
                                    articleKind: section.articleKind, heading: section.heading ?? "Open questions", html: html, text: text)
        }
    }

    private static func matches(in text: String, pattern: String) -> [String] {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return expression.matches(in: text, range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    /// FNV-1a over the text, so an id survives a reload and a different page order.
    static func hash(_ text: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { h = (h ^ UInt64(byte)) &* 0x100000001b3 }
        return String(h, radix: 36)
    }
}

/// What the person decided about each open question, and how many they went through each
/// day. Mastisk has no state for open questions, so this lives on the phone.
public struct QuestionTriage: Sendable, Equatable, Codable {
    public enum Outcome: String, Sendable, Codable { case answered, dismissed, snoozed }
    public struct Decision: Sendable, Equatable, Codable {
        public var outcome: Outcome
        public var day: String
    }

    public static let snoozeDays = 14
    public static let batchSize = 15
    /// How many decisions `undo` can reach.
    public static let undoDepth = 20

    /// What a drag of `width` by `height` points (up is negative) decides once it passes
    /// `threshold`: right answers, left snoozes, up dismisses. Down, and a drag that has not
    /// gone far enough, decide nothing.
    public static func swipeOutcome(width: Double, height: Double, threshold: Double = 110) -> Outcome? {
        if abs(width) > abs(height) {
            if width > threshold { return .answered }
            if width < -threshold { return .snoozed }
        } else if height < -threshold { return .dismissed }
        return nil
    }

    public var decisions: [String: Decision] = [:]
    /// Oldest first; ids of the latest decisions.
    public var recent: [String] = []
    /// Decisions made per day, and how many extra batches of `batchSize` were asked for.
    public var perDay: [String: Int] = [:]
    public var extraBatches: [String: Int] = [:]

    public init() {}

    public static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Answered and dismissed questions stay away; a snoozed one returns after `snoozeDays`.
    public func isHidden(_ id: String, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let decision = decisions[id] else { return false }
        guard decision.outcome == .snoozed else { return true }
        guard let start = Self.parse(decision.day, calendar: calendar),
              let back = calendar.date(byAdding: .day, value: Self.snoozeDays, to: start) else { return true }
        return now < back
    }

    public mutating func record(_ outcome: Outcome, for id: String, now: Date = Date(), calendar: Calendar = .current) {
        let today = Self.day(now, calendar: calendar)
        if decisions[id] == nil { perDay[today, default: 0] += 1 }
        decisions[id] = Decision(outcome: outcome, day: today)
        recent.removeAll { $0 == id }
        recent.append(id)
        if recent.count > Self.undoDepth { recent.removeFirst(recent.count - Self.undoDepth) }
    }

    /// Takes back the latest decision and returns its question id.
    @discardableResult
    public mutating func undo(now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let id = recent.popLast(), let decision = decisions.removeValue(forKey: id) else { return nil }
        if perDay[decision.day, default: 0] > 0 { perDay[decision.day, default: 0] -= 1 }
        return id
    }

    public func doneToday(now: Date = Date(), calendar: Calendar = .current) -> Int {
        perDay[Self.day(now, calendar: calendar)] ?? 0
    }

    /// Today's deck: `batchSize` cards, plus a batch for each time the person asked for more.
    public func quotaToday(now: Date = Date(), calendar: Calendar = .current) -> Int {
        Self.batchSize * (1 + (extraBatches[Self.day(now, calendar: calendar)] ?? 0))
    }

    public var canUndo: Bool { !recent.isEmpty }

    public mutating func addBatch(now: Date = Date(), calendar: Calendar = .current) {
        extraBatches[Self.day(now, calendar: calendar), default: 0] += 1
    }

    private static func parse(_ day: String, calendar: Calendar) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

/// `question-triage.json` beside the other app data; replaced atomically.
public struct QuestionTriageStore: Sendable {
    public let fileURL: URL
    public init(fileURL: URL) { self.fileURL = fileURL }

    public func load() -> QuestionTriage {
        guard let data = try? Data(contentsOf: fileURL), let state = try? JSONDecoder().decode(QuestionTriage.self, from: data) else { return QuestionTriage() }
        return state
    }

    public func save(_ state: QuestionTriage) {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: fileURL, options: .atomic) }
    }
}
