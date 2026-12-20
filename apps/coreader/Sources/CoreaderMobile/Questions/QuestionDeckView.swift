import CoreaderKit
import CoreaderUI
import SwiftUI

/// Open questions as a deck: one card at a time with its page above it. Swipe right to
/// answer, left to put it off for two weeks, up to dismiss. Today's deck is 15 cards.
struct QuestionDeckView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var model: QuestionDeckModel?

    var body: some View {
        Group {
            if let model {
                DeckContent(model: model)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(palette.page)
        .task {
            guard model == nil, let api = app.hub?.api else { return }
            let made = QuestionDeckModel(api: api, store: QuestionTriageStore(fileURL: Self.fileURL))
            model = made
            await made.reload()
        }
    }

    private static var fileURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Coreader/question-triage.json")
    }
}

private struct DeckContent: View {
    @Bindable var model: QuestionDeckModel
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var answering: OpenQuestionCard?

    var body: some View {
        VStack(spacing: 0) {
            filters
            counter
            deck
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            actionBar
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
        }
        .overlay(alignment: .bottom) { toast }
        .searchable(text: $model.text, prompt: "Search questions")
        .onSubmit(of: .search) { Task { await model.reload() } }
        .onChange(of: model.text) { _, text in if text.isEmpty { Task { await model.reload() } } }
        .onChange(of: model.filter) { _, _ in Task { await model.reload() } }
        .sheet(item: $answering) { card in
            AnswerComposer(card: card) { text in
                guard let hub = app.hub else { return "Mastisk is not set up." }
                let outcome = try? await hub.answerQuestion(articleID: card.articleID, heading: card.heading, questionHTML: card.html, text: text)
                switch outcome {
                case .done?, .queued?:
                    Haptics.success()
                    model.decide(.answered)
                    return nil
                case .rejected(_, let message)?: return message
                case nil: return "Could not save the answer."
                }
            } ask: {
                app.ask(scope: .article(id: card.articleID, title: card.articleTitle), selection: card.text)
            }
            .environment(\.palette, palette)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Haptics.tick(); model.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .disabled(!model.canUndo).accessibilityIdentifier("deck-undo")
            }
        }
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(QuestionDeckModel.Filter.allCases) { filter in
                    Button { Haptics.tick(); model.filter = filter } label: {
                        Chip(filter.rawValue, isSelected: model.filter == filter)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.filter == filter ? .isSelected : [])
                    .accessibilityIdentifier("deck-filter-\(filter.rawValue.lowercased())")
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 8)
    }

    private var counter: some View {
        Text("\(min(model.done, model.quota)) / \(model.quota) today")
            .font(Typo.ui(14, weight: .semibold)).monospacedDigit().foregroundStyle(palette.secondary)
            .padding(.bottom, 4)
            .accessibilityIdentifier("deck-counter")
    }

    @ViewBuilder private var deck: some View {
        if model.remaining == 0 && model.done > 0 {
            EmptyState(symbol: "checkmark.circle", title: "That's today's \(model.quota)",
                       message: "Open questions keep. Come back tomorrow, or go through \(QuestionTriage.batchSize) more now.",
                       actionTitle: "\(QuestionTriage.batchSize) more") { model.moreToday() }
        } else if let problem = model.problem, model.queue.isEmpty {
            EmptyState(symbol: "exclamationmark.triangle", title: "Could not load", message: problem, tone: .problem,
                       actionTitle: "Try again") { Task { await model.reload() } }
        } else if model.isEmpty {
            EmptyState(symbol: "questionmark.bubble", title: "No open questions here",
                       message: model.text.isEmpty && model.filter == .recent ? "When your agents flag something they cannot answer yet, it shows up here." : "Nothing matches. Try another filter.")
        } else if model.queue.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ZStack {
                ForEach(Array(model.visible.enumerated().reversed()), id: \.element.id) { depth, card in
                    if depth == 0 {
                        TopCard(card: card, onDecide: { handle($0) })
                            .transition(.identity)
                    } else {
                        QuestionCardFace(card: card)
                            .scaleEffect(1 - 0.03 * CGFloat(depth), anchor: .top)
                            .offset(y: 26 * CGFloat(depth))
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 28)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.queue.first?.id)
        }
    }

    private var actionBar: some View {
        HStack(spacing: 22) {
            round("clock", "Snooze 14 days", id: "deck-snooze") { handle(.snoozed) }
            round("xmark", "Dismiss", id: "deck-dismiss") { handle(.dismissed) }
            round("sparkles", "Ask the wiki", id: "deck-ask") { askWiki() }
            round("square.and.pencil", "Answer", prominent: true, id: "deck-answer") { handle(.answered) }
        }
        .padding(.bottom, 12)
        .opacity(model.queue.isEmpty || model.remaining == 0 ? 0.35 : 1)
        .disabled(model.queue.isEmpty || model.remaining == 0)
    }

    private func round(_ symbol: String, _ label: String, prominent: Bool = false, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 20, weight: .semibold))
                .foregroundStyle(prominent ? Color.white : palette.ink)
                .frame(width: 56, height: 56)
                .background(prominent ? palette.accentFill : palette.surface, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label).accessibilityIdentifier(id)
    }

    @ViewBuilder private var toast: some View {
        if let words = model.toast {
            HStack(spacing: 14) {
                Text(words).font(Typo.ui(15, weight: .medium))
                if model.canUndo { Button("Undo") { Haptics.tick(); model.undo() }.font(Typo.ui(15, weight: .bold)).foregroundStyle(palette.accent) }
            }
            .padding(.horizontal, 18).frame(minHeight: 44)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(palette.rule))
            .padding(.bottom, 96)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityIdentifier("deck-toast")
        }
    }

    private func handle(_ outcome: QuestionDeckModel.Outcome) {
        guard let card = model.queue.first else { return }
        switch outcome {
        case .answered: answering = card
        case .dismissed, .snoozed:
            Haptics.commit()
            withAnimation { model.decide(outcome) }
        }
    }

    private func askWiki() {
        guard let card = model.queue.first else { return }
        app.ask(scope: .article(id: card.articleID, title: card.articleTitle), selection: card.text)
    }
}

