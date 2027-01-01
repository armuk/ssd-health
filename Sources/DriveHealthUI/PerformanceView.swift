import DriveHealthCore
import SwiftUI

/// Live speed over the last five minutes.
struct PerformanceView: View {
    let points: [ActivityPoint]
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            chart("Transfer speed", read: { $0.bytesRead }, write: { $0.bytesWritten }, minimum: 1e6, formatRate)
            chart("Operations per second", read: { $0.reads }, write: { $0.writes }, minimum: 10) {
                Int($0.rounded()).formatted()
            }
            // Nothing is drawn while the drive is idle, because there is no response to time.
            chart("Average response time", read: { $0.readTime }, write: { $0.writeTime }, minimum: 1e-4) {
                "\(($0 * 1000).formatted(.number.precision(.fractionLength(2)))) ms"
            }
            chart("Operations in progress", read: { $0.readQueue }, write: { $0.writeQueue }, minimum: 1) {
                $0.formatted(.number.precision(.fractionLength(1)))
            }
            Text("The last five minutes, while this window is open.").foregroundStyle(.secondary)
        }
        .detailLayout()
    }

    private func chart(
        _ title: String, read: (IORate) -> Double?, write: (IORate) -> Double?,
        minimum: Double, _ format: @escaping (Double) -> String
    ) -> some View {
        func line(_ value: (IORate) -> Double?) -> [ChartSeries.Point] {
            points.compactMap { point in value(point.rate).map { .init(time: point.time, value: $0) } }
        }
        let reads = line(read), writes = line(write)
        let peak = (reads + writes).map(\.value).max() ?? 0
        return TimeChart(
            title: title,
            series: [
                ChartSeries("Read", .first, points: reads), ChartSeries("Write", .second, points: writes),
            ],
            times: now.addingTimeInterval(-DriveStore.activityWindow)...now,
            values: 0...max(peak * 1.1, minimum), gap: 10, format: format)
            .panel()
    }
}
