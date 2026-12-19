import CoreaderKit
import SwiftUI

struct AskView: View {
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var question = ""
    @FocusState private var typing: Bool

    private var screens: HubScreens? { app.screens }
    private var session: AskSession? { screens?.ask }

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: HubBanner.make(isOffline: false, fetchedAt: nil, status: app.hubStatus), openSync: openSync)
            if let session { ConversationBar(session: session) }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let turns = session?.transcript.turns, !turns.isEmpty {
                            ForEach(turns) { turn in TurnView(turn: turn, retry: { question = turn.question }).id(turn.id) }
                        } else {
                            Text("Ask your Mastisk a question. It answers from your notes, articles and sources, and needs a connection.")
                                .font(Typo.ui(15)).foregroundStyle(palette.secondary)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: session?.transcript.turns.count) { _, _ in
                    if let last = session?.transcript.turns.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            HStack(spacing: 8) {
                TextField("Ask something", text: $question, prompt: Text("Ask something").foregroundStyle(palette.secondary), axis: .vertical)
                    .lineLimit(1...4)
                    .accessibilityIdentifier("ask-field")
                    .focused($typing)
                    .padding(10)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 10))
                Button { Task { await send() } } label: { Image(systemName: "arrow.up.circle.fill").font(.largeTitle).tapTarget() }
                    .disabled(CaptureText.cleaned(question) == nil || session?.transcript.isWaiting == true)
                    .accessibilityLabel("Send")
                    .accessibilityIdentifier("ask-send")
            }
            .padding(12)
            .background(palette.page)
        }
        .task { await session?.start() }
    }

    private func send() async {
        guard let session else { return }
        let text = question
        question = ""
        await session.ask(text)
    }
}

/// The conversation on screen: switch to a recent one, or start a new one.
private struct ConversationBar: View {
    let session: AskSession
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 4) {
            Menu {
                if session.recent.isEmpty {
                    Text("No conversations yet")
                } else {
                    ForEach(session.recent) { conversation in
                        Button {
                            Task { await session.open(conversation.id) }
                        } label: {
                            if conversation.id == session.transcript.conversationID {
                                Label(conversation.title, systemImage: "checkmark")
                            } else {
                                Text(conversation.title)
                            }
                        }
                    }
                }
            } label: {
                Label("Recent", systemImage: "clock.arrow.circlepath").font(Typo.ui(13, weight: .medium)).tapTarget()
            }
            .accessibilityIdentifier("ask-recent")
            Spacer(minLength: 0)
            if let notice = session.notice {
                Text(notice).font(Typo.ui(12)).foregroundStyle(palette.danger).lines(1)
            }
            Button { session.startNew() } label: {
                Label("New conversation", systemImage: "square.and.pencil").font(Typo.ui(13, weight: .medium)).tapTarget()
            }
            .disabled(session.transcript.isWaiting || session.transcript.turns.isEmpty)
            .accessibilityIdentifier("ask-new")
        }
        .padding(.horizontal, 16)
        .foregroundStyle(palette.accent)
    }
}

private struct TurnView: View {
    let turn: AskTranscript.Turn
    let retry: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(turn.question).font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink)
            switch turn.result {
            case .waiting:
                HStack(spacing: 8) { ProgressView(); Text("Thinking. This can take a minute.").font(Typo.ui(13)).foregroundStyle(palette.secondary) }
            case .answer(let text, let sources):
                ForEach(Array(MarkdownBlocks.parse(MarkdownBlocks.citing(text, sources: sources)).enumerated()), id: \.offset) { _, block in MarkdownBlockView(block: block) }
                if !sources.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Sources").font(Typo.ui(12, weight: .semibold)).foregroundStyle(palette.tertiary).padding(.bottom, 4)
                        ForEach(sources) { source in SourceRow(source: source) }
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

/// One cited source: its title and kind; tapping opens it when it leads somewhere.
private struct SourceRow: View {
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
        HStack(spacing: 10) {
            if let number = source.number {
                // The same number as the [n] marker in the answer.
                Text("\(number)").font(Typo.ui(12, weight: .semibold)).monospacedDigit().foregroundStyle(palette.accent)
                    .frame(minWidth: 22, minHeight: 22).background(palette.accent.opacity(0.12), in: Circle())
                    .accessibilityLabel("Source \(number)")
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(source.title).font(Typo.ui(14, weight: .semibold)).foregroundStyle(palette.ink).lines(2)
                Text(source.kind).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
            }
            Spacer(minLength: 0)
            if opens { Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.tertiary).accessibilityHidden(true) }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) { Rectangle().fill(palette.rule).frame(height: 0.5) }
        .accessibilityElement(children: .combine)
    }
}
