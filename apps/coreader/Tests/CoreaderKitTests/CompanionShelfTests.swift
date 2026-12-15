import Foundation
import Testing
@testable import CoreaderKit

@Suite struct CompanionShelfTests {
    func entry(_ title: String, authors: [String] = [], status: ReadingStatus = .toRead, progress: Double = 0,
               opened: String? = nil, added: String = "2026-01-01T00:00:00Z", tags: [String] = []) -> BookEntry {
        var book = Book(title: title, authors: authors, format: .epub, status: status, progress: progress,
                        addedAt: date(added), tags: tags, fileName: "\(title).epub")
        book.lastOpenedAt = opened.map(date)
        return BookEntry(book: book, folder: URL(fileURLWithPath: "/lib/Books/\(title)"))
    }

    var books: [BookEntry] {
        [entry("Dune", authors: ["Frank Herbert"], status: .reading, progress: 0.4, opened: "2026-12-10T00:00:00Z"),
         entry("Émile", authors: ["Rousseau"], status: .read, progress: 1, opened: "2026-11-01T00:00:00Z", tags: ["education"]),
         entry("Emma", authors: ["Jane Austen"], status: .toRead, added: "2026-12-01T00:00:00Z"),
         entry("A Paper", status: .reading, progress: 0.1, opened: "2026-12-14T00:00:00Z")]
    }

    @Test func tabsFilterByStatus() {
        #expect(ShelfFilter(tab: .reading).apply(to: books).map(\.book.title) == ["A Paper", "Dune"])
        #expect(ShelfFilter(tab: .read).apply(to: books).map(\.book.title) == ["Émile"])
        #expect(ShelfFilter(tab: .all).apply(to: books).count == 4)
    }

    @Test func searchIgnoresCaseAndAccentsAndMatchesAuthorsAndTags() {
        #expect(ShelfFilter(query: "emile").apply(to: books).map(\.book.title) == ["Émile"])
        #expect(ShelfFilter(query: "AUSTEN").apply(to: books).map(\.book.title) == ["Emma"])
        #expect(ShelfFilter(query: "education rousseau").apply(to: books).map(\.book.title) == ["Émile"])
        #expect(ShelfFilter(query: "zzz").apply(to: books).isEmpty)
    }

    @Test func titleProgressAndAddedOrders() {
        #expect(ShelfFilter(sort: .title).apply(to: books).map(\.book.title) == ["A Paper", "Dune", "Émile", "Emma"])
        #expect(ShelfFilter(sort: .progress).apply(to: books).map(\.book.title) == ["Émile", "Dune", "A Paper", "Emma"])
        // Three books share the added date; ties fall back to the title.
        #expect(ShelfFilter(sort: .added).apply(to: books).map(\.book.title) == ["Emma", "A Paper", "Dune", "Émile"])
    }

    @Test func recentOrdersByLastOpenedFallingBackToAdded() {
        // Emma was never opened: its added date (Dec 1) places it after Dune (opened Dec 10)
        // and before Émile (opened Nov 1).
        #expect(ShelfFilter(sort: .recent).apply(to: books).map(\.book.title) == ["A Paper", "Dune", "Emma", "Émile"])
    }

    @Test func filteringFlag() {
        #expect(!ShelfFilter().isFiltering && ShelfFilter(tab: .read).isFiltering && ShelfFilter(query: " x ").isFiltering && !ShelfFilter(query: "  ").isFiltering)
    }

    @Test func progressLines() {
        var b = Book(title: "T", format: .epub, fileName: "t.epub")
        #expect(ProgressText.line(for: b) == "Not started")
        b.progress = 0.426
        b.status = .reading
        #expect(ProgressText.line(for: b) == "43%")
        b.format = .pdf
        b.pageCount = 310
        b.location = Locator.pdfPage(129, of: 310)
        #expect(ProgressText.line(for: b) == "p. 130 of 310 · 43%")
        b.status = .read
        #expect(ProgressText.line(for: b) == "Finished")
        #expect(ProgressText.percent(.nan) == 0 && ProgressText.percent(3) == 100)
    }
}

@Suite struct CompanionCoverHueTests {
    @Test func hueIsFixedForAnId() {
        // Pinned values: a change here would recolour every book on every phone.
        #expect(CoverHue.value(for: "a") == 196.0 / 360)
        #expect(CoverHue.value(for: "a") == CoverHue.value(for: String("a")))
        #expect(CoverHue.value(for: "book-1") != CoverHue.value(for: "book-2"))
        let hue = CoverHue.value(for: "")
        #expect(hue >= 0 && hue < 1)
    }
}
