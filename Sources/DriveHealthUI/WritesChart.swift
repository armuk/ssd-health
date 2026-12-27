import Charts
import DriveHealthCore
import SwiftUI

/// Bars for the amount written in each day or month.
struct WritesChart: View {
    let writes: [DailyWrites]
    let range: HistoryRange
    let now: Date

    @Environment(\.colorScheme) private var scheme
    @State private var pointer: Date?

    private var unit: Calendar.Component { range == .year ? .month : .day }

    /// The year is shown by month, because 365 bars would be too thin to read.
    static func grouped(_ writes: [DailyWrites], by unit: Calendar.Component) -> [DailyWrites] {
        guard unit == .month else { return writes }
        let calendar = Calendar.current
        let months = Dictionary(grouping: writes) {
            calendar.dateInterval(of: .month, for: $0.day)?.start ?? $0.day
        }
        return months.map { DailyWrites(day: $0.key, bytes: $0.value.reduce(0) { $0 + $1.bytes }) }
            .sorted { $0.day < $1.day }
    }

    var body: some View {
        let bars = Self.grouped(writes, by: unit)
        let focus = pointer.flatMap { time in
            bars.last { Calendar.current.isDate($0.day, equalTo: time, toGranularity: unit) }
        }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(unit == .month ? "Data written each month" : "Data written each day").font(.headline)
                Spacer()
                if let bar = focus ?? bars.last {
                    Text(unit == .month
                        ? bar.day.formatted(.dateTime.month(.wide).year())
                        : bar.day.formatted(date: .abbreviated, time: .omitted))
                        .foregroundStyle(.secondary)
                    Text(formatBytes(bar.bytes)).fontWeight(.semibold).monospacedDigit()
                }
            }
            chart(bars, focus: focus).frame(height: 150)
        }
        .panel()
    }

    private func chart(_ bars: [DailyWrites], focus: DailyWrites?) -> some View {
        let calendar = Calendar.current
        let start = calendar.dateInterval(of: unit, for: now.addingTimeInterval(-range.duration))?.start ?? now
        let end = calendar.dateInterval(of: unit, for: now)?.end ?? now
        let peak = bars.map(\.bytes).max() ?? 0
        return Chart(bars, id: \.day) { bar in
            BarMark(
                x: .value("Date", bar.day, unit: unit), y: .value("Written", bar.bytes),
                width: range == .month ? .ratio(0.7) : .fixed(24))
                .foregroundStyle(ChartSeries.Role.first.color(scheme))
                .opacity(focus == nil || focus == bar ? 1 : 0.5)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
        }
        .chartXScale(domain: start...end)
        .chartYScale(domain: 0...max(peak * 1.1, 1e9))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                AxisTick()
                AxisValueLabel(format: unit == .month
                    ? .dateTime.month(.abbreviated) : .dateTime.day().month(.abbreviated))
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { mark in
                AxisGridLine()
                AxisValueLabel { mark.as(Double.self).map { Text(formatBytes($0)) } }
            }
        }
        .trackingPointer($pointer)
    }
}
