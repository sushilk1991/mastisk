import CoreaderKit
import CoreaderUI
import SwiftUI
import WebKit

/// A question for the wiki, answered with the sources it drew on. Needs Mastisk live: an
/// answer cannot be queued.
struct HubAsk: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var question = ""
    @FocusState private var focused: Bool

    var body: some View {
        let hub = app.hub
        let turns = hub.ask?.transcript.turns ?? []
        VStack(spacing: 0) {
            if let session = hub.ask { ConversationBar(session: session) }
            HubPage(width: 740, followsEnd: !turns.isEmpty) {
                VStack(alignment: .leading, spacing: 36) {
                    if turns.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Ask your wiki").font(Typo.display(30)).foregroundStyle(palette.ink)
                            Text(hub.isOffline
                                 ? "Asking needs Mastisk to be reachable, and it is not right now. Reading and writing notes still work."
                                 : "Questions are answered from what Mastisk has read, with the sources shown. Follow-ups continue the same conversation.")
                                .font(Typo.serif(16, italic: true)).foregroundStyle(palette.secondary).lineSpacing(5)
                        }
                    }
                    ForEach(turns) { ExchangeView(turn: $0) }
                }
            }
            bar
        }
        .task(id: hub.baseURL) { await hub.ask?.start() }
    }

    private var bar: some View {
        let hub = app.hub
        let blocked = hub.isOffline || hub.baseURL == nil
        return HStack(spacing: 10) {
            TextField("", text: $question, prompt: Text(blocked ? "Ask needs Mastisk to be reachable" : "Ask a question").foregroundStyle(palette.tertiary))
                .textFieldStyle(.plain).font(Typo.ui(14)).foregroundStyle(palette.ink)
                .focused($focused).onSubmit(send).disabled(blocked)
                .accessibilityLabel("Question for Mastisk")
                .onChange(of: hub.inputFocusRequests) { focused = true }
            if hub.isAsking { ProgressView().controlSize(.small) }
            Button(action: send) {
                Text("Ask").font(Typo.ui(13, weight: .medium)).foregroundStyle(palette.page)
                    .padding(.horizontal, 16).frame(height: 28).background(palette.ink, in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Ask Mastisk (Return)")
            .accessibilityLabel("Ask")
            .disabled(blocked || hub.isAsking || question.trimmingCharacters(in: .whitespaces).isEmpty)
            .opacity(blocked || hub.isAsking || question.trimmingCharacters(in: .whitespaces).isEmpty ? 0.4 : 1)
        }
        .padding(.horizontal, 16).frame(height: 48)
        .background(palette.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(focused ? palette.accent.opacity(0.5) : palette.rule, lineWidth: focused ? 1 : 0.5))
        .frame(maxWidth: 740)
        .padding(.horizontal, 40).padding(.bottom, 18)
        .frame(maxWidth: .infinity)
    }

    private func send() {
        let asked = question
        question = ""
        Task { await app.hub.ask?.ask(asked) }
    }
}

/// The conversation on screen: switch to a recent one, or start a new one.
private struct ConversationBar: View {
    let session: AskSession
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 16) {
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
                Label("Recent", systemImage: "clock.arrow.circlepath").font(Typo.ui(12.5, weight: .medium))
            }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("Recent conversations")
            Spacer(minLength: 0)
            if let notice = session.notice {
                Text(notice).font(Typo.ui(12)).foregroundStyle(palette.danger).lineLimit(1)
            }
            Button { session.startNew() } label: {
                Label("New conversation", systemImage: "square.and.pencil").font(Typo.ui(12.5, weight: .medium))
            }
            .buttonStyle(.plain)
            .disabled(session.transcript.isWaiting || session.transcript.turns.isEmpty)
            .accessibilityLabel("New conversation")
        }
        .foregroundStyle(palette.accent)
        .padding(.horizontal, 40).padding(.top, 10)
        .frame(maxWidth: 820).frame(maxWidth: .infinity)
    }
}

