import CoreaderKit
import CoreaderUI
import SwiftUI

/// What an Ask thread is about, as a symbol.
private extension HubAskScope.Kind {
    var symbol: String {
        switch self {
        case .article: "doc.text"
        case .note: "note.text"
        case .book: "book"
        case .digest: "sun.max"
        }
    }

    var suggestions: [String] {
        switch self {
        case .article: ["Summarise this article", "What are the open questions?", "How does this connect to my notes?"]
        case .note: ["What is this note about?", "What else in my wiki connects to it?"]
        case .book: ["Summarise my highlights", "What are the main ideas?", "Which of my notes disagree with it?"]
        case .digest: ["What matters most here?", "What should I read first?"]
        }
    }
}

/// The Ask section: the thread list and, at regular width, the open thread beside it.
/// On the phone the list is the root and a thread is pushed (`AppRoute.askThread`).
/// Two columns need room for a readable thread: an iPad in portrait, with the sidebar open,
/// does not have it and pushes threads like the phone does.
struct AskView: View {
    let openSync: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        GeometryReader { proxy in
            let split = proxy.size.width >= 720
            Group {
                if split {
                    HStack(spacing: 0) {
                        AskThreadList(split: true, openSync: openSync).frame(width: 330)
                        Divider()
                        AskThreadView()
                    }
                } else {
                    AskThreadList(split: false, openSync: openSync)
                }
            }
            .onChange(of: split, initial: true) { _, now in
                app.usesSplitLayout = now
                // A thread pushed while the columns were not showing is the right column now.
                if now { app.paths[.ask] = [] }
            }
        }
    }
}

// MARK: Thread list

/// Every thread, newest first and grouped by day; search, swipe to delete, New thread.
private struct AskThreadList: View {
    let split: Bool
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var query = ""

