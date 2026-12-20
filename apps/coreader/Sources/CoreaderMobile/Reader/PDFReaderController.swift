import CoreaderKit
import CoreaderUI
import PDFKit
import SwiftUI
import UIKit

struct PDFOutlineItem: Identifiable, Hashable {
    let id = UUID()
    var label: String
    var page: Int
    var depth: Int
}

enum PDFReaderEvent {
    case opened(pageCount: Int, outline: [PDFOutlineItem])
    case openFailed(String)
    case relocated(page: Int, count: Int)
    /// `rect` is in the PDF view's own coordinates.
    case selection(SelectionDraft, rect: CGRect)
    /// The Apple Pencil was drawn over text: highlight it at once.
    case penSelection(SelectionDraft)
    case selectionCleared
    /// A tap that was not on a highlight; `x` is 0...1 across the view.
    case tap(x: Double)
    case annotationTapped(id: String, rect: CGRect)
    /// The page scrolled: where the selection is now, if there is one.
    case scrolled(selection: CGRect?)
}

/// The PDF view with the system's selection menu removed (the reader has its own bar) and
/// the page kept fitted to the width until the reader pinches.
final class ReaderPDFView: PDFView {
    var onLayout: () -> Void = {}

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        ReaderMenu.stripSystemItems(builder)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout()
    }
}

/// PDF reading on PDFKit, in one of two modes (`ReaderPrefs.flow`): swipe, one page per screen
/// in a page view controller, or scroll, one continuous vertical column. Fitted, pinch and
/// double-tap zoom in both. Highlights are drawn as annotations in memory only: the PDF file is
/// never modified, `notes.md` is the record (`PDFAnchor` pins each to its page and quote).
@MainActor
final class PDFReaderController: NSObject, UIGestureRecognizerDelegate {
    /// The PDF view inside a host that can tone the page for dark and sepia themes.
    let host = UIView()
    let view = ReaderPDFView()
    var onEvent: (PDFReaderEvent) -> Void = { _ in }

    private let tone = UIView()
    private(set) var document: PDFDocument?
    private var marks: [String: [PDFAnnotation]] = [:]
    private var selectionTask: Task<Void, Never>?
    /// True from opening until the saved page is restored: PDFKit reports page 0 first, and
    /// saving that would overwrite where the reader was.
    private var restoring = true
    /// The page is at its fit-to-width size, so a resize (rotation, split view) refits it.
    private var fitted = true
    private var fitScale: CGFloat = 1
    private var penStart: CGPoint?
    /// Each page's crop box before trimming, by page index; empty while untrimmed.
    private var untrimmed: [Int: CGRect] = [:]
    /// The last trim setting asked for, so an unchanged one costs nothing (finding the margins reads text).
    private var trimRequested = false
    private var scrollToken: NSKeyValueObservation?
    /// One page per screen, turned by swiping (else one continuous vertical scroll).
    private(set) var paged = false

    override init() {
        super.init()
        configure(paged: false)
        view.autoScales = false
        view.displaysPageBreaks = true
        view.pageBreakMargins = UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        view.pageShadowsEnabled = false
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "reader-surface"
        view.onLayout = { [weak self] in self?.refit() }
        host.addSubview(view)
        view.frame = host.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tone.isUserInteractionEnabled = false
        tone.frame = host.bounds
        tone.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(tone)

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: view)
        center.addObserver(self, selector: #selector(selectionChanged), name: .PDFViewSelectionChanged, object: view)
        center.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: view)
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        double.delegate = self
        view.addGestureRecognizer(double)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        tap.require(toFail: double)
        view.addGestureRecognizer(tap)
        // A stroke of the Apple Pencil highlights what it crosses; a finger scrolls.
        let pen = UIPanGestureRecognizer(target: self, action: #selector(penStroke(_:)))
        pen.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        pen.delegate = self
        view.addGestureRecognizer(pen)
    }

