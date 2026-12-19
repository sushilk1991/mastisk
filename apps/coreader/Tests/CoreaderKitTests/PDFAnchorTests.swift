import CoreText
import Foundation
import PDFKit
import Testing
@testable import CoreaderKit

/// A PDF with real text, made in the test: nothing from the user's library.
private func makePDF(lines: [String], originY: CGFloat, to url: URL) {
    var box = CGRect(x: 0, y: 0, width: 400, height: 600)
    let context = CGContext(url as CFURL, mediaBox: &box, nil)!
    context.beginPDFPage(nil)
    for (i, line) in lines.enumerated() {
        let attributed = NSAttributedString(string: line, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 14, nil)])
        context.textPosition = CGPoint(x: 40, y: originY - CGFloat(i) * 22)
        CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
    }
    context.endPDFPage()
    context.closePDF()
}

@Suite struct PDFAnchorTests {
    let lib = TestLibrary()
    var writer: LibraryWriter { LibraryWriter(library: lib.store) }
    let dir = TempDirectory()
    let lines = ["The quick brown fox jumps over", "the lazy dog while the sun sets", "behind the quiet hills of home"]

    @Test func aHighlightSurvivesTheNotesFileAndComesBackOnTheSameLines() async throws {
        let url = dir.url.appendingPathComponent("a.pdf")
        makePDF(lines: lines, originY: 500, to: url)
        let document = try #require(PDFDocument(url: url))
        let page = try #require(document.page(at: 0))
        let selection = try #require(page.selection(for: NSRange(location: 4, length: 40)))
        let draft = try #require(PDFAnchor.draft(from: selection, in: document))
        #expect(draft.pageIndex == 0 && draft.rects.count >= 1 && draft.text.hasPrefix("quick brown fox"))

        let entry = try lib.add("Paper")
        let made = try await writer.highlight(SelectionDraft(text: draft.text, locator: PDFAnchor.locator(for: draft, pageCount: 1)), color: .pink, in: entry)
        let loaded = try #require(try await writer.annotations(of: entry).first { $0.id == made.id })
        #expect(loaded.locator.page == 0 && loaded.quote == draft.text && loaded.color == .pink)
        let back = PDFAnchor.rects(for: loaded, in: document)
        #expect(back.count == draft.rects.count)
        for (a, b) in zip(back, draft.rects) { #expect(abs(a.minY - b.minY) < 0.01 && abs(a.width - b.width) < 0.01) }
    }

    @Test func whenTheTextMovedTheQuoteIsFoundAgain() async throws {
        let original = dir.url.appendingPathComponent("o.pdf"), moved = dir.url.appendingPathComponent("m.pdf")
        makePDF(lines: lines, originY: 500, to: original)
        makePDF(lines: lines, originY: 300, to: moved)
        let first = try #require(PDFDocument(url: original))
        let selection = try #require(first.page(at: 0)?.selection(for: NSRange(location: 33, length: 24)))
        let draft = try #require(PDFAnchor.draft(from: selection, in: first))
        let annotation = Annotation(kind: .highlight, quote: draft.text, locator: PDFAnchor.locator(for: draft, pageCount: 1))

        let second = try #require(PDFDocument(url: moved))
        let found = PDFAnchor.rects(for: annotation, in: second)
        let oldTop = try #require(draft.rects.first).maxY
        #expect(!found.isEmpty)
        #expect(try #require(found.first).maxY < oldTop - 100, "the highlight followed the text down the page, not the old rectangle")
        let under = try #require(second.page(at: 0)?.selection(for: found.reduce(found[0]) { $0.union($1) })?.string)
        #expect(PDFAnchor.collapse(under).contains(PDFAnchor.collapse(draft.text).prefix(10)))
    }

    @Test func epubHighlightKeepsItsCFIThroughTheNotesFile() async throws {
        let entry = try lib.add("Book")
        let cfi = "epubcfi(/6/10!/4/2,/52,/82)"
        let made = try await writer.highlight(SelectionDraft(text: "a passage", locator: Locator(cfi: cfi, fraction: 0.3), chapter: "One"), color: .blue, note: "why", in: entry)
        let loaded = try #require(try await writer.annotations(of: entry).first)
        #expect(loaded.id == made.id && loaded.locator.cfi == cfi && loaded.note == "why" && loaded.color == .blue)
        // Highlighting the same passage again recolours it: no second mark stacks on it.
        _ = try await writer.highlight(SelectionDraft(text: "a passage", locator: Locator(cfi: cfi, fraction: 0.3)), color: .green, in: entry)
        let again = try await writer.annotations(of: entry)
        #expect(again.count == 1 && again[0].color == .green && again[0].note == "why")
    }
}
