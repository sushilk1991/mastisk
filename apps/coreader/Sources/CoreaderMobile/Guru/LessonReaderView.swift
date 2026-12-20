import CoreaderKit
import CoreaderUI
import SwiftUI

/// A lesson read a page at a time, the way a book is: big serif type, one idea per page, a
/// thin progress line, then the quiz one question per page and a calm last page. The tab bar
/// is hidden so nothing competes with the text.
struct LessonReaderView: View {
    let id: Int
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var lesson: GuruLesson?
    @State private var problem: String?
    @State private var quiz = LessonQuiz([])
    @State private var items: [Item] = []
    @State private var page = 0
    @State private var chatting = false
    // Kept here, not in the sheet: a link in the chat closes the sheet, and the typed question must survive.
    @State private var chatDraft = ""
    @State private var finishing = false
    @State private var finishProblem: String?

    enum Item: Hashable {
        case title
        case content(LessonPage)
        case question(Int)
        case finish
    }

    var body: some View {
        Group {
            if let lesson {
                reader(lesson)
            } else if let problem {
                EmptyState(symbol: "exclamationmark.triangle", title: "Could not open the lesson", message: problem, tone: .problem,
                           actionTitle: "Try again") { Task { await load() } }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(palette.page)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if lesson != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { chatting = true } label: { Label("Ask Guru", systemImage: "bubble.left.and.text.bubble.right") }
                        .accessibilityIdentifier("lesson-chat")
                }
            }
        }
        .sheet(isPresented: $chatting) { LessonChatSheet(lessonID: id, draft: $chatDraft).environment(\.palette, palette) }
        .task { if lesson == nil { await load() } }
    }

    private func reader(_ lesson: GuruLesson) -> some View {
        VStack(spacing: 0) {
            progress
            TabView(selection: $page) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    pageView(item, lesson: lesson)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .accessibilityIdentifier("lesson-pager")
            controls
        }
    }

    // MARK: Chrome

    private var progress: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(palette.rule)
                Rectangle().fill(palette.accent)
                    .frame(width: proxy.size.width * CGFloat(page) / CGFloat(max(items.count - 1, 1)))
                    .animation(.easeOut(duration: 0.25), value: page)
            }
        }
        .frame(height: 3)
        .accessibilityElement()
        .accessibilityLabel("Page \(page + 1) of \(items.count)")
    }

    private var controls: some View {
        HStack {
            Button { go(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                .disabled(page == 0).accessibilityLabel("Previous page")
            Spacer()
            Text("\(page + 1) / \(items.count)").font(Typo.ui(13)).foregroundStyle(palette.tertiary).monospacedDigit()
            Spacer()
            Button { go(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                .disabled(page >= items.count - 1).accessibilityLabel("Next page").accessibilityIdentifier("lesson-next")
        }
        .font(Typo.ui(17, weight: .semibold))
        .padding(.horizontal, 20)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
    }

    private func go(_ step: Int) {
        Haptics.tick()
        withAnimation(.easeInOut(duration: 0.25)) { page = min(max(page + step, 0), items.count - 1) }
    }

    // MARK: Pages

    @ViewBuilder private func pageView(_ item: Item, lesson: GuruLesson) -> some View {
        switch item {
        case .title: titlePage(lesson)
        case .content(let content): contentPage(content)
        case .question(let questionID):
            if let question = quiz.questions.first(where: { $0.id == questionID }) {
                QuizCardView(lessonID: lesson.id, question: question, number: (quiz.questions.firstIndex { $0.id == questionID } ?? 0) + 1,
                             of: quiz.questions.count, onGrade: { grade, answer in
                    quiz.record(grade, for: questionID, answer: answer)
                }, onNext: { go(1) }, onReload: { Task { await load() } })
                .id(questionID)
            }
        case .finish: finishPage(lesson)
        }
    }

    private func titlePage(_ lesson: GuruLesson) -> some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 14) {
                Text("\(GuruText.topicPrefix(lesson))Day \(lesson.dayNumber)").sectionLabel(palette)
                Text(lesson.title).font(Typo.display(32, weight: .semibold)).foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Text("\(GuruText.minutes(lesson)) min read" + (quiz.questions.isEmpty ? "" : " · \(quiz.questions.count) question\(quiz.questions.count == 1 ? "" : "s") at the end"))
                    .font(Typo.ui(15)).foregroundStyle(palette.secondary)
                Label("Swipe to turn the page", systemImage: "hand.draw").font(Typo.ui(14)).foregroundStyle(palette.tertiary).padding(.top, 20)
            }
        }
    }

    private func contentPage(_ content: LessonPage) -> some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 18) {
                if !content.heading.isEmpty {
                    Text(content.part > 1 ? "\(content.heading) (continued)" : content.heading)
                        .font(content.part > 1 ? Typo.ui(14, weight: .semibold) : Typo.display(26, weight: .semibold))
                        .foregroundStyle(content.part > 1 ? palette.tertiary : palette.ink)
                        .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                }
                switch content.kind {
                case .section: MarkdownView(markdown: content.body).readingSize()
                case .diagram: DiagramView(source: content.body)
                case .image: LessonFigure(path: content.imageURL ?? "", caption: content.heading)
                }
            }
        }
    }

    private func finishPage(_ lesson: GuruLesson) -> some View {
        PageScroll {
            VStack(spacing: 16) {
                Image(systemName: lesson.isCompleted ? "checkmark.seal.fill" : "checkmark.circle").font(.system(size: 54)).foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                Text(lesson.isCompleted ? "Lesson done" : "That's the lesson").font(Typo.display(28, weight: .semibold)).foregroundStyle(palette.ink)
                if !quiz.questions.isEmpty {
                    Text(quiz.next == nil ? "\(quiz.passed) of \(quiz.questions.count) recalled" : "\(quiz.answered) of \(quiz.questions.count) answered").font(Typo.ui(17)).foregroundStyle(palette.secondary)
                    if !quiz.missed.isEmpty {
                        Text("Guru will bring back \(quiz.missed.joined(separator: ", ")) in a later lesson.")
                            .font(Typo.ui(14)).foregroundStyle(palette.secondary).multilineTextAlignment(.center)
                    }
                    if quiz.next != nil {
                        Text("\(quiz.questions.count - quiz.answered) question\(quiz.questions.count - quiz.answered == 1 ? "" : "s") still open. Swipe back to answer them.")
                            .font(Typo.ui(14)).foregroundStyle(palette.secondary).multilineTextAlignment(.center)
                    }
                }
                if let finishProblem { Text(finishProblem).font(Typo.ui(14)).foregroundStyle(palette.danger) }
                Button(lesson.isCompleted ? "Close" : (finishing ? "Saving…" : "Mark done")) { Task { await finish(lesson) } }
                    .buttonStyle(PrimaryButtonStyle(fill: palette.accentFill)).disabled(finishing).padding(.top, 8)
                    .accessibilityIdentifier("lesson-done")
                Button("Ask Guru about it") { chatting = true }.font(Typo.ui(16, weight: .medium))
                Text("Guru writes one lesson a day. The next is ready tomorrow.").font(Typo.ui(13)).foregroundStyle(palette.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
        }
    }

    // MARK: Data

    private func load() async {
        do {
            guard let fetched = try await app.hub?.api.guruLesson(id: id) else { problem = "Mastisk is not set up."; return }
            lesson = fetched
            quiz = LessonQuiz(fetched.questions)
            items = [.title] + LessonPaging.pages(fetched.sections).map(Item.content) + fetched.questions.map { .question($0.id) } + [.finish]
            problem = nil
        } catch {
            problem = HubErrorText.message(for: error)
        }
    }

    private func finish(_ lesson: GuruLesson) async {
        guard !lesson.isCompleted else { dismiss(); return }
        finishing = true
        defer { finishing = false }
        do {
            try await app.hub?.api.completeLesson(id: lesson.id)
            Haptics.success()
            dismiss()
        } catch {
            finishProblem = HubErrorText.message(for: error)
        }
    }
}

/// One page's scroll view: 24 pt margins, a readable column on a wide screen.
private struct PageScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 24).padding(.vertical, 24)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
    }
}