    private func configure(paged: Bool) {
        self.paged = paged
        if paged {
            view.displayMode = .singlePage
            view.displayDirection = .horizontal
            view.usePageViewController(true, withViewOptions: [UIPageViewController.OptionsKey.interPageSpacing: 12])
        } else {
            view.usePageViewController(false)
            view.displayMode = .singlePageContinuous
            view.displayDirection = .vertical
        }
    }

    /// Swipe or scroll, keeping the page the reader is on.
    func setPaged(_ on: Bool) {
        guard on != paged, document != nil else { return }
        let keep = pageIndex
        scrollToken = nil
        configure(paged: on)
        view.layoutDocumentView()
        DispatchQueue.main.async { [weak self] in
            self?.trackScroll()
            self?.refit(force: true)
            self?.go(toPage: keep)
        }
    }

    /// Opens at `page`, or at `fraction` through the document when no page is given.
    func open(file: URL, page: Int?, fraction: Double?, annotations: [Annotation], paged: Bool, trims: Bool) {
        guard let document = PDFDocument(url: file) else {
            return onEvent(.openFailed("This PDF could not be opened. It may be damaged or password-protected."))
        }
        if paged != self.paged { configure(paged: paged) }
        self.document = document
        // Cropped before the view sees the pages: a page view controller does not re-read a crop box.
        setTrimsMargins(trims, relayout: false)
        view.document = document
        for annotation in annotations { add(annotation) }
        onEvent(.opened(pageCount: document.pageCount, outline: Self.outline(of: document)))
        // Layout has to settle before a jump lands on the right page.
        let target = page ?? fraction.map { Int((Double(max(document.pageCount - 1, 0)) * Book.clampedFraction($0)).rounded()) } ?? 0
        DispatchQueue.main.async { [weak self] in
            self?.trackScroll()
            self?.refit(force: true)
            self?.go(toPage: target)
            self?.restoring = false
            self?.pageChanged()
        }
    }

