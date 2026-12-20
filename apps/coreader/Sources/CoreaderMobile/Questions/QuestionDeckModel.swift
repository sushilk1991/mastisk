import CoreaderKit
import Foundation
import Observation

/// The open-questions deck: pages of the wiki's open questions are read as the person goes,
/// questions already decided are skipped, and each day's deck is a fixed number of cards so
/// a session ends. Mastisk keeps no state for open questions; decisions live in `triage`.
@MainActor
@Observable
final class QuestionDeckModel {
    enum Filter: String, CaseIterable, Identifiable {
        case recent = "Recent", concepts = "Concepts", sources = "Sources", entities = "Entities", synthesis = "Synthesis"
        var id: String { rawValue }
        var kind: String? {
            switch self {
            case .recent: nil
            case .concepts: "Concept"
            case .sources: "Source"
            case .entities: "Entity"
            case .synthesis: "Synthesis"
            }
        }
    }

    enum Outcome { case answered, dismissed, snoozed }

    var filter = Filter.recent
    var text = ""
    private(set) var queue: [OpenQuestionCard] = []
    private(set) var triage: QuestionTriage
    private(set) var isLoading = false
    private(set) var problem: String?
    private(set) var isExhausted = false
    /// What the toast shows after a decision: its words, until it is dismissed or replaced.
    private(set) var toast: String?
    private var toastToken = 0

    @ObservationIgnored private let api: MastiskAPI
    @ObservationIgnored private let store: QuestionTriageStore
    @ObservationIgnored private var offset = 0
    @ObservationIgnored private var seen: Set<String> = []
    /// The cards decided on, newest last, so Undo can put one back on top.
    @ObservationIgnored private var undoStack: [OpenQuestionCard] = []
    @ObservationIgnored private var generation = 0

    /// Sections per request. One section holds about three questions.
    static let pageSize = 100

    init(api: MastiskAPI, store: QuestionTriageStore) {
        self.api = api
        self.store = store
        triage = store.load()
    }

    var quota: Int { triage.quotaToday() }
    var done: Int { triage.doneToday() }
    var remaining: Int { max(quota - done, 0) }
    /// The top of the deck, at most three for the peek.
    var visible: [OpenQuestionCard] { Array(queue.prefix(min(3, remaining))) }
    var canUndo: Bool { !undoStack.isEmpty && triage.canUndo }
    var isEmpty: Bool { queue.isEmpty && isExhausted }

    func reload() async {
        generation += 1
        queue = []
        seen = []
        offset = 0
        isExhausted = false
        problem = nil
        undoStack = []
        await fill()
    }

    /// Reads pages until the deck has what today needs, plus a few to spare.
    func fill() async {
        let mine = generation
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let wanted = max(remaining, 1) + 3
        while queue.count < wanted, !isExhausted, mine == generation {
            do {
                let page = try await api.openQuestions(limit: Self.pageSize, offset: offset, kind: filter.kind, text: text.trimmingCharacters(in: .whitespaces))
                guard mine == generation else { return }
                offset += page.questions.count
                if page.questions.count < Self.pageSize { isExhausted = true }
                for section in page.questions {
                    for card in OpenQuestionCards.cards(from: section) where !seen.contains(card.id) {
                        seen.insert(card.id)
                        if !triage.isHidden(card.id) { queue.append(card) }
                    }
                }
                problem = nil
            } catch is CancellationError {
                return
            } catch {
                problem = HubErrorText.message(for: error)
                return
            }
        }
    }

    func decide(_ outcome: Outcome) {
        guard let card = queue.first else { return }
        remove(card, as: outcome)
        let words: String
        switch outcome {
        case .answered: words = "Answer saved"
        case .dismissed: words = "Dismissed"
        case .snoozed: words = "Back in \(QuestionTriage.snoozeDays) days"
        }
        show(toast: words)
        Task { await fill() }
    }

    private func remove(_ card: OpenQuestionCard, as outcome: Outcome) {
        queue.removeAll { $0.id == card.id }
        undoStack.append(card)
        if undoStack.count > QuestionTriage.undoDepth { undoStack.removeFirst() }
        triage.record(outcome == .answered ? .answered : outcome == .dismissed ? .dismissed : .snoozed, for: card.id)
        store.save(triage)
    }

    func undo() {
        guard let id = triage.undo(), let index = undoStack.lastIndex(where: { $0.id == id }) else { return }
        queue.insert(undoStack.remove(at: index), at: 0)
        store.save(triage)
        toast = nil
    }

    func moreToday() {
        triage.addBatch()
        store.save(triage)
        Task { await fill() }
    }

    func clearToast() { toast = nil }

    private func show(toast words: String) {
        toast = words
        toastToken += 1
        let token = toastToken
        Task {
            try? await Task.sleep(for: .seconds(4))
            if token == toastToken { toast = nil }
        }
    }
}
