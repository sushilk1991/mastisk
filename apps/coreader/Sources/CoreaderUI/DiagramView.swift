import SwiftUI
import WebKit

/// A Mermaid diagram drawn by Pele, the same renderer, limits and sanitising as the web app
/// (`scripts/build-diagram.sh` bundles it). The page is local and sealed: a content security
/// policy allows only its own script, nothing navigates, and the diagram source goes in as
/// data. Tap or click to open it large, where it pinches and pans. Source Pele cannot draw
/// shows as text, as on the web.
public struct DiagramView: View {
    private let source: String
    @Environment(\.palette) private var palette
    @State private var height: CGFloat = 160
    @State private var failed = false
    @State private var expanded = false

    public init(source: String) { self.source = source }

    public var body: some View {
        if failed {
            Text(source).font(Typo.mono(13)).foregroundStyle(palette.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityLabel("Diagram that could not be drawn")
        } else {
            DiagramWebView(source: source, palette: palette, interactive: false, height: $height, failed: $failed)
                .frame(height: height)
                .accessibilityHidden(true)
                .overlay {
                    Button { expanded = true } label: { Color.clear.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Diagram")
                        .accessibilityHint("Opens it large")
                        .accessibilityIdentifier("diagram")
                }
                .sheet(isPresented: $expanded) { ExpandedDiagram(source: source) }
        }
    }
}

private struct ExpandedDiagram: View {
    let source: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var height: CGFloat = 0
    @State private var failed = false

    var body: some View {
        #if os(macOS)
        // Its own bar: a sheet's system toolbars do not take the app's colours.
        VStack(spacing: 0) {
            HStack {
                Text("Diagram").font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).frame(height: 52)
            Divider().overlay(palette.rule)
            drawing
        }
        .background(palette.page)
        .frame(minWidth: 860, idealWidth: 1000, minHeight: 560, idealHeight: 720)
        .onExitCommand { dismiss() }
        #else
        NavigationStack {
            drawing
                .background(palette.page)
                .navigationTitle("Diagram")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #endif
    }

    private var drawing: some View {
        DiagramWebView(source: source, palette: palette, interactive: true, height: $height, failed: $failed)
    }
}

#if os(iOS)
private typealias PlatformViewRepresentable = UIViewRepresentable
#else
private typealias PlatformViewRepresentable = NSViewRepresentable

/// A drawing inside a scrolling page: the wheel and clicks belong to the page around it.
private final class PassiveWebView: WKWebView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif

private struct DiagramWebView: PlatformViewRepresentable {
    let source: String
    let palette: Palette
    let interactive: Bool
    @Binding var height: CGFloat
    @Binding var failed: Bool

    /// Pele's variables (`--pele-*`), from the app's palette.
    private var theme: [String: String] {
        let hex = palette.hex
        return ["bg": hex["page"] ?? "#ffffff", "fg": hex["ink"] ?? "#000000", "muted": hex["secondary"] ?? "#666666",
                "line": hex["tertiary"] ?? "#666666", "surface": hex["surface"] ?? "#eeeeee", "surface-alt": hex["raised"] ?? "#dddddd",
                "border": hex["rule"] ?? "#cccccc", "accent": hex["accent"] ?? "#0055cc", "critical": hex["danger"] ?? "#cc0000",
                "error": hex["danger"] ?? "#cc0000", "font": "-apple-system, system-ui, sans-serif", "font-mono": "ui-monospace, Menlo, monospace"]
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    #if os(iOS)
    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: configuration(context))
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = interactive
        web.isUserInteractionEnabled = interactive
        load(web, context)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) { update(web, context) }
    #else
    func makeNSView(context: Context) -> WKWebView {
        let configuration = configuration(context)
        let web = interactive ? WKWebView(frame: .zero, configuration: configuration) : PassiveWebView(frame: .zero, configuration: configuration)
        web.setValue(false, forKey: "drawsBackground")
        web.allowsMagnification = interactive
        if interactive { web.pageZoom = 1.4 }
        load(web, context)
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) { update(web, context) }
    #endif

    private func configuration(_ context: Context) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(Bridge(context.coordinator), name: "diagram")
        return configuration
    }

    private func load(_ web: WKWebView, _ context: Context) {
        web.navigationDelegate = context.coordinator
        if let page = Bundle.main.url(forResource: "diagram", withExtension: "html", subdirectory: "Diagram") {
            context.coordinator.page = page
            web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        } else {
            DispatchQueue.main.async { failed = true }
        }
    }

    private func update(_ web: WKWebView, _ context: Context) {
        context.coordinator.parent = self
        context.coordinator.draw(in: web)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: DiagramWebView
        var page: URL?
        private var ready = false
        private var drawn: String?
        weak var web: WKWebView?

        init(_ parent: DiagramWebView) { self.parent = parent }

        func draw(in web: WKWebView) {
            self.web = web
            guard ready else { return }
            let key = parent.source + "\u{0}" + (parent.theme["bg"] ?? "") + (parent.theme["fg"] ?? "")
            guard drawn != key else { return }
            drawn = key
            web.callAsyncJavaScript("document.body.classList.toggle('large', interactive); renderDiagram(source, theme, interactive)",
                                    arguments: ["source": parent.source, "theme": parent.theme, "interactive": parent.interactive],
                                    in: nil, in: .page, completionHandler: nil)
        }

        func receive(_ body: Any) {
            guard let message = body as? [String: Any], let kind = message["kind"] as? String else { return }
            switch kind {
            case "ready":
                ready = true
                if let web { draw(in: web) }
            case "size":
                if let value = message["height"] as? Double, value > 0, abs(parent.height - value) > 1, !parent.interactive { parent.height = value }
            case "failed":
                parent.failed = true
            default:
                break
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            // Only the bundled page itself; no link in a diagram goes anywhere.
            navigationAction.request.url == page ? .allow : .cancel
        }
    }

    /// WebKit keeps its script handlers alive; this holds the coordinator weakly.
    private final class Bridge: NSObject, WKScriptMessageHandler {
        weak var coordinator: Coordinator?
        init(_ coordinator: Coordinator) { self.coordinator = coordinator }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let body = message.body
            Task { @MainActor in coordinator?.receive(body) }
        }
    }
}