    private var session: AskSession? { app.screens?.ask }

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: HubBanner.make(isOffline: false, fetchedAt: nil, status: app.hubStatus), openSync: openSync)
            if let session {
                content(session)
            }
        }
        .background(palette.page)
        .searchable(text: $query, prompt: "Search threads")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { newThread() } label: { Label("New thread", systemImage: "square.and.pencil") }
                    .accessibilityIdentifier("ask-new")
            }
        }
        .task {
            await session?.refresh()
            // The wide layout always has a thread beside the list: the newest, unless one is already open.
            if split, let session, session.transcript.turns.isEmpty, session.transcript.conversationID == nil,
               session.scope == nil, let latest = session.conversations.first {
                await session.open(latest.id)
            }
        }
    }

    @ViewBuilder
    private func content(_ session: AskSession) -> some View {
        let groups = AskThreads.groups(session.conversations, query: query)
        if session.conversations.isEmpty && session.isLoadingList {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.conversations.isEmpty {
            EmptyState(symbol: "sparkles", title: "No threads yet",
                       message: "Ask your Mastisk a question, or open a book, note or article and choose Ask about this.",
                       actionTitle: "New thread") { newThread() }
        } else if groups.isEmpty {
            EmptyState(symbol: "magnifyingglass", title: "No matching threads", message: "Nothing matches “\(query)”.")
        } else {
            List {
                if let notice = session.notice {
                    Text(notice).font(Typo.ui(13)).foregroundStyle(palette.danger)
                }
                ForEach(groups) { group in
                    Section {
                        ForEach(group.threads) { thread in row(thread, session) }
                    } header: {
                        SectionHeader(group.title)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .accessibilityIdentifier("ask-threads")
            .refreshable { await session.refresh() }
        }
    }

    private func row(_ thread: HubConversationSummary, _ session: AskSession) -> some View {
        let selected = split && session.transcript.conversationID == thread.id
        return Button {
            if !split { app.paths[.ask] = [.askThread] }
            Task { await session.open(thread.id) }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(thread.title).font(Typo.ui(16, weight: .semibold)).foregroundStyle(palette.ink).lines(2)
                if !thread.preview.isEmpty {
                    Text(AskThreads.previewText(thread.preview)).font(Typo.ui(14)).foregroundStyle(palette.secondary).lines(2)
                }
                HStack(spacing: 8) {
                    if let scope = thread.scope {
                        Label(scope.label, systemImage: scope.kind.symbol).lines(1)
                    }
                    if thread.mode == "research" { Label("Web", systemImage: "globe") }
                    Spacer(minLength: 0)
                    Text("\(thread.messageCount / 2) \(thread.messageCount / 2 == 1 ? "question" : "questions")")
                }
                .labelStyle(.titleAndIcon)
                .font(Typo.ui(12)).foregroundStyle(palette.tertiary)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(selected ? palette.accent.opacity(0.12) : palette.surface)
        .accessibilityIdentifier("ask-thread-row")
        // No full swipe: deleting takes the swipe and then a tap on Delete.
        .swipeActions(allowsFullSwipe: false) {
            Button("Delete", role: .destructive) { Task { await session.delete(thread.id) } }
        }
    }

    private func newThread() {
        guard let session else { return }
        session.startNew()
        if !split { app.paths[.ask] = [.askThread] }
    }
}

// MARK: Thread

/// A thread over the open reader: the same view with a Done button.
struct AskSheet: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationStack {
            AskThreadView()
                .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Done") { app.askSheet = false } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The open thread: what it is about, the turns, and the composer.
struct AskThreadView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var question = ""
    @FocusState private var typing: Bool

    private var session: AskSession? { app.screens?.ask }

    var body: some View {
        Group {
            if let session { thread(session) } else {
                EmptyState(symbol: "network.slash", title: "Mastisk is not set up",
                           message: "Ask needs your Mastisk. Type its address in Settings.", actionTitle: "Open Settings") { app.section = .settings }
            }
        }
        .background(palette.page)
        .navigationTitle("Thread")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func thread(_ session: AskSession) -> some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: HubBanner.make(isOffline: false, fetchedAt: nil, status: app.hubStatus), openSync: { app.hubSheet = .sync })
            header(session)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        let turns = session.transcript.turns
                        if turns.isEmpty {
                            if session.isOpening { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) } else { intro(session) }
                        }
                        ForEach(turns) { turn in
                            TurnView(turn: turn, retry: { question = turn.question }).id(turn.id)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: session.transcript.turns.count) { _, _ in
                    if let last = session.transcript.turns.last { withAnimation { proxy.scrollTo(last.id, anchor: .top) } }
                }
            }
            composer(session)
        }
    }

    /// The scope chip, a notice about an earlier thread, and a failure to switch.
    @ViewBuilder
    private func header(_ session: AskSession) -> some View {
        let scope = session.scope
        if scope != nil || session.reopenedEarlier || session.notice != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let scope {
                    HStack(spacing: 6) {
                        Image(systemName: scope.kind.symbol).accessibilityHidden(true)
                        Text(scope.label).lines(1)
                        Button { session.clearScope() } label: {
                            Image(systemName: "xmark.circle.fill").tapTarget()
                        }
                        .accessibilityLabel("Remove \(AskThreads.kindName(scope.kind).lowercased()) from this thread")
                        .accessibilityIdentifier("ask-scope-clear")
                    }
                    .font(Typo.ui(13, weight: .medium))
                    .padding(.leading, 12).padding(.trailing, 2)
                    .frame(minHeight: 44)
                    .background(palette.accent.opacity(0.12), in: Capsule())
                    .foregroundStyle(palette.accent)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("ask-scope-chip")
                }
                if session.reopenedEarlier {
                    HStack {
                        Text("Your earlier thread about this.").font(Typo.ui(13)).foregroundStyle(palette.secondary)
                        Spacer(minLength: 8)
                        Button("New thread") { session.startNew(scope: session.scope, selection: session.selection) }
                            .font(Typo.ui(13, weight: .semibold))
                            .accessibilityIdentifier("ask-new-same-scope")
                    }
                }
                if let notice = session.notice { Text(notice).font(Typo.ui(12)).foregroundStyle(palette.danger) }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func intro(_ session: AskSession) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(session.scope.map { "Ask about \($0.label)" } ?? "Ask your Mastisk")
                .font(Typo.display(22, weight: .semibold)).foregroundStyle(palette.ink)
            Text(session.scope.map { "Answers lean on this \(AskThreads.kindName($0.kind).lowercased()) first, then the rest of your library." }
                 ?? "It answers from your notes, articles and books, and needs a connection.")
                .font(Typo.ui(15)).foregroundStyle(palette.secondary)
            let suggestions = session.selection != nil ? ["Explain this passage", "What is the counter-argument?"] : (session.scope?.kind.suggestions ?? [])
            ForEach(suggestions, id: \.self) { text in
                Button { Task { await session.ask(text) } } label: {
                    Card(padding: 12) {
                        HStack { Text(text).font(Typo.ui(15)).foregroundStyle(palette.ink); Spacer(); Image(systemName: "arrow.up.circle").foregroundStyle(palette.accent) }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("ask-suggestion")
            }
        }
    }

    private func composer(_ session: AskSession) -> some View {
        @Bindable var session = session
        return VStack(spacing: 8) {
            if let selection = session.selection {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "quote.opening").foregroundStyle(palette.accent).padding(.top, 12).accessibilityHidden(true)
                    Text(selection).font(Typo.serif(14, italic: true)).foregroundStyle(palette.secondary).lines(3).padding(.top, 10)
                    Spacer(minLength: 0)
                    Button { session.clearSelection() } label: { Image(systemName: "xmark.circle.fill").tapTarget() }
                        .accessibilityLabel("Remove the selected passage")
                }
                .padding(.leading, 12)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityIdentifier("ask-selection")
            }
            HStack(spacing: 8) {
                Button { session.research.toggle() } label: {
                    Image(systemName: "globe").font(.title3).tapTarget()
                        .foregroundStyle(session.research ? palette.accent : palette.tertiary)
                }
                .accessibilityLabel("Research mode")
                .accessibilityValue(session.research ? "On: adds live web results" : "Off: your library only")
                .accessibilityAddTraits(session.research ? .isSelected : [])
                .accessibilityIdentifier("ask-research")
                Card(padding: 10) {
                    TextField("Ask something", text: $question, prompt: Text(session.research ? "Ask, with the web" : "Ask something").foregroundStyle(palette.secondary), axis: .vertical)
                        .lineLimit(1...4)
                        .accessibilityIdentifier("ask-field")
                        .focused($typing)
                }
                Button { send(session) } label: { Image(systemName: "arrow.up.circle.fill").font(.largeTitle).tapTarget() }
                    .disabled(CaptureText.cleaned(question) == nil || session.transcript.isWaiting)
                    .accessibilityLabel("Send")
                    .accessibilityIdentifier("ask-send")
            }
        }
        .padding(12)
        .background(palette.page)
    }

    private func send(_ session: AskSession) {
        let text = question
        question = ""
        Task { await session.ask(text) }
    }
}

