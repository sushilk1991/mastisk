import Foundation

/// Daily review of highlights on the phone: the same `review.json` and scheduler as the Mac,
/// so grading a card here moves its next date there too (the file merges in sync).
extension LibraryWriter {
    /// Today's review list, most overdue first mixed with new highlights (`ReviewScheduler`).
    /// Only passages long enough to be worth recalling.
    public func reviewQueue(now: Date = Date(), dailyLimit: Int = 7) throws -> [LibraryNote] {
        let eligible = try allNotes().filter { $0.annotation.kind == .highlight && $0.annotation.quote.count >= 24 }
        let created = Dictionary(eligible.map { ($0.annotation.id, $0.annotation.createdAt) }, uniquingKeysWith: { a, _ in a })
        let state = ReviewStore(libraryRoot: library.root).load()
        let ids = ReviewScheduler(dailyLimit: dailyLimit).due(annotationIDs: eligible.map(\.annotation.id), createdAt: created, state: state, now: now)
        let byID = Dictionary(eligible.map { ($0.annotation.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.compactMap { byID[$0] }
    }

    /// Applied to the file as it is now, not to a copy a screen holds: another device may
    /// have graded other cards since.
    public func recordReview(_ grade: ReviewGrade, annotationID: String, now: Date = Date()) throws {
        let store = ReviewStore(libraryRoot: library.root)
        var state = try store.loadForUpdate()
        ReviewScheduler().record(grade, for: annotationID, in: &state, now: now)
        try store.save(state)
        didWrite?()
    }
}

/// What a review card asks. The front hides the end of the passage, so the card is a recall
/// question rather than something to re-read.
public enum ReviewPrompt {
    /// The start of `quote` and a marker where the rest is hidden. Short passages show less.
    public static func front(of quote: String) -> String {
        let words = quote.split(whereSeparator: \.isWhitespace)
        guard words.count > 6 else { return words.prefix(max(1, words.count / 2)).joined(separator: " ") + " …" }
        let shown = min(14, max(4, Int((Double(words.count) * 0.35).rounded())))
        return words.prefix(shown).joined(separator: " ") + " …"
    }

    /// The Mac's three-way rating plus Hard, as the phone's buttons.
    public static func grade(_ button: Button) -> ReviewGrade {
        switch button { case .again: .forgot; case .good: .good; case .easy: .easy }
    }
    public enum Button: String, Sendable, CaseIterable { case again = "Again", good = "Good", easy = "Easy" }
}

/// Today's cards and the one grade in flight. A second tap while a grade is being saved is
/// refused, and the card that comes off is the one that was graded, never "the first".
public struct ReviewDeck: Sendable {
    public private(set) var cards: [LibraryNote]
    public let total: Int
    public private(set) var isGrading = false

    public init(cards: [LibraryNote] = []) {
        self.cards = cards
        total = cards.count
    }

    public var current: LibraryNote? { cards.first }

    /// False while another grade is still being saved.
    public mutating func beginGrading() -> Bool {
        guard !isGrading, current != nil else { return false }
        isGrading = true
        return true
    }

    public mutating func finishGrading(_ card: LibraryNote, saved: Bool) {
        isGrading = false
        if saved { cards.removeAll { $0.id == card.id } }
    }
}
