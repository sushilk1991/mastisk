import CoreaderKit
import PDFKit
import SwiftUI
import UIKit

enum PDFReaderEvent {
    case opened(pageCount: Int)
    case openFailed(String)
    case relocated(page: Int, count: Int)
    /// `anchorY` is where the selection sits down the view, 0 (top) to 1 (bottom).
    case selection(SelectionDraft, anchorY: Double)
    case selectionCleared
    /// A tap that was not on a highlight; `x` is 0...1 across the view.
    case tap(x: Double)
    case annotationTapped(id: String)
}

/// PDF reading on PDFKit. Highlights are drawn as annotations in memory only: the PDF
/// file is never modified, the notes file is the record.
@MainActor
final class PDFReaderController: NSObject, UIGestureRecognizerDelegate {
    let view = PDFView()
    var onEvent: (PDFReaderEvent) -> Void = { _ in }

    private var document: PDFDocument?
    private var marks: [String: [PDFAnnotation]] = [:]
    private var selectionTask: Task<Void, Never>?
    /// True from opening until the saved page is restored: PDFKit reports page 0 first, and
    /// saving that would overwrite where the reader was.
    private var restoring = true

    override init() {
        super.init()
        view.autoScales = true
        view.displayMode = .singlePage
        view.displayDirection = .horizontal
        view.usePageViewController(true, withViewOptions: nil)
        view.pageShadowsEnabled = false
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "reader-surface"
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: view)
        center.addObserver(self, selector: #selector(selectionChanged), name: .PDFViewSelectionChanged, object: view)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        view.addGestureRecognizer(tap)
    }

    /// Opens at `page`, or at `fraction` through the document when no page is given.
    func open(file: URL, page: Int?, fraction: Double?, annotations: [Annotation]) {
        guard let document = PDFDocument(url: file) else {
            return onEvent(.openFailed("This PDF could not be opened. It may be damaged or password-protected."))
        }
        self.document = document
        view.document = document
        for annotation in annotations { add(annotation) }
        onEvent(.opened(pageCount: document.pageCount))
        // Layout has to settle before a jump lands on the right page.
        let target = page ?? fraction.map { Int((Double(max(document.pageCount - 1, 0)) * Book.clampedFraction($0)).rounded()) } ?? 0
        DispatchQueue.main.async { [weak self] in
            self?.go(toPage: target)
            self?.restoring = false
            self?.pageChanged()
        }
    }

    var pageIndex: Int {
        guard let document, let page = view.currentPage else { return 0 }
        return document.index(for: page)
    }

    func next() { if view.canGoToNextPage { view.goToNextPage(nil) } }
    func previous() { if view.canGoToPreviousPage { view.goToPreviousPage(nil) } }

    func go(toPage index: Int) {
        guard let document, document.pageCount > 0, let page = document.page(at: min(max(index, 0), document.pageCount - 1)) else { return }
        view.go(to: page)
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

    private func reportSelection() {
        guard let document, let selection = view.currentSelection, let page = selection.pages.first,
              let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return onEvent(.selectionCleared)
        }
        let index = document.index(for: page)
        let rects = selection.selectionsByLine().filter { $0.pages.first == page }.map { $0.bounds(for: page) }
            .filter { $0.width > 0.5 && $0.height > 0.5 }
        var locator = Locator.pdfPage(index, of: document.pageCount)
        locator.rects = rects.map { [$0.minX, $0.minY, $0.width, $0.height].map { Double($0) } }
        let bounds = view.convert(selection.bounds(for: page), from: page)
        let anchorY = view.bounds.height > 0 ? min(max(bounds.midY / view.bounds.height, 0), 1) : 0
        onEvent(.selection(SelectionDraft(text: text, locator: locator), anchorY: Double(anchorY)))
    }

    func clearSelection() { view.clearSelection() }

    // MARK: Highlights

    func add(_ a: Annotation) {
        guard a.kind == .highlight, let index = a.locator.page, let page = document?.page(at: index),
              let rects = a.locator.rects, !rects.isEmpty else { return }
        remove(id: a.id)
        var made: [PDFAnnotation] = []
        for r in rects where r.count == 4 {
            let mark = PDFAnnotation(bounds: CGRect(x: r[0], y: r[1], width: r[2], height: r[3]), forType: .highlight, withProperties: nil)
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
           let hit = page.annotation(at: view.convert(point, to: page)), let id = hit.userName, marks[id] != nil {
            return onEvent(.annotationTapped(id: id))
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

    func makeUIView(context: Context) -> PDFView { controller.view }
    func updateUIView(_ uiView: PDFView, context: Context) {}
}
