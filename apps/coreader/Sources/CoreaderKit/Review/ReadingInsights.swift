import Foundation

/// The figures behind the Insights screen, worked out from the reading log, the shelf and
/// the highlights. Pure arithmetic over values it is handed, so a test can fix the clock.
public struct ReadingInsights: Sendable, Equatable {
    public struct Point: Sendable, Equatable, Identifiable {
        /// The day, or the Monday (calendar's first weekday) of the week.
        public var date: Date
        public var value: Double
        public var id: Date { date }
    }

    /// Minutes per day, the last 30 days, oldest first.
    public var dailyMinutes: [Point]
    /// Minutes per week, the last 12 weeks including this one.
    public var weeklyMinutes: [Point]
    /// Highlights and notes made per week, same weeks.
    public var weeklyHighlights: [Point]
    public var streak: Int
    public var longestStreak: Int
    public var minutesThisWeek: Int
    public var minutesLast30Days: Int
    /// Days with any reading in the last 30.
    public var activeDays: Int
    public var booksFinished: Int
    public var booksFinishedThisYear: Int
    public var highlightsTotal: Int

    public static let weeks = 12
    public static let days = 30

    public static func make(log: ReadingLog, books: [Book], highlightDates: [Date], now: Date = Date(), calendar: Calendar = .current) -> ReadingInsights {
        var log = log
        log.calendar = calendar
        let today = calendar.startOfDay(for: now)
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let weekStarts = (0..<weeks).reversed().compactMap { calendar.date(byAdding: .weekOfYear, value: -$0, to: thisWeek) }

        let daily = log.lastDays(days, asOf: now).map { Point(date: $0.day, value: ($0.seconds / 60).rounded()) }

        var minutesByWeek: [Date: Double] = [:]
        for (key, day) in log.days {
            guard let date = parse(key, calendar), let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start else { continue }
            minutesByWeek[start, default: 0] += day.seconds / 60
        }
        var highlightsByWeek: [Date: Double] = [:]
        for date in highlightDates {
            if let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start { highlightsByWeek[start, default: 0] += 1 }
        }

        let finished = books.compactMap(\.finishedAt)
        let year = calendar.component(.year, from: now)
        return ReadingInsights(
            dailyMinutes: daily,
            weeklyMinutes: weekStarts.map { Point(date: $0, value: (minutesByWeek[$0] ?? 0).rounded()) },
            weeklyHighlights: weekStarts.map { Point(date: $0, value: highlightsByWeek[$0] ?? 0) },
            streak: log.streak(asOf: now),
            longestStreak: longestStreak(log, calendar),
            minutesThisWeek: Int((minutesByWeek[thisWeek] ?? 0).rounded()),
            minutesLast30Days: Int(daily.reduce(0) { $0 + $1.value }),
            activeDays: daily.filter { $0.value > 0 }.count,
            booksFinished: finished.count,
            booksFinishedThisYear: finished.filter { calendar.component(.year, from: $0) == year }.count,
            highlightsTotal: highlightDates.count)
    }

    /// "5h 20m", "45m", "0m".
    public static func duration(minutes: Int) -> String {
        let minutes = max(minutes, 0)
        return minutes >= 60 ? (minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m") : "\(minutes)m"
    }

    private static func parse(_ key: String, _ calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// Longest run of consecutive days that each reached the streak threshold.
    private static func longestStreak(_ log: ReadingLog, _ calendar: Calendar) -> Int {
        let days = log.days.filter { $0.value.seconds >= ReadingLog.streakThreshold }.keys
            .compactMap { parse($0, calendar) }.sorted()
        var best = 0, run = 0
        var previous: Date?
        for day in days {
            if let previous, calendar.date(byAdding: .day, value: 1, to: previous) == day { run += 1 } else { run = 1 }
            best = max(best, run)
            previous = day
        }
        return best
    }
}
