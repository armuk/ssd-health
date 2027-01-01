import Charts
import SwiftUI

struct ChartSeries: Identifiable {
    struct Point {
        let time: Date
        let value: Double
    }

    enum Role {
        case first, second

        func color(_ scheme: ColorScheme) -> Color {
            // Steps chosen to stay distinct for colour-blind readers on each background.
            switch (self, scheme) {
            case (.first, .dark): Color(red: 0x33 / 255, green: 0x8C / 255, blue: 0xED / 255)
            case (.first, _): Color(red: 0x25 / 255, green: 0x7D / 255, blue: 0xE0 / 255)
            case (.second, .dark): Color(red: 0xE7 / 255, green: 0x66 / 255, blue: 0x24 / 255)
            case (.second, _): Color(red: 0xF4 / 255, green: 0x72 / 255, blue: 0x30 / 255)
            }
        }
    }

    let name: String
    let role: Role
    let points: [Point]
    var id: String { name }

    init(_ name: String, _ role: Role = .first, points: [Point]) {
        self.name = name
        self.role = role
        self.points = points
    }

    /// Splits the points wherever nothing was recorded for longer than `gap`.
    func segments(gap: TimeInterval) -> [[Point]] {
        points.reduce(into: []) { result, point in
            if let last = result.last?.last, point.time.timeIntervalSince(last.time) <= gap {
                result[result.count - 1].append(point)
            } else {
                result.append([point])
            }
        }
    }

    func nearest(to time: Date) -> Point? {
        points.min { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }
    }
}

/// A line chart over time. The figures above it show the latest values, or those under the pointer.
struct TimeChart: View {
    let title: String
    let series: [ChartSeries]
    let times: ClosedRange<Date>
    let values: ClosedRange<Double>
    /// The longest time between two points that still belong to one line.
    let gap: TimeInterval
    let format: (Double) -> String
    /// Moments to point out, such as when the drive was slowed by heat.
    var marks: [Date] = []
    /// Lets several charts follow one pointer.
    var sharedPointer: Binding<Date?>?

    @Environment(\.colorScheme) private var scheme
    @State private var ownPointer: Date?

    private var pointer: Binding<Date?> { sharedPointer ?? $ownPointer }

    private var focus: Date? {
        pointer.wrappedValue.flatMap { series.first?.nearest(to: $0)?.time }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(title).font(.headline)
                Spacer()
                if let focus {
                    Text(focus.formatted(date: showsDates ? .abbreviated : .omitted, time: .shortened))
                        .foregroundStyle(.secondary)
                }
                ForEach(series) { readout($0) }
            }
            chart.frame(height: 150)
        }
    }

    private var showsDates: Bool {
        times.upperBound.timeIntervalSince(times.lowerBound) > 6 * 3600
    }

    @ViewBuilder
    private func readout(_ series: ChartSeries) -> some View {
        if let point = focus.flatMap(series.nearest) ?? series.points.last {
            HStack(spacing: 5) {
                if self.series.count > 1 {
                    Capsule().fill(series.role.color(scheme)).frame(width: 12, height: 3)
                    Text(series.name).foregroundStyle(.secondary)
                }
                Text(format(point.value)).fontWeight(.semibold).monospacedDigit()
            }
        }
    }

    private var chart: some View {
        Chart {
            ForEach(marks, id: \.self) { mark in
                RuleMark(x: .value("Time", mark))
                    .foregroundStyle(.red.opacity(0.35)).lineStyle(StrokeStyle(lineWidth: 3))
            }
            ForEach(series) { series in
                ForEach(Array(series.segments(gap: gap).enumerated()), id: \.offset) { index, segment in
                    ForEach(segment, id: \.time) { point in
                        LineMark(
                            x: .value("Time", point.time), y: .value(title, point.value),
                            series: .value("Series", "\(series.name) \(index)"))
                    }
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    // A line needs two points, so a lone reading is drawn as a dot.
                    if segment.count == 1 {
                        PointMark(x: .value("Time", segment[0].time), y: .value(title, segment[0].value))
                            .symbolSize(24)
                    }
                }
                .foregroundStyle(series.role.color(scheme))
            }
            if let focus {
                RuleMark(x: .value("Time", focus))
                    .foregroundStyle(.secondary.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: times)
        .chartYScale(domain: values)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                AxisTick()
                AxisValueLabel(
                    format: times.upperBound.timeIntervalSince(times.lowerBound) > 36 * 3600
                        ? .dateTime.day().month(.abbreviated) : .dateTime.hour().minute())
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { mark in
                AxisGridLine()
                AxisValueLabel {
                    // One width for all, so that charts above each other line up.
                    mark.as(Double.self).map { Text(format($0)).frame(width: 66, alignment: .trailing) }
                }
            }
        }
        .trackingPointer(pointer)
    }
}

extension View {
    /// Keeps `time` at the date under the pointer, or nil when the pointer is elsewhere.
    func trackingPointer(_ time: Binding<Date?>) -> some View {
        chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let location) = phase, let plot = proxy.plotFrame else {
                            time.wrappedValue = nil
                            return
                        }
                        time.wrappedValue = proxy.value(atX: location.x - geometry[plot].origin.x)
                    }
            }
        }
    }
}
