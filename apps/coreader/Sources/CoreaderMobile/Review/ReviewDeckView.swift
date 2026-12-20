import CoreaderKit
import CoreaderUI
import SwiftUI

/// Daily review of what you highlighted while reading: the start of a passage is the
/// prompt, a tap shows the rest and your note, then say how it went. Grades feed the same
/// `review.json` and scheduler as the Mac.
struct ReviewDeckView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var deck = ReviewDeck()
    @State private var loaded = false
    @State private var revealed = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let card = deck.current {
                Text("\(deck.total - deck.cards.count + 1) / \(deck.total)").font(Typo.ui(14, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(palette.secondary).padding(.vertical, 8).accessibilityIdentifier("review-counter")
                CardFlip(note: card, revealed: revealed, open: { open(card) })
                    .frame(maxWidth: 560).frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .onTapGesture { if !revealed { Haptics.tick(); withAnimation(.easeInOut(duration: 0.3)) { revealed = true } } }
                    .accessibilityAction(named: "Show the passage") { withAnimation { revealed = true } }
                Spacer(minLength: 0)
                controls(card)
            } else {
                EmptyState(symbol: "checkmark.circle", title: deck.total == 0 ? "Nothing to review yet" : "All caught up",
                           message: deck.total == 0 ? "Highlights you make while reading come back here as recall cards, a few a day, starting the day after."
                                              : "You went through today's \(deck.total). The next ones are scheduled for the coming days.")
            }
            if let problem { Text(problem).font(Typo.ui(13)).foregroundStyle(palette.danger).padding() }
        }
        .background(palette.page)
        .navigationTitle("Review")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    @ViewBuilder private func controls(_ card: LibraryNote) -> some View {
        Group {
            if revealed {
                HStack(spacing: 10) {
                    ForEach(ReviewPrompt.Button.allCases, id: \.self) { button in
                        Button { Task { await grade(card, button) } } label: {
                            Text(button.rawValue).font(Typo.ui(17, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .foregroundStyle(button == .easy ? Color.white : palette.ink)
                                .background(button == .easy ? palette.accentFill : palette.surface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(deck.isGrading)
                        .accessibilityIdentifier("review-\(button.rawValue.lowercased())")
                    }
                }
            } else {
                Button { Haptics.tick(); withAnimation(.easeInOut(duration: 0.3)) { revealed = true } } label: { Text("Show the passage") }
                    .buttonStyle(PrimaryButtonStyle(fill: palette.accentFill)).accessibilityIdentifier("review-reveal")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .frame(maxWidth: 560).frame(maxWidth: .infinity)
    }

    private func load() async {
        guard let writer = app.writer else { loaded = true; return }
        do {
            deck = ReviewDeck(cards: try await writer.reviewQueue())
            problem = nil
        } catch { problem = "Could not read your highlights." }
        loaded = true
    }

    private func grade(_ card: LibraryNote, _ button: ReviewPrompt.Button) async {
        guard let writer = app.writer, deck.beginGrading() else { return }
        Haptics.commit()
        do {
            try await writer.recordReview(ReviewPrompt.grade(button), annotationID: card.annotation.id)
            withAnimation { deck.finishGrading(card, saved: true); revealed = false }
            problem = nil
        } catch {
            deck.finishGrading(card, saved: false)
            problem = "Could not save that grade."
        }
    }

    private func open(_ card: LibraryNote) {
        app.open(card.entry, link: .annotation(bookID: card.entry.id, annotationID: card.annotation.id))
    }
}

/// The card: the prompt on the front, the whole passage and your note on the back.
private struct CardFlip: View {
    let note: LibraryNote
    let revealed: Bool
    let open: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(note.entry.book.title).font(Typo.ui(14, weight: .semibold)).foregroundStyle(palette.accent).lines(2)
            if let chapter = note.annotation.chapter, !chapter.isEmpty { Text(chapter).font(Typo.ui(12)).foregroundStyle(palette.tertiary).lines(1) }
            ViewThatFits(in: .vertical) {
                passage
                ScrollView { passage }.scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 260, alignment: .topLeading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(palette.rule, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("review-card")
    }

    private var passage: some View {
            VStack(alignment: .leading, spacing: 16) {
                if revealed {
                    Text(note.annotation.quote).font(Typo.serif(20)).lineSpacing(5).foregroundStyle(palette.ink)
                    if !note.annotation.note.isEmpty {
                        Card { VStack(alignment: .leading, spacing: 6) {
                            Text("Your note").sectionLabel(palette)
                            Text(note.annotation.note).font(Typo.ui(16)).foregroundStyle(palette.ink)
                        } }
                    }
                    Button("Open in book", action: open).font(Typo.ui(15, weight: .medium)).frame(minHeight: 44)
                } else {
                    Text("What comes next?").sectionLabel(palette)
                    Text(ReviewPrompt.front(of: note.annotation.quote)).font(Typo.serif(21)).lineSpacing(5).foregroundStyle(palette.ink)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

    }
}

/// What Today shows about learning: today's lesson and the highlights due for review.
@MainActor
@Observable
final class GuruGlance {
    private(set) var today: GuruToday?
    private(set) var due = 0

    func load(_ app: AppModel) async {
        today = try? await app.hub?.api.guruToday()
        due = (try? await app.writer?.reviewQueue().count) ?? 0
    }
}

/// The entry on Today. It is a section only while there is something to show.
struct GuruTodaySection: View {
    let glance: GuruGlance
    @Environment(AppModel.self) private var app

    var body: some View {
        if glance.today?.lesson != nil || (glance.today?.activeGoals ?? 0) > 0 || glance.due > 0 {
            Section {
                if let lesson = glance.today?.lesson {
                    NavigationLink(value: AppRoute.lesson(lesson.id)) {
                        ListRow(lesson.isCompleted ? "Lesson done: \(lesson.title)" : lesson.title,
                                subtitle: "\(GuruText.topicPrefix(lesson))Day \(lesson.dayNumber) · \(GuruText.minutes(lesson)) min",
                                symbol: AppSection.learning.symbol)
                    }
                    .accessibilityIdentifier("today-lesson")
                } else if (glance.today?.activeGoals ?? 0) > 0 {
                    Button { app.show(.learning) } label: {
                        HStack { ListRow("Write today's lesson", subtitle: "Guru has a lesson ready to write", symbol: AppSection.learning.symbol); Spacer() }
                    }
                    .accessibilityIdentifier("today-write-lesson")
                }
                if glance.due > 0 {
                    NavigationLink(value: AppRoute.section(.review)) {
                        ListRow("Review · \(glance.due) due", subtitle: "Recall what you highlighted", symbol: AppSection.review.symbol)
                    }
                    .accessibilityIdentifier("today-review")
                }
            }
        }
    }
}