/// The top card: follows the finger, tints toward what the swipe will do, and commits past
/// 110 pt. Right opens the answer sheet and the card stays until the answer is saved.
private struct TopCard: View {
    let card: OpenQuestionCard
    let onDecide: (QuestionDeckModel.Outcome) -> Void
    @State private var drag = CGSize.zero
    @State private var armed: QuestionDeckModel.Outcome?
    @Environment(\.palette) private var palette

    private static let threshold: CGFloat = 110

    var body: some View {
        QuestionCardFace(card: card, tint: tint)
            .offset(x: drag.width, y: min(drag.height, 0))
            .rotationEffect(.degrees(Double(drag.width) / 24))
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        drag = value.translation
                        let intent = Self.intent(for: value.translation)
                        if intent != armed { if intent != nil { Haptics.tick() }; armed = intent }
                    }
                    .onEnded { value in
                        let intent = Self.intent(for: value.translation)
                        guard let intent else { withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { drag = .zero; armed = nil }; return }
                        if intent == .answered {
                            // The card stays: the sheet decides whether it is answered.
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { drag = .zero; armed = nil }
                            onDecide(.answered)
                        } else {
                            withAnimation(.easeIn(duration: 0.18)) {
                                drag = CGSize(width: intent == .snoozed ? -600 : 0, height: intent == .dismissed ? -700 : 0)
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { onDecide(intent); drag = .zero; armed = nil }
                        }
                    }
            )
            .accessibilityAction(named: "Answer") { onDecide(.answered) }
            .accessibilityAction(named: "Dismiss") { onDecide(.dismissed) }
            .accessibilityAction(named: "Snooze 14 days") { onDecide(.snoozed) }
            .accessibilityIdentifier("deck-card")
    }

    private static func intent(for t: CGSize) -> QuestionDeckModel.Outcome? {
        switch QuestionTriage.swipeOutcome(width: t.width, height: t.height, threshold: threshold) {
        case .answered?: .answered
        case .snoozed?: .snoozed
        case .dismissed?: .dismissed
        case nil: nil
        }
    }

    /// The colour and word the card takes on while it is dragged.
    private var tint: (color: Color, label: String, amount: Double)? {
        let t = drag
        let amount: Double
        let color: Color
        let label: String
        if abs(t.width) >= abs(t.height) {
            amount = min(abs(t.width) / Self.threshold, 1)
            if t.width > 0 { color = .green; label = "Answer" } else { color = .orange; label = "Snooze 14 days" }
        } else if t.height < 0 {
            amount = min(abs(t.height) / Self.threshold, 1)
            color = .gray; label = "Dismiss"
        } else { return nil }
        return amount > 0.05 ? (color, label, amount) : nil
    }
}

