import Foundation
import Testing
@testable import CoreaderKit

private func book(
    _ title: String = "Dune", status: ReadingStatus = .reading, rating: Int? = nil, progress: Double = 0.1,
    opened: String? = nil, seconds: Double = 0, tags: [String] = [], location: Locator? = nil
) -> Book {
    Book(
        id: "id-1", title: title, format: .epub, status: status, rating: rating, progress: progress, location: location,
        addedAt: date("2026-01-01T00:00:00Z"), lastOpenedAt: opened.map(date), tags: tags, fileName: "dune.epub",
        secondsRead: seconds, contentHash: "abc")
}

@Suite struct BookMergeTests {
    @Test func theMoreRecentlyOpenedSideDecidesWhereTheReaderIs() {
        let mac = book(status: .reading, progress: 0.3, opened: "2026-11-02T00:00:00Z", location: Locator(cfi: "epubcfi(/6/2)", fraction: 0.3))
        let phone = book(status: .read, progress: 1, opened: "2026-11-05T00:00:00Z", location: Locator(cfi: "epubcfi(/6/20)", fraction: 1))
        for (c, o) in [(mac, phone), (phone, mac)] {
            let merged = BookMerge.merge(current: c, other: o)
            #expect(merged.status == .read)
            #expect(merged.progress == 1)
            #expect(merged.location?.cfi == "epubcfi(/6/20)")
            #expect(merged.lastOpenedAt == date("2026-11-05T00:00:00Z"))
        }
    }

    @Test func whenNeitherWasOpenedMoreRecentlyTheSideFurtherAlongWins() {
        // One device marked it read without opening it; the other only rated it.
        var finished = book(status: .read, progress: 0)
        finished.finishedAt = date("2026-12-14T10:00:00Z")
        let rated = book(status: .toRead, rating: 4, progress: 0)
        for (c, o) in [(finished, rated), (rated, finished)] {
            let merged = BookMerge.merge(current: c, other: o)
            #expect(merged.status == .read)
            #expect(merged.finishedAt == date("2026-12-14T10:00:00Z"))
            #expect(merged.rating == 4)
        }
    }

    @Test func readingTimeIsTheLargerAndTagsAreAUnion() {
        let mac = book(opened: "2026-11-05T00:00:00Z", seconds: 900, tags: ["sf", "classic"])
        let phone = book(opened: "2026-11-02T00:00:00Z", seconds: 1_200, tags: ["sf", "desert"])
        let merged = BookMerge.merge(current: mac, other: phone)
        #expect(merged.secondsRead == 1_200)
        #expect(Set(merged.tags) == ["sf", "classic", "desert"])
        #expect(Set(BookMerge.merge(current: phone, other: mac).tags) == Set(merged.tags))
    }

    @Test func ratingComesFromTheNewerSideUnlessItHasNone() {
        let rated = book(rating: 4, opened: "2026-11-01T00:00:00Z")
        let newerRated = book(rating: 2, opened: "2026-11-05T00:00:00Z")
        let newerUnrated = book(rating: nil, opened: "2026-11-05T00:00:00Z")
        #expect(BookMerge.merge(current: rated, other: newerRated).rating == 2)
        #expect(BookMerge.merge(current: newerRated, other: rated).rating == 2)
        #expect(BookMerge.merge(current: rated, other: newerUnrated).rating == 4)
    }

    @Test func identityIsNeverLostAndDescriptionsFillGaps() {
        var older = book(opened: "2026-11-01T00:00:00Z")
        older.summary = "A desert planet."
        older.contentHash = nil
        var newer = book(opened: "2026-11-05T00:00:00Z")
        newer.summary = nil
        let merged = BookMerge.merge(current: newer, other: older)
        #expect(merged.id == "id-1")
        #expect(merged.fileName == "dune.epub")
        #expect(merged.contentHash == "abc")
        #expect(merged.summary == "A desert planet.")
    }

