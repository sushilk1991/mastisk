import CoreaderKit
import CoreaderUI
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// What the web reader (foliate-js through the bundled `bridge.js`) tells the app. The page
/// speaks the same protocol as on the Mac; only the messages this app uses are decoded.
enum WebReaderEvent {
    struct TOCEntry: Identifiable, Hashable {
        let id = UUID()
        var label: String
        var href: String
        var depth: Int
    }

    case ready
    case opened(title: String, toc: [TOCEntry])
    case openFailed(String)
    case relocated(cfi: String, fraction: Double, chapter: String, page: String)
    case selection(WebSelection)
    /// The Apple Pencil was drawn over text: the selection is to be highlighted at once.
    case penSelection(WebSelection)
    case selectionCleared
    case annotationTapped(id: String, rect: CGRect)
    /// A tap on the page that was not a link or a selection; `x` is 0...1 across the view.
    case tap(x: Double)
    case externalLink(URL)
}

/// A passage selected in the page. `rect` is in the web view's own coordinates.
struct WebSelection: Equatable {
    var text: String
    var cfi: String
    var chapter: String
    var fraction: Double
    var rect: CGRect

    var draft: SelectionDraft {
        SelectionDraft(text: text, locator: Locator(cfi: cfi, fraction: fraction, label: chapter.isEmpty ? nil : chapter), chapter: chapter)
    }

    init?(_ m: [String: Any]) {
        guard let text = m["text"] as? String, let cfi = m["cfi"] as? String, !text.isEmpty, !cfi.isEmpty else { return nil }
        self.text = text
        self.cfi = cfi
        chapter = m["chapter"] as? String ?? ""
        let fraction = (m["fraction"] as? NSNumber)?.doubleValue ?? 0
        self.fraction = fraction.isFinite ? fraction : 0
        rect = Self.rect(m["rect"])
    }

    static func rect(_ any: Any?) -> CGRect {
        guard let r = any as? [String: Any] else { return .zero }
        func v(_ k: String) -> CGFloat {
            let d = (r[k] as? NSNumber)?.doubleValue ?? 0
            return d.isFinite ? CGFloat(d) : 0
        }
        return CGRect(x: v("x"), y: v("y"), width: v("width"), height: v("height"))
    }
}

/// The web view with the system's selection menu (Copy, Look Up, Translate) taken out:
/// the reader shows one bar of its own at the selection, and the two used to fight over
/// the same spot.
final class ReaderWebView: WKWebView {
    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        ReaderMenu.stripSystemItems(builder)
    }
}

enum ReaderMenu {
    static func stripSystemItems(_ builder: any UIMenuBuilder) {
        for id: UIMenu.Identifier in [.standardEdit, .lookup, .share, .learn, .replace, .speech, .text, .format, .spelling, .substitutions, .find, .undoRedo, .font, .textStyle, .textSize, .textColor, .textStylePasteboard, .writingDirection] {
            builder.remove(menu: id)
        }
    }
}

/// Owns the `WKWebView` that renders EPUB, MOBI, AZW3 and saved articles. One per open book.
///
/// Safety rules, the same as on the Mac: the book is untrusted content. Only the bundled
/// page's scripts run (a CSP on the page, and the scheme handler serves nothing outside
/// the bundled `Web` folder besides the one book); only the main frame may message the
/// app; links out of the book open only as http(s) or mailto.
@MainActor
final class WebReaderController: NSObject {
    static let scheme = "coreader-app"

    let webView: WKWebView
    var onEvent: (WebReaderEvent) -> Void = { _ in }

    private let resources = ReaderResources()
    private var isReady = false
    private var pendingOpen: (() -> Void)?

    override init() {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(resources, forURLScheme: Self.scheme)
        config.suppressesIncrementalRendering = true
        let proxy = MessageProxy()
        config.userContentController.add(proxy, name: "coreader")
        webView = ReaderWebView(frame: .zero, configuration: config)
        super.init()
        proxy.target = self
        webView.accessibilityIdentifier = "reader-surface"
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsLinkPreview = false
        webView.navigationDelegate = self
        #if DEBUG
        webView.isInspectable = true
        #endif
        webView.load(URLRequest(url: URL(string: "\(Self.scheme)://web/reader.html")!))
    }