/// A question and where it came from. The page title opens the page.
private struct QuestionCardFace: View {
    let card: OpenQuestionCard
    var tint: (color: Color, label: String, amount: Double)?
    @Environment(\.palette) private var palette

    /// The whole question: large when it fits, smaller when it does not, and only a very long
    /// one scrolls (with a fade at the foot so it does not look cut off).
    private var questionText: some View {
        ViewThatFits(in: .vertical) {
            text(21)
            text(17)
            ScrollView { text(17) }
                .scrollBounceBehavior(.basedOnSize)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.9), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        }
    }

    private func text(_ size: CGFloat) -> some View {
        Text(card.text).font(Typo.serif(size)).lineSpacing(5).foregroundStyle(palette.ink)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .textSelection(.enabled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            NavigationLink(value: AppRoute.article(ArticleRoute(id: card.articleID, title: card.articleTitle))) {
                HStack(spacing: 6) {
                    Text(card.articleTitle).font(Typo.ui(14, weight: .semibold)).foregroundStyle(palette.accent).lines(2).multilineTextAlignment(.leading)
                    Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(palette.accent)
                }
                .frame(minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the page this question is from")
            .accessibilityIdentifier("deck-source")
            questionText
            if let kind = card.articleKind { Text(kind).sectionLabel(palette) }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            if let tint {
                RoundedRectangle(cornerRadius: 24, style: .continuous).fill(tint.color.opacity(0.22 * tint.amount))
                    .overlay(Text(tint.label).font(Typo.ui(22, weight: .bold)).foregroundStyle(tint.color).opacity(tint.amount))
                    .allowsHitTesting(false)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(palette.rule, lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
    }
}

/// Where an answer is written: the question stays in view, the keyboard is up, and the
/// answer is saved as a note linked to the page.
private struct AnswerComposer: View {
    let card: OpenQuestionCard
    let save: (String) async -> String?
    let ask: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var text = ""
    @State private var saving = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text(card.articleTitle).font(Typo.ui(13, weight: .semibold)).foregroundStyle(palette.accent).lines(1)
                Text(card.text).font(Typo.serif(17)).foregroundStyle(palette.secondary).lines(5)
                TextField("Write your take…", text: $text, axis: .vertical)
                    .lineLimit(3...10).font(Typo.serif(19)).focused($focused)
                    .padding(14).background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityIdentifier("answer-field")
                if let problem { Text(problem).font(Typo.ui(14)).foregroundStyle(palette.danger) }
                HStack {
                    Button { dismiss(); ask() } label: { Chip("Ask the wiki", symbol: "sparkles") }.buttonStyle(.plain)
                    Spacer()
                    Text("Use the keyboard's mic to dictate").font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .background(palette.page)
            .navigationTitle("Your answer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") {
                        Task {
                            saving = true
                            problem = await save(text.trimmingCharacters(in: .whitespacesAndNewlines))
                            saving = false
                            if problem == nil { dismiss() }
                        }
                    }
                    .disabled(saving || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("answer-save")
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }
}