    private static func outline(of document: PDFDocument) -> [PDFOutlineItem] {
        var items: [PDFOutlineItem] = []
        func walk(_ node: PDFOutline, depth: Int) {
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                if let label = child.label, let page = child.destination?.page, let index = document.index(for: page) as Int?, !label.isEmpty {
                    items.append(PDFOutlineItem(label: label, page: index, depth: depth))
                }
                walk(child, depth: depth + 1)
            }
        }
        if let root = document.outlineRoot { walk(root, depth: 0) }
        return items
    }

    private func trackScroll() {
        func find(_ v: UIView) -> UIScrollView? {
            if let s = v as? UIScrollView { return s }
            for child in v.subviews { if let s = find(child) { return s } }
            return nil
        }
        guard scrollToken == nil, let scroll = find(view) else { return }
        scrollToken = scroll.observe(\.contentOffset) { [weak self] _, _ in
            Task { @MainActor in self?.scrolled() }
        }
    }

    private func scrolled() {
        var rect: CGRect?
        if let selection = view.currentSelection, let page = selection.pages.first, !(selection.string ?? "").isEmpty {
            rect = view.convert(selection.bounds(for: page), from: page)
        }
        onEvent(.scrolled(selection: rect))
    }

    // MARK: Look

    /// Light themes show the page as it is (sepia multiplies it with paper tone); dark
    /// themes invert it, which keeps text crisp where a dimmer would not.
    func apply(theme: ReaderTheme, page: UIColor) {
        if theme.isDark {
            host.backgroundColor = Self.inverted(page)
            tone.backgroundColor = .white
            tone.layer.compositingFilter = "differenceBlendMode"
        } else if theme == .sepia {
            host.backgroundColor = page
            tone.backgroundColor = page
            tone.layer.compositingFilter = "multiplyBlendMode"
        } else {
            host.backgroundColor = page
            tone.backgroundColor = .clear
            tone.layer.compositingFilter = nil
        }
    }

    private static func inverted(_ color: UIColor) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return UIColor(red: 1 - r, green: 1 - g, blue: 1 - b, alpha: 1)
    }

    // MARK: Layout and zoom

    private func refit(force: Bool = false) {
        guard view.document != nil, view.bounds.width > 0 else { return }
        let fit = view.scaleFactorForSizeToFit
        guard fit > 0, force || abs(fit - fitScale) > 0.001 else { return }
        fitScale = fit
        view.minScaleFactor = fit * 0.8
        view.maxScaleFactor = fit * 5
        if fitted || force { view.scaleFactor = fit }
    }

    /// Crops every page to the text column found on a sample of pages, so that "fit to width" fills
    /// the screen with print instead of margin. Only the in-memory crop box changes: the file is
    /// never written, highlights stay in page coordinates, and the original boxes come back when off.
    func setTrimsMargins(_ on: Bool, relayout: Bool = true) {
        guard let document, on != trimRequested else { return }
        trimRequested = on
        let keep = pageIndex
        if on {
            guard let margins = Self.textMargins(of: document) else { return }
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index) else { continue }
                let box = page.bounds(for: .cropBox)
                untrimmed[index] = box
                page.setBounds(CGRect(x: box.minX + box.width * margins.left, y: box.minY,
                                      width: box.width * (1 - margins.left - margins.right), height: box.height), for: .cropBox)
            }
        } else {
            for (index, box) in untrimmed { document.page(at: index)?.setBounds(box, for: .cropBox) }
            untrimmed = [:]
        }
        guard relayout else { return }
        // A page view controller keeps the pages it built: hand it the document again.
        if paged { view.document = nil; view.document = document } else { view.layoutDocumentView() }
        refit(force: true)
        go(toPage: keep)
    }

    /// The left and right margins, as fractions of the page width, that most pages can lose
    /// without touching text. Nil when there is little to gain (or no text: a scan).
    private static func textMargins(of document: PDFDocument) -> (left: CGFloat, right: CGFloat)? {
        let count = document.pageCount
        guard count > 0 else { return nil }
        let samples = Set((0..<min(count, 16)).map { count > 16 ? $0 * (count - 1) / 15 : $0 })
        var lefts: [CGFloat] = [], rights: [CGFloat] = []
        for index in samples {
            guard let page = document.page(at: index) else { continue }
            let box = page.bounds(for: .cropBox)
            guard box.width > 0, let text = page.selection(for: box)?.bounds(for: page).intersection(box), !text.isNull,
                  // A title page or a short last page says nothing about the column.
                  text.width > box.width * 0.35 else { continue }
            lefts.append((text.minX - box.minX) / box.width)
            rights.append((box.maxX - text.maxX) / box.width)
        }
        guard lefts.count >= 2 else { return nil }
        // Not the single widest page: one full-bleed table must not undo the trim for the book.
        let slack = lefts.count >= 8 ? 1 : 0
        let pad: CGFloat = 0.015
        let left = max(lefts.sorted()[slack] - pad, 0), right = max(rights.sorted()[slack] - pad, 0)
        return left + right >= 0.08 ? (left, right) : nil
    }

    @objc private func scaleChanged() {
        fitted = abs(view.scaleFactor - fitScale) < fitScale * 0.02
    }

    /// Double-tap: zoom so the column under the finger fills the width, or back to fit.
    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        guard !fitted else {
            let point = gesture.location(in: view)
            guard let page = view.page(for: point, nearest: true) else { return }
            let onPage = view.convert(point, to: page)
            // The text block of the page, and of the tapped line: a line about half the block
            // is one column of two, so zoom to it; anything else zooms to the whole block.
            let box = page.bounds(for: view.displayBox)
            let block = page.selection(for: box)?.bounds(for: page).intersection(box) ?? box
            var column = block
            if let line = page.selectionForLine(at: onPage)?.bounds(for: page),
               line.width > block.width * 0.3, line.width < block.width * 0.65 {
                column = CGRect(x: line.minX, y: block.minY, width: line.width, height: block.height)
            }
            let scale = min(max(view.bounds.width / (column.width * 1.08), fitScale * 1.15), fitScale * 3.5)
            view.scaleFactor = scale
            view.go(to: CGRect(x: column.minX - column.width * 0.04, y: onPage.y, width: column.width * 1.08, height: 1), on: page)
            fitted = false
            return
        }
        view.scaleFactor = fitScale
        fitted = true
    }

    var pageIndex: Int {
        guard let document, let page = view.currentPage else { return 0 }
        return document.index(for: page)
    }

    func next() { go(toPage: pageIndex + 1) }
    func previous() { go(toPage: pageIndex - 1) }

    func go(toPage index: Int) {
        guard let document, document.pageCount > 0, let page = document.page(at: min(max(index, 0), document.pageCount - 1)) else { return }
        // The top-left of the page at the top-left of the view. (`go(to: rect)` only makes
        // the rectangle visible: with a page already half on screen, a "next page" did nothing.)
        let box = page.bounds(for: view.displayBox)
        view.go(to: PDFDestination(page: page, at: CGPoint(x: box.minX, y: box.maxY)))
    }

    @objc private func pageChanged() {
        guard !restoring, let document, view.currentPage != nil else { return }
        onEvent(.relocated(page: pageIndex, count: document.pageCount))
    }

    // MARK: Selection

    @objc private func selectionChanged() {
        selectionTask?.cancel()
        selectionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            self?.reportSelection()
        }
    }

    /// The selection as the record wants it, read at the moment it is asked for.
    func currentDraft() -> (draft: SelectionDraft, rect: CGRect)? {
        guard let document, let selection = view.currentSelection, let found = PDFAnchor.draft(from: selection, in: document),
              let page = document.page(at: found.pageIndex) else { return nil }
        let union = found.rects.dropFirst().reduce(found.rects[0]) { $0.union($1) }
        let rect = view.convert(union, from: page)
        return (SelectionDraft(text: found.text, locator: PDFAnchor.locator(for: found, pageCount: document.pageCount)), rect)
    }

    private func reportSelection() {
        guard let current = currentDraft() else { return onEvent(.selectionCleared) }
        onEvent(.selection(current.draft, rect: current.rect))
    }

    func clearSelection() { view.clearSelection() }

    @objc private func penStroke(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: view)
        switch gesture.state {
        case .began:
            penStart = point
        case .changed:
            guard let start = penStart, let page = view.page(for: start, nearest: false),
                  view.page(for: point, nearest: false) == page,
                  let selection = page.selection(from: view.convert(start, to: page), to: view.convert(point, to: page)) else { return }
            view.setCurrentSelection(selection, animate: false)
        case .ended:
            penStart = nil
            if let current = currentDraft() { onEvent(.penSelection(current.draft)) }
        default:
            penStart = nil
        }
    }

    // MARK: Highlights

    func add(_ a: Annotation) {
        guard a.kind == .highlight, let document, let index = a.locator.page, let page = document.page(at: index) else { return }
        remove(id: a.id)
        var made: [PDFAnnotation] = []
        for rect in PDFAnchor.rects(for: a, in: document) {
            let mark = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
            mark.color = UIColor(a.color.color).withAlphaComponent(0.42)
            mark.userName = a.id
            page.addAnnotation(mark)
            made.append(mark)
        }
        marks[a.id] = made
    }

    func update(_ a: Annotation) { add(a) }

    func remove(id: String) {
        for mark in marks[id] ?? [] { mark.page?.removeAnnotation(mark) }
        marks[id] = nil
    }

    // MARK: Taps

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: view)
        if let page = view.page(for: point, nearest: false),
           let hit = page.annotation(at: view.convert(point, to: page)), let id = hit.userName, let parts = marks[id] {
            let union = parts.map { view.convert($0.bounds, from: page) }.reduce(CGRect.null) { $0.union($1) }
            return onEvent(.annotationTapped(id: id, rect: union))
        }
        // Selecting text also ends in a tap-like touch; leave that to the selection.
        guard (view.currentSelection?.string ?? "").isEmpty else { return }
        onEvent(.tap(x: view.bounds.width > 0 ? Double(point.x / view.bounds.width) : 0.5))
    }

    nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                       shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

struct PDFReaderView: UIViewRepresentable {
    let controller: PDFReaderController

    func makeUIView(context: Context) -> UIView { controller.host }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