    // MARK: Commands

    struct Mark {
        var id: String
        var cfi: String
        var color: HighlightColor
        var hasNote: Bool

        var json: [String: Any] { ["id": id, "cfi": cfi, "color": color.rawValue, "hasNote": hasNote] }
    }

    func open(file: URL, lastCFI: String?, marks: [Mark], settings: [String: Any]) {
        resources.bookFile = file
        let options: [String: Any] = [
            "fileName": file.lastPathComponent,
            "lastCFI": lastCFI ?? "",
            "annotations": marks.map(\.json),
            "settings": settings,
        ]
        // The token keeps WebKit from serving a previous book from its cache.
        let name = file.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "book"
        let url = "\(Self.scheme)://web/__book__/\(UUID().uuidString)/\(name)"
        let run: () -> Void = { [weak self] in self?.call("open", url, options) }
        if isReady { run() } else { pendingOpen = run }
    }

    func next() { call("next") }
    func previous() { call("prev") }
    func go(toCFI cfi: String) { call("goTo", cfi) }
    func go(toHref href: String) { call("goTo", href) }
    func go(toFraction fraction: Double) { call("goToFraction", fraction) }
    func apply(settings: [String: Any]) { call("applySettings", settings) }
    func add(_ mark: Mark) { call("addAnnotation", mark.json) }
    func update(_ mark: Mark) { call("updateAnnotation", mark.json) }
    func removeAnnotation(id: String) { call("removeAnnotation", id) }
    func clearSelection() { call("clearSelection") }

    /// What is selected on the page right now (nil when nothing is), read from the page
    /// rather than from the last report: a colour tapped just after a handle drag must
    /// highlight what is on screen.
    func currentSelection() async -> WebSelection? {
        let value = try? await webView.evaluateJavaScript("window.reader.currentSelection()")
        return (value as? [String: Any]).flatMap(WebSelection.init)
    }

    private func call(_ method: String, _ arguments: Any...) {
        guard let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.fragmentsAllowed]),
              let json = String(data: data, encoding: .utf8) else { return }
        // Arguments travel as a JSON array literal, so no string is ever spliced into script.
        webView.evaluateJavaScript("window.reader.\(method)(...\(json))") { _, error in
            if let error { NSLog("reader.%@ failed: %@", method, error.localizedDescription) }
        }
    }

    // MARK: Events

    fileprivate func handle(_ body: Any) {
        guard let m = body as? [String: Any], let type = m["type"] as? String else { return }
        func s(_ key: String) -> String { m[key] as? String ?? "" }
        func d(_ key: String) -> Double {
            // The page can report NaN (a section of zero size); nothing downstream wants it.
            let value = (m[key] as? NSNumber)?.doubleValue ?? 0
            return value.isFinite ? value : 0
        }
        switch type {
        case "ready":
            isReady = true
            onEvent(.ready)
            pendingOpen?()
            pendingOpen = nil
        case "opened":
            let toc = (m["toc"] as? [[String: Any]] ?? []).map {
                WebReaderEvent.TOCEntry(label: $0["label"] as? String ?? "", href: $0["href"] as? String ?? "", depth: $0["depth"] as? Int ?? 0)
            }
            onEvent(.opened(title: s("title"), toc: toc))
        case "openFailed":
            onEvent(.openFailed(s("message")))
        case "relocate":
            // While a book is first laid out the page can report a position that is not a
            // number. Skipping it keeps the saved reading position from being reset.
            guard let raw = (m["fraction"] as? NSNumber)?.doubleValue, raw.isFinite else { break }
            onEvent(.relocated(cfi: s("cfi"), fraction: min(max(raw, 0), 1), chapter: s("chapter"), page: s("page")))
        case "selection":
            if let selection = WebSelection(m) { onEvent(.selection(selection)) } else { onEvent(.selectionCleared) }
        case "penSelection":
            if let selection = WebSelection(m) { onEvent(.penSelection(selection)) }
        case "selectionCleared":
            onEvent(.selectionCleared)
        case "annotationTap":
            onEvent(.annotationTapped(id: s("id"), rect: WebSelection.rect(m["rect"])))
        case "tap":
            onEvent(.tap(x: d("x")))
        case "log":
            NSLog("web[%@]: %@", s("level"), s("message"))
        case "externalLink":
            if let url = URL(string: s("href")), Self.mayOpen(url) { onEvent(.externalLink(url)) }
        default:
            break
        }
    }

    /// The only schemes a link out of a book may open.
    static func mayOpen(_ url: URL) -> Bool {
        ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
    }
}

