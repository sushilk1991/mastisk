import Foundation

/// Changes to a `Book` as pure functions, so the phone's edits are tested without a file.
/// `LibraryWriter` applies them to the book as it is on disk right now.
extension Book {
    /// Moves the reading position. A book not started yet becomes "reading".
    public func recordingPosition(_ locator: Locator, now: Date) -> Book {
        var book = self
        var locator = locator
        locator.fraction = Self.clampedFraction(locator.fraction)
        book.location = locator
        book.progress = locator.fraction
        book.lastOpenedAt = now
        if book.status == .toRead { book.status = .reading }
        return book
    }

    /// Opening a book counts as reading it, even before the first page turn.
    public func markingOpened(now: Date) -> Book {
        var book = self
        book.lastOpenedAt = now
        if book.status == .toRead { book.status = .reading }
        return book
    }

    /// `finishedAt` keeps the first time the book was finished and is cleared when it is
    /// put back, as on the Mac.
    public func settingStatus(_ status: ReadingStatus, now: Date) -> Book {
        var book = self
        book.status = status
        book.finishedAt = status == .read ? (finishedAt ?? now) : nil
        return book
    }

    /// 1...5; anything else (0, negative) clears the rating.
    public func settingRating(_ stars: Int?) -> Book {
        var book = self
        book.rating = stars.flatMap { (1...5).contains($0) ? $0 : nil }
        return book
    }

    /// NaN and infinity (a page that is still laying out) become 0; the rest is clamped.
    public static func clampedFraction(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }
}

extension Locator {
    /// Where a PDF is when page `index` (zero-based) of `count` is showing. A one-page
    /// document counts as finished, as on the Mac.
    public static func pdfPage(_ index: Int, of count: Int) -> Locator {
        let page = max(index, 0)
        return Locator(page: page, fraction: count > 1 ? Book.clampedFraction(Double(page) / Double(count - 1)) : 1, label: "p. \(page + 1)")
    }
}