private struct ExchangeView: View {
    let turn: AskTranscript.Turn
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(turn.question).font(Typo.display(22)).foregroundStyle(palette.ink).fixedSize(horizontal: false, vertical: true)
            switch turn.result {
            case .answer(let text, let sources):
                MarkdownText(text: MarkdownBlocks.citing(MarkdownBlocks.autolinkedMarkdown(HubText.wikiLinks(text, titles: app.hub.articles?.value ?? [])), sources: sources), baseSize: 15.5, prose: true)
                    .environment(\.openURL, OpenURLAction { url in
                        // A model wrote this from web pages: a link goes only where `LinkTarget` allows.
                        if url.scheme == HubText.articleScheme { Task { await app.hub.open(article: url.lastPathComponent) }; return .handled }
                        guard let target = LinkTarget.parse(url.absoluteString) else { return .discarded }
                        app.follow(target)
                        return .handled
                    })
                if !sources.isEmpty {
                    Text("Sources").sectionLabel(palette).padding(.top, 4)
                    FlowLayout(spacing: 6) {
                        ForEach(sources) { source in
                            Button {
                                if let target = source.target { app.follow(target) }
                            } label: {
                                HStack(spacing: 6) {
                                    if let number = source.number { Text("\(number)").monospacedDigit().foregroundStyle(palette.accent.opacity(0.7)) }
                                    Text(source.title).lineLimit(1)
                                }
                                .font(Typo.ui(12.5, weight: .medium)).foregroundStyle(palette.accent)
                                    .padding(.horizontal, 10).frame(height: 26).background(palette.accent.opacity(0.10), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(source.target == nil)
                        }
                    }
                }
            case .failed(let error):
                Label(error, systemImage: "exclamationmark.circle").font(Typo.ui(13)).foregroundStyle(palette.danger)
            case .waiting:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading the wiki…").font(Typo.ui(13)).foregroundStyle(palette.secondary)
                }
            }
        }
    }
}

// MARK: - The full Mastisk app

/// Mastisk's own web app, so nothing it can do is lost. Shown only while Mastisk is
/// reachable: offline, a plain explanation beats the browser's error page.
struct HubWeb: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var failure: String?
    @State private var reloads = 0

    var body: some View {
        let hub = app.hub
        if let base = hub.baseURL, !hub.isOffline, failure == nil {
            MastiskWebView(url: base, failure: $failure).id("\(base.absoluteString)#\(reloads)")
        } else {
            VStack(spacing: 10) {
                Image(systemName: "wifi.slash").font(.system(size: 28, weight: .light)).foregroundStyle(palette.tertiary).accessibilityHidden(true)
                Text("Mastisk is offline").font(Typo.display(22)).foregroundStyle(palette.ink)
                Text(failure ?? "The full Mastisk app needs a live connection. Everything under Today, Articles, Notes and Tasks keeps working from this Mac in the meantime.")
                    .font(Typo.ui(13)).foregroundStyle(palette.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                Button("Try again") {
                    failure = nil
                    reloads += 1
                    Task { await hub.refresh(libraryRoot: app.library.root) }
                }
                .buttonStyle(.plain).font(Typo.ui(13, weight: .medium)).foregroundStyle(palette.accent).padding(.top, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct MastiskWebView: NSViewRepresentable {
    let url: URL
    @Binding var failure: String?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // An isolated run keeps nothing: no cookies or storage shared with the installed app.
        configuration.websiteDataStore = AppPaths.isIsolated ? .nonPersistent() : .default()
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        web.setValue(false, forKey: "drawsBackground")
        web.load(URLRequest(url: url))
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: MastiskWebView
        init(_ parent: MastiskWebView) { self.parent = parent }

        /// Mastisk stays in the view; anything else opens in the browser.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let target = action.request.url, action.navigationType == .linkActivated,
                  target.host != parent.url.host || target.port != parent.url.port else { return decisionHandler(.allow) }
            if ["http", "https", "mailto"].contains(target.scheme) { NSWorkspace.shared.open(target) }
            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }

        private func fail(_ error: Error) {
            if (error as? URLError)?.code == .cancelled { return }
            parent.failure = "Mastisk did not answer: \(error.localizedDescription)"
        }
    }
}
