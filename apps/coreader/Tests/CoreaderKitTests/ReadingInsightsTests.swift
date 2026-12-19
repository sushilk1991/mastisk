import Foundation
import Testing
@testable import CoreaderKit

@Suite struct ReadingInsightsTests {
    /// Weeks start on Monday; "now" is Saturday 2026-12-19.
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }
    private var now: Date { date("2026-12-19T12:00:00Z") }

    private func log(_ minutes: [String: Double]) -> ReadingLog {
        ReadingLog(days: minutes.mapValues { ReadingLog.Day(seconds: $0 * 60, books: ["b"]) }, calendar: calendar)
    }

    @Test func minutesAreGroupedPerDayAndPerWeek() {
        let insights = ReadingInsights.make(
            log: log(["2026-12-19": 30, "2026-12-18": 20, "2026-12-14": 10, "2026-12-13": 40, "2026-09-01": 99]),
            books: [], highlightDates: [], now: now, calendar: calendar)
        #expect(insights.dailyMinutes.count == 30 && insights.dailyMinutes.last?.value == 30)
        #expect(insights.weeklyMinutes.count == 12 && insights.weeklyMinutes.last?.value == 60, "Mon 14th to Sat 19th")
        #expect(insights.weeklyMinutes[10].value == 40, "Sunday the 13th belongs to the week before")
        #expect(insights.minutesThisWeek == 60 && insights.minutesLast30Days == 100 && insights.activeDays == 4)
        #expect(insights.weeklyMinutes.last?.date == date("2026-12-14T00:00:00Z"))
    }

    @Test func streaksCountDaysOfAtLeastFiveMinutes() {
        let insights = ReadingInsights.make(
            log: log(["2026-12-19": 6, "2026-12-18": 5, "2026-12-17": 4, "2026-12-10": 30, "2026-12-09": 30, "2026-12-08": 30, "2026-12-07": 30]),
            books: [], highlightDates: [], now: now, calendar: calendar)
        #expect(insights.streak == 2, "the 17th had only four minutes")
        #expect(insights.longestStreak == 4)
    }

    @Test func booksAndHighlightsAreCounted() {
        func book(_ id: String, finished: String?) -> Book {
            var book = Book(id: id, title: id, format: .epub, fileName: "\(id).epub")
            book.finishedAt = finished.map { date($0) }
            return book
        }
        let insights = ReadingInsights.make(
            log: log([:]),
            books: [book("a", finished: "2026-03-01T10:00:00Z"), book("b", finished: "2025-12-30T10:00:00Z"), book("c", finished: nil)],
            highlightDates: [date("2026-12-15T09:00:00Z"), date("2026-12-18T09:00:00Z"), date("2026-12-07T09:00:00Z"), date("2020-01-01T00:00:00Z")],
            now: now, calendar: calendar)
        #expect(insights.booksFinished == 2 && insights.booksFinishedThisYear == 1)
        #expect(insights.highlightsTotal == 4)
        #expect(insights.weeklyHighlights.suffix(2).map(\.value) == [1, 2])
        #expect(insights.streak == 0 && insights.longestStreak == 0)
    }

    @Test func durationsReadNaturally() {
        #expect(ReadingInsights.duration(minutes: 0) == "0m" && ReadingInsights.duration(minutes: 45) == "45m")
        #expect(ReadingInsights.duration(minutes: 60) == "1h" && ReadingInsights.duration(minutes: 200) == "3h 20m")
    }
}
