import CoreaderUI
import SwiftUI
import WebKit

/// A Mermaid diagram drawn by Pele, the same renderer, limits and sanitising as the web app
/// (`scripts/build-diagram.sh` bundles it). The page is local and sealed: a content security
/// policy allows only its own script, nothing navigates, and the diagram source goes in as
/// data. Tap to open it full screen, where it pinches and pans. Source Pele cannot draw
/// shows as text, as on the web.
struct DiagramView: View {
    let source: String
    @Environment(\.palette) private var palette
    @State private var height: CGFloat = 160
    @State private var failed = false
    @State private var expanded = false

    var body: some View {
        if failed {
            Text(source).font(.system(.footnote, design: .monospaced)).foregroundStyle(palette.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityLabel("Diagram that could not be drawn")
        } else {
            DiagramWebView(source: source, palette: palette, interactive: false, height: $height, failed: $failed)
                .frame(height: height)
                .overlay { Color.clear.contentShape(Rectangle()).onTapGesture { expanded = true } }
                .accessibilityElement()
                .accessibilityLabel("Diagram")
                .accessibilityHint("Opens it full screen")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("diagram")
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
        NavigationStack {
            DiagramWebView(source: source, palette: palette, interactive: true, height: $height, failed: $failed)
                .background(palette.page)
                .navigationTitle("Diagram")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
    }
}

private struct DiagramWebView: UIViewRepresentable {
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

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(Bridge(context.coordinator), name: "diagram")
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = interactive
        web.isUserInteractionEnabled = interactive
        web.navigationDelegate = context.coordinator
        if let page = Bundle.main.url(forResource: "diagram", withExtension: "html", subdirectory: "Diagram") {
            context.coordinator.page = page
            web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        } else {
            DispatchQueue.main.async { failed = true }
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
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
            web.callAsyncJavaScript("renderDiagram(source, theme, interactive)",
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