private struct TurnView: View {
    let turn: AskTranscript.Turn
    let retry: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(turn.question).font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink)
            switch turn.result {
            case .waiting:
                Pending()
            case .answer(let text, let sources):
                ForEach(Array(MarkdownBlocks.parse(MarkdownBlocks.citing(text, sources: sources)).enumerated()), id: \.offset) { _, block in MarkdownBlockView(block: block) }
                HStack(spacing: 4) {
                    Button { UIPasteboard.general.string = text } label: { Label("Copy", systemImage: "doc.on.doc").frame(minHeight: 44) }
                        .accessibilityIdentifier("ask-copy")
                    ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up").frame(minHeight: 44) }
                        .accessibilityIdentifier("ask-share")
                }
                .labelStyle(.titleAndIcon)
                .font(Typo.ui(13, weight: .medium)).foregroundStyle(palette.accent)
                .buttonStyle(.borderless)
                if !sources.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Sources").sectionLabel(palette)
                        ForEach(sources) { source in SourceCard(source: source) }
                    }
                }
            case .failed(let reason):
                Text(reason).font(Typo.ui(14)).foregroundStyle(palette.danger)
                Button("Ask again", action: retry).font(Typo.ui(13))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The answer is not streamed, so the wait is shown as what it is: working, and for how long.
private struct Pending: View {
    @State private var began = Date()
    @Environment(\.palette) private var palette

    var body: some View {
        TimelineView(.periodic(from: began, by: 1)) { context in
            let seconds = Int(context.date.timeIntervalSince(began))
            HStack(spacing: 8) {
                ProgressView()
                Text(seconds < 3 ? "Reading your library" : "Reading and writing · \(seconds) s")
                    .font(Typo.ui(13)).foregroundStyle(palette.secondary).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Working on the answer")
        }
    }
}

/// One cited source as a numbered card; tapping opens it when it leads somewhere.
private struct SourceCard: View {
    let source: AskSource
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        if let target = source.target {
            Button { app.follow(target) } label: { content(opens: true) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("ask-source")
        } else {
            content(opens: false).accessibilityIdentifier("ask-source")
        }
    }

    private func content(opens: Bool) -> some View {
        Card(padding: 10) {
            HStack(spacing: 10) {
                if let number = source.number {
                    // The same number as the [n] marker in the answer.
                    Text("\(number)").font(Typo.ui(12, weight: .semibold)).monospacedDigit().foregroundStyle(palette.accent)
                        .frame(minWidth: 24, minHeight: 24).background(palette.accent.opacity(0.12), in: Circle())
                        .accessibilityLabel("Source \(number)")
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(source.title).font(Typo.ui(14, weight: .semibold)).foregroundStyle(palette.ink).lines(2)
                    Text(source.kind).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                }
                Spacer(minLength: 0)
                if opens { Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.tertiary).accessibilityHidden(true) }
            }
            .frame(minHeight: 32)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
