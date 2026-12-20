import CoreaderKit
import SwiftUI

/// Daily highlight review, reading time and streak.
@MainActor
@Observable
final class ReviewModel {
    struct Card: Identifiable, Equatable, Sendable {
        var entry: BookEntry
        var annotation: Annotation
        var id: String { annotation.id }
    }

    var libraryRoot: URL
    var due: [Card] = []
    var all: [Card] = []
    var streak = 0
    var secondsToday: Double = 0
    var week: [(day: Date, seconds: Double)] = []

    @ObservationIgnored private var state = ReviewState(items: [:])
    @ObservationIgnored private var log = ReadingLog()
    /// Reading not yet written. It is added to the file's own log when written, so another
    /// device's minutes are not overwritten by this app's older copy.
    @ObservationIgnored private var unsavedReadings: [(seconds: Double, bookID: String, date: Date)] = []

    init(libraryRoot: URL) { self.libraryRoot = libraryRoot }

    func reload(app: AppModel) {
        let library = app.library, notes = app.notes, root = libraryRoot
        Task {
            struct Loaded: Sendable {
                var pairs: [Card]
                var state: ReviewState
                var log: ReadingLog
            }
            let loaded: Loaded? = try? await offMain {
                let pairs = try notes.all(in: library).map { Card(entry: $0.entry, annotation: $0.annotation) }
                return Loaded(pairs: pairs, state: ReviewStore(libraryRoot: root).load(), log: ReadingLogStore(libraryRoot: root).load())
            }
            guard let loaded else { return }
            all = loaded.pairs
            state = loaded.state
            log = loaded.log
            refreshDue()
            refreshStats()
        }
    }

    private func refreshDue() {
        // Only passages worth recalling: real highlights of some length.
        let eligible = all.filter { $0.annotation.kind == .highlight && $0.annotation.quote.count >= 24 }
        let created = Dictionary(eligible.map { ($0.id, $0.annotation.createdAt) }, uniquingKeysWith: { a, _ in a })
        let ids = ReviewScheduler().due(annotationIDs: eligible.map(\.id), createdAt: created, state: state, now: Date())
        let byID = Dictionary(eligible.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        due = ids.compactMap { byID[$0] }
    }

    private func refreshStats() {
        streak = log.streak(asOf: Date())
        secondsToday = log.secondsRead(on: Date())
        week = log.lastDays(7)
    }

    func grade(_ card: Card, _ grade: ReviewGrade) {
        ReviewScheduler().record(grade, for: card.id, in: &state, now: Date())
        due.removeAll { $0.id == card.id }
        let root = libraryRoot, id = card.id
        // Applied to the file's copy, not written from memory: another device may have graded other cards.
        Task {
            // In the queue so a Mastisk mirror's sync takes turns with it (`WriteQueue.writer`).
            try? await WriteQueue.shared.perform("review.json") {
                let store = ReviewStore(libraryRoot: root)
                var onDisk = try store.loadForUpdate()
                ReviewScheduler().record(grade, for: id, in: &onDisk, now: Date())
                try store.save(onDisk)
            }
        }
    }

    func recordReading(seconds: Double, bookID: String) {
        let now = Date()
        log.record(seconds: seconds, bookID: bookID, date: now)
        refreshStats()
        unsavedReadings.append((seconds, bookID, now))
        // One write a minute is plenty; the file syncs through iCloud.
        guard unsavedReadings.reduce(0, { $0 + $1.seconds }) >= 60 else { return }
        let readings = unsavedReadings, root = libraryRoot
        unsavedReadings = []
        Task {
            try? await WriteQueue.shared.perform("reading-log.json") {
                let store = ReadingLogStore(libraryRoot: root)
                var onDisk = store.load()
                for r in readings { onDisk.record(seconds: r.seconds, bookID: r.bookID, date: r.date) }
                try store.save(onDisk)
            }
        }
    }
}
