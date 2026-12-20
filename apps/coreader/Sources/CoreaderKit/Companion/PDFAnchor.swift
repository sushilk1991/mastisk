import CoreGraphics
import Foundation
import PDFKit

/// How a highlight in a PDF is pinned to the page, and found again.
///
/// The record in `notes.md` is the page index, the quote and the line rectangles. The
/// rectangles draw instantly; the quote is what makes the highlight survive a file whose
/// layout moved (a re-exported PDF, another crop box): when the text under the saved
/// rectangles is no longer the quote, the quote is searched for on the same page.
public enum PDFAnchor {
    /// A selection as the record wants it: the page it starts on, its lines on that page
    /// and the text of exactly those lines (a selection that runs onto the next page is
    /// cut at the page break, so quote and rectangles agree).
    public struct Draft: Sendable {
        public var pageIndex: Int
        public var text: String
        public var rects: [CGRect]
    }

    public static func draft(from selection: PDFSelection, in document: PDFDocument) -> Draft? {
        guard let page = selection.pages.first else { return nil }
        var rects: [CGRect] = []
        var parts: [String] = []
        for line in selection.selectionsByLine() where line.pages.first == page {
            let bounds = line.bounds(for: page)
            guard bounds.width > 0.5, bounds.height > 0.5, let text = line.string else { continue }
            rects.append(bounds)
            parts.append(text)
        }
        let text = collapse(parts.joined(separator: " "))
        guard !text.isEmpty, !rects.isEmpty else { return nil }
        return Draft(pageIndex: document.index(for: page), text: text, rects: rects)
    }

    public static func locator(for draft: Draft, pageCount: Int) -> Locator {
        var locator = Locator.pdfPage(draft.pageIndex, of: pageCount)
        locator.rects = draft.rects.map { [$0.minX, $0.minY, $0.width, $0.height].map(Double.init) }
        return locator
    }

    /// Where to draw `annotation` on its page: the saved rectangles while they still sit
    /// on the quote, else wherever the quote is on that page now, else the saved ones.
    public static func rects(for annotation: Annotation, in document: PDFDocument) -> [CGRect] {
        guard let index = annotation.locator.page, let page = document.page(at: index) else { return [] }
        let saved = (annotation.locator.rects ?? []).filter { $0.count == 4 }
            .map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
        let quote = collapse(annotation.quote)
        guard !quote.isEmpty else { return saved }
        if let union = saved.first.map({ saved.dropFirst().reduce($0) { $0.union($1) } }),
           let under = page.selection(for: union)?.string, collapse(under).contains(quote.prefix(24)) {
            return saved
        }
        return find(quote, on: page) ?? saved
    }

    /// The line rectangles of `quote` on `page`, tolerant of line breaks and hyphen-free
    /// whitespace differences between how it was saved and how the page reads now.
    public static func find(_ quote: String, on page: PDFPage) -> [CGRect]? {
        guard let text = page.string, !text.isEmpty else { return nil }
        let words = quote.split(whereSeparator: \.isWhitespace).prefix(60).map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !words.isEmpty,
              let regex = try? NSRegularExpression(pattern: words.joined(separator: "\\s+"), options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let selection = page.selection(for: match.range) else { return nil }
        let rects = selection.selectionsByLine().filter { $0.pages.first == page }.map { $0.bounds(for: page) }
            .filter { $0.width > 0.5 && $0.height > 0.5 }
        return rects.isEmpty ? nil : rects
    }

    static func collapse(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