    @Test func mergingIsIdempotentAndIgnoresWhichSideIsCurrent() {
        let mac = book(status: .reading, rating: 3, opened: "2026-11-05T00:00:00Z", seconds: 900, tags: ["a"])
        let phone = book(status: .read, rating: nil, opened: "2026-11-05T00:00:00Z", seconds: 1_200, tags: ["b"])   // same instant
        let one = BookMerge.merge(current: mac, other: phone)
        let two = BookMerge.merge(current: phone, other: mac)
        #expect(one.status == two.status && one.progress == two.progress && one.rating == two.rating)
        #expect(Set(one.tags) == Set(two.tags))
        for side in [mac, phone] {
            #expect(BookMerge.merge(current: one, other: side) == one)
            #expect(BookMerge.merge(current: side, other: one) == one)
        }
    }
}

@Suite struct ReadingLogAndReviewMergeTests {
    @Test func readingLogTakesTheLargerSecondsAndTheUnionOfBooksPerDay() {
        let mac = ReadingLog(days: [
            "2026-11-01": .init(seconds: 600, books: ["a"]),
            "2026-11-02": .init(seconds: 300, books: ["a", "b"]),
        ])
        let phone = ReadingLog(days: [
            "2026-11-02": .init(seconds: 900, books: ["c", "a"]),
            "2026-11-03": .init(seconds: 60, books: ["c"]),
        ])
        let merged = ReadingLogMerge.merge(current: mac, other: phone)
        #expect(merged.days["2026-11-01"] == .init(seconds: 600, books: ["a"]))
        #expect(merged.days["2026-11-02"]?.seconds == 900)
        #expect(Set(merged.days["2026-11-02"]?.books ?? []) == ["a", "b", "c"])
        #expect(merged.days["2026-11-03"] == .init(seconds: 60, books: ["c"]))
        #expect(ReadingLogMerge.merge(current: merged, other: phone) == merged)
        #expect(ReadingLogMerge.merge(current: merged, other: mac) == merged)
        #expect(ReadingLogMerge.merge(current: phone, other: merged) == merged)
        #expect(ReadingLogMerge.merge(current: phone, other: mac).days.mapValues { Set($0.books) } == merged.days.mapValues { Set($0.books) })
    }

    @Test func reviewStateTakesEachCardFromTheLaterReview() {
        func item(_ lastReviewed: String?, reviews: Int, interval: Double, due: String) -> ReviewState.Item {
            .init(interval: interval, ease: 2.5, due: date(due), reviews: reviews, lastReviewed: lastReviewed.map(date))
        }
        let mac = ReviewState(items: [
            "a": item("2026-11-02T09:00:00Z", reviews: 2, interval: 3, due: "2026-11-05T00:00:00Z"),
            "b": item("2026-11-02T09:00:00Z", reviews: 1, interval: 1, due: "2026-11-03T00:00:00Z"),
        ])
        let phone = ReviewState(items: [
            "a": item("2026-11-04T09:00:00Z", reviews: 3, interval: 7, due: "2026-11-11T00:00:00Z"),
            "c": item("2026-11-04T09:00:00Z", reviews: 1, interval: 1, due: "2026-11-05T00:00:00Z"),
        ])
        for (c, o) in [(mac, phone), (phone, mac)] {
            let merged = ReviewMerge.merge(current: c, other: o)
            #expect(Set(merged.items.keys) == ["a", "b", "c"])
            #expect(merged.items["a"]?.interval == 7)
            #expect(merged.items["a"]?.reviews == 3)
            #expect(merged.items["b"] == mac.items["b"])
            #expect(ReviewMerge.merge(current: merged, other: mac) == merged)
            #expect(ReviewMerge.merge(current: merged, other: phone) == merged)
        }
    }

    @Test func aReviewedCardBeatsOneThatWasNeverReviewed() {
        let never = ReviewState.Item(due: date("2026-11-01T00:00:00Z"))
        let reviewed = ReviewState.Item(interval: 3, due: date("2026-11-08T00:00:00Z"), reviews: 1, lastReviewed: date("2026-11-05T00:00:00Z"))
        #expect(ReviewMerge.merge(current: ReviewState(items: ["a": never]), other: ReviewState(items: ["a": reviewed])).items["a"] == reviewed)
    }
}