extension WebReaderController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        // The reader page and the blob/about documents foliate creates stay inside; anything
        // else is a link out of the book.
        if url.scheme == Self.scheme || url.scheme == "blob" || url.scheme == "about" { return .allow }
        if navigationAction.navigationType == .linkActivated, Self.mayOpen(url) { onEvent(.externalLink(url)) }
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        onEvent(.openFailed("The reader stopped unexpectedly. Reopen the book to continue."))
    }
}

/// `WKUserContentController` retains its handler; the proxy breaks that cycle.
private final class MessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: WebReaderController?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        // Book content renders in sub-frames. Should a script in one ever run, it still
        // cannot forge reader events: only the main frame is listened to.
        guard message.frameInfo.isMainFrame else { return }
        target?.handle(message.body)
    }
}

/// Serves the bundled web reader and the open book over one origin, with a CSP that lets
/// only our own scripts run: books can carry JavaScript and must never execute it.
private final class ReaderResources: NSObject, WKURLSchemeHandler, @unchecked Sendable {
    /// Read on WebKit's callback and written from the main actor before a load starts.
    private let lock = NSLock()
    private var _bookFile: URL?
    var bookFile: URL? {
        get { lock.withLock { _bookFile } }
        set { lock.withLock { _bookFile = newValue } }
    }

    private let webRoot: URL = Bundle.main.resourceURL!.appendingPathComponent("Web", isDirectory: true)

    private static let csp = [
        "default-src 'self' blob: data:",
        "script-src 'self'",
        "style-src 'self' blob: data: 'unsafe-inline'",
        "img-src 'self' blob: data:",
        "font-src 'self' blob: data:",
        "media-src 'self' blob: data:",
        "connect-src 'self' blob: data:",
        "frame-src 'self' blob: data:",
        "object-src 'none'",
        "form-action 'none'",
    ].joined(separator: "; ")

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return fail(task, 400) }
        let fileURL: URL?
        if url.path.hasPrefix("/__book__/") {
            fileURL = bookFile
        } else {
            let candidate = webRoot.appendingPathComponent(url.path).standardizedFileURL
            // Never serve anything outside the bundled folder.
            fileURL = candidate.path.hasPrefix(webRoot.standardizedFileURL.path) ? candidate : nil
        }
        guard let fileURL, let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else { return fail(task, 404) }

        let mime: String
        switch fileURL.pathExtension.lowercased() {
        case "js", "mjs": mime = "text/javascript"
        case "html": mime = "text/html"
        case "css": mime = "text/css"
        case "json": mime = "application/json"
        default: mime = UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
        var headers = [
            "Content-Type": mime == "text/html" || mime == "text/javascript" ? "\(mime); charset=utf-8" : mime,
            "Content-Length": String(data.count),
            "Cache-Control": "no-store",
            "Access-Control-Allow-Origin": "*",
        ]
        if mime == "text/html" { headers["Content-Security-Policy"] = Self.csp }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    private func fail(_ task: any WKURLSchemeTask, _ status: Int) {
        task.didFailWithError(URLError(status == 404 ? .fileDoesNotExist : .badURL))
    }
}

/// Hosts the controller's web view in SwiftUI.
struct WebReaderView: UIViewRepresentable {
    let controller: WebReaderController

    func makeUIView(context: Context) -> WKWebView { controller.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