/// A figure Guru drew. The path is on the Mastisk the phone is connected to.
private struct LessonFigure: View {
    let path: String
    let caption: String
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                case .failure: Label("The figure could not load.", systemImage: "photo").foregroundStyle(palette.secondary)
                default: ProgressView().frame(maxWidth: .infinity, minHeight: 180)
                }
            }
            .accessibilityLabel(caption.isEmpty ? "Figure" : caption)
        }
    }

    private var url: URL? {
        guard let base = app.hubAddress.address?.url else { return nil }
        return URL(string: path, relativeTo: base)?.absoluteURL
    }
}

// MARK: Quiz

/// One question: write what you remember, have Guru grade it at once, and see what it
/// wanted to hear.
private struct QuizCardView: View {
    let lessonID: Int
    let question: GuruQuestion
    let number: Int
    let of: Int
    let onGrade: (GuruGrade, String) -> Void
    let onNext: () -> Void
    let onReload: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var answer = ""
    @State private var submitting = false
    @State private var problem: String?
    @State private var needsSelfRating = false
    @FocusState private var focused: Bool

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 16) {
                Text("Quick check · \(number) of \(of)").sectionLabel(palette)
                if let concept = question.conceptTitle { Text(concept).font(Typo.ui(14, weight: .semibold)).foregroundStyle(palette.accent) }
                InlineText(question.question).font(Typo.serif(21)).foregroundStyle(palette.ink).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let grade = question.grade { result(grade) } else { input }
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder private var input: some View {
        TextField("Say it in your own words", text: $answer, axis: .vertical)
            .lineLimit(3...8).font(Typo.serif(18)).focused($focused)
            .padding(14).background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .disabled(submitting)
            .accessibilityIdentifier("quiz-answer")
        if needsSelfRating {
            Text("Guru cannot grade right now. How did you do?").font(Typo.ui(14)).foregroundStyle(palette.secondary)
            HStack(spacing: 8) {
                ForEach([("Missed it", 1), ("Got it", 3), ("Easy", 4)], id: \.1) { label, rating in
                    Button(label) { Task { await submit(selfRating: rating) } }
                        .font(Typo.ui(15, weight: .medium)).frame(maxWidth: .infinity, minHeight: 44)
                        .background(palette.surface, in: Capsule()).buttonStyle(.plain)
                }
            }
        } else {
            Button(submitting ? "Grading…" : "Check answer") { Task { await submit(selfRating: nil) } }
                .buttonStyle(PrimaryButtonStyle(fill: palette.accentFill))
                .disabled(submitting || answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("quiz-check")
            Button("I don't know") { answer = "I don't know."; Task { await submit(selfRating: nil) } }
                .font(Typo.ui(15)).foregroundStyle(palette.secondary).frame(maxWidth: .infinity, minHeight: 44).disabled(submitting)
        }
        if let problem { Text(problem).font(Typo.ui(14)).foregroundStyle(palette.danger) }
    }

    private func result(_ grade: GuruGrade) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(headline(grade.rating), systemImage: grade.isPass ? "checkmark.circle.fill" : "arrow.uturn.backward.circle.fill")
                .font(Typo.ui(19, weight: .semibold)).foregroundStyle(grade.isPass ? palette.accent : palette.secondary)
            if !grade.evidence.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Key points").sectionLabel(palette)
                    ForEach(grade.evidence, id: \.keyPoint) { item in
                        Label { Text(item.keyPoint).font(Typo.ui(15)).foregroundStyle(palette.ink).fixedSize(horizontal: false, vertical: true) }
                            icon: { Image(systemName: item.met ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(item.met ? palette.accent : palette.secondary) }
                            .accessibilityValue(item.met ? "covered" : "missed")
                    }
                }
            } else if !grade.keyPoints.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Key points").sectionLabel(palette)
                    ForEach(grade.keyPoints, id: \.self) { point in
                        Label { Text(point).font(Typo.ui(15)).foregroundStyle(palette.ink) } icon: { Image(systemName: "circle.fill").font(.system(size: 5)) }
                    }
                }
            }
            if !grade.feedback.isEmpty { Text(grade.feedback).font(Typo.ui(16)).foregroundStyle(palette.secondary).fixedSize(horizontal: false, vertical: true) }
            if !grade.modelAnswer.isEmpty {
                Card { VStack(alignment: .leading, spacing: 8) {
                    Text("A good answer").sectionLabel(palette)
                    Text(grade.modelAnswer).font(Typo.serif(17)).foregroundStyle(palette.ink).fixedSize(horizontal: false, vertical: true)
                } }
            }
            if let given = question.answerText, !given.isEmpty {
                Text("You said: \(given)").font(Typo.ui(14)).foregroundStyle(palette.secondary)
            }
            if !grade.isPass { Text("Guru will ask this again soon.").font(Typo.ui(13)).foregroundStyle(palette.tertiary) }
            Button(number == of ? "Finish" : "Next question", action: onNext).buttonStyle(PrimaryButtonStyle(fill: palette.accentFill))
        }
    }

    private func headline(_ rating: Int) -> String {
        switch rating { case 1: "Not quite"; case 2: "Partly there"; case 3: "Got it"; default: "Nailed it" }
    }

    private func submit(selfRating: Int?) async {
        guard let api = app.hub?.api else { return }
        submitting = true
        problem = nil
        focused = false
        defer { submitting = false }
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let grade = try await api.answer(question: question.id, text: text.isEmpty ? "I don't know." : text, selfRating: selfRating)
            grade.isPass ? Haptics.success() : Haptics.warning()
            onGrade(grade, text)
        } catch HubError.http(let status, _) where status == 503 {
            needsSelfRating = true
        } catch HubError.http(let status, _) where status == 409 {
            onReload()
        } catch {
            problem = HubErrorText.message(for: error)
        }
    }
}

