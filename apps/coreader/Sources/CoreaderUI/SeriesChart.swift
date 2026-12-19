import Charts
import SwiftUI

/// Bars or a line over days: reading minutes, notes per day, anything counted by date.
/// Axis labels are the weekday for a week or less and chosen by Charts beyond that.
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
    private let height: CGFloat
    private let showsValueAxis: Bool
    @Environment(\.palette) private var palette

    /// `unit` names the value for VoiceOver and the axis ("minutes", "notes").
    public init(_ points: [Point], style: Style = .bar, unit: String, height: CGFloat = 120, showsValueAxis: Bool = true) {
        self.points = points
        self.style = style
        self.unit = unit
        self.height = height
        self.showsValueAxis = showsValueAxis
    }

    public var body: some View {
        Chart(points) { point in
            switch style {
            case .bar:
                BarMark(x: .value("Day", point.date, unit: .day), y: .value(unit.capitalized, point.value))
                    .foregroundStyle(palette.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
            case .line:
                LineMark(x: .value("Day", point.date, unit: .day), y: .value(unit.capitalized, point.value))
                    .foregroundStyle(palette.accent)
                    .interpolationMethod(.monotone)
                PointMark(x: .value("Day", point.date, unit: .day), y: .value(unit.capitalized, point.value))
                    .foregroundStyle(palette.accent)
                    .symbolSize(24)
            }
        }
        .chartXAxis {
            if points.count <= 7 {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.weekday(.narrow)).foregroundStyle(palette.secondary)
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
}
