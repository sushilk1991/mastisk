import CoreaderKit
import CoreaderUI
import SwiftUI
import WebKit

/// A question for the wiki, answered with the sources it drew on. Needs Mastisk live: an
/// answer cannot be queued.
struct HubAsk: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    private var question: String {
        get { app.hub.questionDraft }
        nonmutating set { app.hub.questionDraft = newValue }
    }
    @FocusState private var focused: Bool

    var body: some View {
        let hub = app.hub
        let turns = hub.ask?.transcript.turns ?? []
        VStack(spacing: 0) {
            Page(width: 740, followsEnd: !turns.isEmpty) {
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
            TextField("", text: Bindable(app.hub).questionDraft, prompt: Text(blocked ? "Ask needs Mastisk to be reachable" : "Ask a question").foregroundStyle(palette.tertiary))
                .textFieldStyle(.plain).font(Typo.ui(14)).foregroundStyle(palette.ink)
                .focused($focused).onSubmit(send).disabled(blocked)
                .accessibilityLabel("Question for Mastisk")
                .onChange(of: hub.inputFocusRequests) { focused = true }
            if hub.isAsking { ProgressView().controlSize(.small) }
            CapsuleButton(title: "Ask", action: send)
            .help("Ask Mastisk (Return)")
            .disabled(blocked || hub.isAsking || question.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.leading, 16).padding(.trailing, 10).frame(height: 46)
        .raisedCard(palette)
        .overlay { if focused { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.accent.opacity(0.5), lineWidth: 1) } }
        .frame(maxWidth: 740)
        .padding(.horizontal, Shell.margin).padding(.bottom, 20)
        .frame(maxWidth: .infinity)
    }

    private func send() {
        let asked = question
        question = ""
        Task { await app.hub.ask?.ask(asked) }
    }
}

/// In the page bar: switch to a recent conversation, or start a new one.
struct ConversationMenu: View {
    let session: AskSession
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 14) {
            if let notice = session.notice {
                Text(notice).font(Typo.ui(12)).foregroundStyle(palette.danger).lineLimit(1)
            }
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
            Button { session.startNew() } label: {
                Label("New conversation", systemImage: "square.and.pencil").font(Typo.ui(12.5, weight: .medium))
            }
            .buttonStyle(.plain)
            .disabled(session.transcript.isWaiting || session.transcript.turns.isEmpty)
            .accessibilityLabel("New conversation")
        }
        .foregroundStyle(palette.accent)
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
                MarkdownBlocksView(markdown: MarkdownBlocks.citing(MarkdownBlocks.autolinkedMarkdown(HubText.wikiLinks(text, titles: app.hub.articles?.value ?? [])), sources: sources))
                    .environment(\.openURL, OpenURLAction { url in
                        // A model wrote this from web pages: a link goes only where `LinkTarget` allows.
                        if url.scheme == HubText.articleScheme { Task { await app.hub.open(article: url.lastPathComponent) }; return .handled }
                        guard let target = LinkTarget.parse(url.absoluteString) else { return .discarded }
                        app.follow(target)
                        return .handled
                    })
                if !sources.isEmpty {
                    Text("Sources").groupHeading(palette).padding(.top, 4)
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

// MARK: - Mastisk's own pages

/// A page of Mastisk's web app, so nothing it can do is lost: the whole app, or for a section
/// the Mac has no page for, that page alone in this app's colours. Shown only while Mastisk is
/// reachable: offline, a plain explanation beats the browser's error page.
struct HubWeb: View {
    let section: AppSection
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var failure: String?
    @State private var reloads = 0

    var body: some View {
        let hub = app.hub
        if let base = hub.baseURL, !hub.isOffline, failure == nil {
            let url = base.appending(path: Self.path(of: section))
            MastiskWebView(url: url, style: style, failure: $failure).id("\(url.absoluteString)#\(app.theme.rawValue)#\(reloads)")
        } else {
            EmptyState(symbol: "wifi.slash", title: "Mastisk is offline",
                       message: failure ?? "\(section.title) needs a live connection. Today, Articles, Notes and To-dos keep working from this Mac in the meantime.",
                       actionTitle: "Try again") {
                failure = nil
                reloads += 1
                Task { await hub.refresh(libraryRoot: app.library.root) }
            }
            .frame(maxWidth: 520)
        }
    }

    private static func path(of section: AppSection) -> String {
        switch section {
        case .threads: "tweets"
        case .openQuestions: "open-questions"
        case .mastisk: ""
        default: section.rawValue
        }
    }

    /// The app's theme, and for a single page none of the web app's own navigation: the
    /// sidebar here does that.
    private var style: String {
        let hex = palette.hex
        // `!important`: Mastisk's own sheet is as specific and loads later.
        let variables = [("bg", "page"), ("bg-elev", "surface"), ("bg-sunk", "surface"), ("bg-card", "raised"), ("line", "rule"), ("line-soft", "rule"),
                         ("fg", "ink"), ("fg-mute", "secondary"), ("fg-faint", "tertiary"), ("fg-inv", "page"), ("accent", "accent")]
            .map { "--\($0.0): \(hex[$0.1] ?? "inherit") !important;" }.joined(separator: " ")
        let theme = ":root { color-scheme: \(app.theme.isDark ? "dark" : "light") !important; \(variables) }"
        guard section != .mastisk else { return theme }
        return theme + """
         .titlebar, .sidebar, .rail, .mobile-nav { display: none !important; }
        .app { grid-template-columns: minmax(0, 1fr) !important; grid-template-rows: minmax(0, 1fr) !important; }
        .main { grid-area: 1 / 1 !important; }
        .view { padding-top: 28px !important; }
        """
    }
}

private struct MastiskWebView: NSViewRepresentable {
    let url: URL
    let style: String
    @Binding var failure: String?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // An isolated run keeps nothing: no cookies or storage shared with the installed app.
        configuration.websiteDataStore = AppPaths.isIsolated ? .nonPersistent() : .default()
        // JSON-encoded, the style sheet is a safe JavaScript string literal.
        let css = (try? String(data: JSONEncoder().encode(style), encoding: .utf8)) ?? "\"\""
        configuration.userContentController.addUserScript(WKUserScript(
            source: "const s = document.createElement('style'); s.textContent = \(css); document.documentElement.append(s);",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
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
