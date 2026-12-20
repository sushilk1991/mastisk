import Charts
import SwiftUI

/// Bars or a line over days or weeks: reading minutes, notes per day, anything counted by date.
/// Axis labels are the weekday for a week or less of days and chosen by Charts beyond that.
/// Every mark carries its date and value for VoiceOver, which also gets Charts' audio graph.
public struct SeriesChart: View {
    public enum Style: Sendable { case bar, line }

    public struct Point: Identifiable, Hashable, Sendable {
        public var date: Date
        public var value: Double
        public var id: Date { date }
        public init(date: Date, value: Double) {
            self.date = date
            self.value = value
        }
    }

    private let points: [Point]
    private let style: Style
    private let unit: String
    private let granularity: Calendar.Component
    private let height: CGFloat
    private let showsValueAxis: Bool
    @Environment(\.palette) private var palette

    /// `unit` names the value for VoiceOver and the axis ("minutes", "notes"). `granularity`
    /// is what one point covers: `.day` (default) or `.weekOfYear` for weekly totals.
    public init(_ points: [Point], style: Style = .bar, unit: String, granularity: Calendar.Component = .day,
                height: CGFloat = 120, showsValueAxis: Bool = true) {
        self.points = points
        self.style = style
        self.unit = unit
        self.granularity = granularity
        self.height = height
        self.showsValueAxis = showsValueAxis
    }

    public var body: some View {
        Chart(points) { point in
            switch style {
            case .bar:
                BarMark(x: .value("Date", point.date, unit: granularity), y: .value(unit.capitalized, point.value))
                    .foregroundStyle(palette.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    .accessibilityLabel(spoken(point.date))
                    .accessibilityValue("\(Int(point.value)) \(unit)")
            case .line:
                LineMark(x: .value("Date", point.date, unit: granularity), y: .value(unit.capitalized, point.value))
                    .foregroundStyle(palette.accent)
                    .interpolationMethod(.monotone)
                PointMark(x: .value("Date", point.date, unit: granularity), y: .value(unit.capitalized, point.value))
                    .foregroundStyle(palette.accent)
                    .symbolSize(24)
                    .accessibilityLabel(spoken(point.date))
                    .accessibilityValue("\(Int(point.value)) \(unit)")
            }
        }
        .chartXAxis {
            if granularity == .day, points.count <= 7 {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.weekday(.narrow)).foregroundStyle(palette.secondary)
                }
            } else if granularity == .weekOfYear {
                AxisMarks(values: .stride(by: .weekOfYear, count: points.count > 8 ? 4 : 2)) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(palette.secondary)
                }
            } else {
                AxisMarks { _ in AxisValueLabel().foregroundStyle(palette.secondary) }
            }
        }
        .chartYAxis {
            if showsValueAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(palette.rule)
                    AxisValueLabel().foregroundStyle(palette.secondary)
                }
            }
        }
        .frame(height: height)
    }

    /// "Monday 14 December", or "Week of 14 December".
    private func spoken(_ date: Date) -> String {
        granularity == .weekOfYear
            ? "Week of " + date.formatted(.dateTime.day().month(.wide))
            : date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}