// MARK: Chat

/// Questions about the lesson, answered by Guru with the lesson and your quiz in view.
struct LessonChatSheet: View {
    let lessonID: Int
    @Binding var draft: String
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var messages: [GuruChatMessage] = []
    @State private var sending = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if messages.isEmpty && !sending {
                                Text("Ask anything about this lesson.").font(Typo.ui(15)).foregroundStyle(palette.secondary).padding(.top, 24)
                            }
                            ForEach(messages) { message in
                                bubble(message).id(message.id)
                            }
                            if sending { HStack { ProgressView(); Text("Guru is thinking…").font(Typo.ui(14)).foregroundStyle(palette.secondary) }.id("thinking") }
                            if let problem { Text(problem).font(Typo.ui(14)).foregroundStyle(palette.danger) }
                        }
                        .padding(16)
                        .frame(maxWidth: 640).frame(maxWidth: .infinity)
                    }
                    .onChange(of: messages.count) { _, _ in withAnimation { proxy.scrollTo(messages.last?.id) } }
                    .onChange(of: sending) { _, now in if now { withAnimation { proxy.scrollTo("thinking") } } }
                }
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Ask Guru", text: $draft, axis: .vertical).lineLimit(1...5).font(Typo.ui(16)).focused($focused)
                        .padding(10).background(palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .accessibilityIdentifier("chat-field")
                    Button { Task { await send() } } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 32)) }
                        .tapTarget().disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityLabel("Send").accessibilityIdentifier("chat-send")
                }
                .padding(12).background(palette.page)
            }
            .background(palette.page)
            .navigationTitle("Ask Guru")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { messages = (try? await app.hub?.api.lessonChat(lessonID: lessonID)) ?? [] }
        }
        .presentationDetents([.medium, .large])
        .dismissesOnNavigation()
    }

    private func bubble(_ message: GuruChatMessage) -> some View {
        HStack {
            if !message.isGuru { Spacer(minLength: 40) }
            Group {
                if message.isGuru { MarkdownView(markdown: message.content) } else { Text(message.content).font(Typo.ui(16)) }
            }
            .foregroundStyle(message.isGuru ? palette.ink : Color.white)
            .padding(12)
            .background(message.isGuru ? palette.surface : palette.accentFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if message.isGuru { Spacer(minLength: 40) }
        }
    }

    private func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let api = app.hub?.api else { return }
        sending = true
        problem = nil
        let held = draft
        // Shown at once; the server's two messages replace it.
        messages.append(GuruChatMessage(id: -1, role: "user", content: text))
        draft = ""
        defer { sending = false }
        do {
            let stored = try await api.sendLessonChat(lessonID: lessonID, message: text)
            messages.removeAll { $0.id == -1 }
            messages += stored
        } catch {
            messages.removeAll { $0.id == -1 }
            // Never drop text: anything typed since (the sheet may have closed and reopened, and
            // another send may have failed too) stays, and the failed question is added back.
            draft = draft.isEmpty ? held : draft + "\n" + held
            problem = HubErrorText.message(for: error)
        }
    }
}
