import DriveHealthCore
import SwiftUI
import UniformTypeIdentifiers

enum HistoryRange: String, CaseIterable {
    case day = "Day", week = "Week", month = "Month", year = "Year"

    var duration: TimeInterval {
        switch self {
        case .day: 86_400
        case .week: 7 * 86_400
        case .month: 30 * 86_400
        case .year: 365 * 86_400
        }
    }

    /// How many seconds each point on a chart covers.
    var bucket: Int {
        switch self {
        case .day: 300
        case .week: 1_800
        case .month: 7_200
        case .year: 86_400
        }
    }
}

/// The free space of one group of volumes over time.
struct SpaceHistory: Identifiable {
    let pool: SpacePool
    let points: [SpacePoint]
    var id: String { pool.id }
}

/// Loads the history of a drive and keeps it up to date.
struct HistoryTab: View {
    let store: DriveStore
    let drive: DriveSnapshot
    @State private var range = HistoryRange.day
    @State private var points: [HistoryPoint]?
    @State private var writes: [DailyWrites] = []
    @State private var spaces: [SpaceHistory] = []
    @State private var slowdowns: [HeatSlowdown] = []
    @State private var export: CSVFile?
    @State private var exportName = ""
    @State private var isExporting = false
    @State private var exportProblem: String?

    private struct Query: Hashable {
        let drive: String?
        let range: HistoryRange
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("Range", selection: $range) {
                    ForEach(HistoryRange.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                Spacer()
                Menu("Export", systemImage: "square.and.arrow.up") {
                    ForEach(HistoryExport.allCases, id: \.self) { choice in
                        Button(choice.title) { Task { await prepareExport(choice) } }
                    }
                }
                .fixedSize()
                .disabled(drive.permanentID == nil)
            }
            .padding([.top, .horizontal], 20)
            if let exportProblem {
                Label(exportProblem, systemImage: "exclamationmark.triangle").padding([.top, .horizontal], 20)
            }
            if let problem = store.historyProblem {
                Label(problem, systemImage: "exclamationmark.triangle").padding([.top, .horizontal], 20)
            }
            if let points {
                HistoryView(
                    points: points, writes: writes, spaces: spaces, slowdowns: slowdowns, range: range, now: .now)
            }
        }
        .task(id: Query(drive: drive.permanentID, range: range)) {
            while !Task.isCancelled {
                writes = await store.writes(for: drive, range: range)
                spaces = await store.space(for: drive, range: range)
                slowdowns = await store.slowdowns(for: drive, range: range)
                points = await store.points(for: drive, range: range)
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .fileExporter(
            isPresented: $isExporting, document: export, contentType: .commaSeparatedText,
            defaultFilename: exportName
        ) { result in
            if case .failure(let error) = result { report(error) }
            export = nil
        }
    }

    private func prepareExport(_ choice: HistoryExport) async {
        do {
            guard let text = try await store.csv(for: drive, choice) else { return }
            exportName = "\(drive.model) \(choice.fileSuffix)".fileNameSafe
            exportProblem = nil
            export = CSVFile(text: text)
            isExporting = true
        } catch {
            report(error)
        }
    }

    private func report(_ error: Error) {
        exportProblem = "The history could not be exported: \(error.localizedDescription)"
    }
}

private extension HistoryExport {
    var title: String {
        switch self {
        case .readings: "Recent Readings…"
        case .daily: "Daily Summaries…"
        case .events: "Events…"
        }
    }

    var fileSuffix: String {
        switch self {
        case .readings: "readings"
        case .daily: "daily history"
        case .events: "events"
        }
    }
}

struct CSVFile: FileDocument {
    static let readableContentTypes = [UTType.commaSeparatedText]
    let text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        // The mark at the start tells Excel that the file is UTF-8, which the ° sign needs.
        FileWrapper(regularFileWithContents: Data("\u{FEFF}\(text)".utf8))
    }
}

struct HistoryView: View {
    let points: [HistoryPoint]
    var writes: [DailyWrites] = []
    var spaces: [SpaceHistory] = []
    var slowdowns: [HeatSlowdown] = []
    let range: HistoryRange
    let now: Date
    @AppStorage(TemperatureUnit.key) private var unit = TemperatureUnit.celsius
    @State private var pointer: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if points.isEmpty {
                ContentUnavailableView(
                    "No history yet", systemImage: "chart.xyaxis.line",
                    description: Text("A reading is saved every minute while SSD Health is running."))
            } else {
                heatAndSpeed
                chart("Life remaining", 0...100, [series("Life remaining") { $0.lifeRemainingPercent }]) {
                    "\(Int($0.rounded()))%"
                }
                .panel()
                written.panel()
                if range != .day, !writes.isEmpty { WritesChart(writes: writes, range: range, now: now) }
                ForEach(spaces) { space($0).panel() }
            }
        }
        .detailLayout()
    }

    /// One above the other on the same timeline, so that a drop in speed can be matched with heat.
    private var heatAndSpeed: some View {
        VStack(alignment: .leading, spacing: 18) {
            temperature
            speed
            if !slowdowns.isEmpty { Text(slowdownText).foregroundStyle(.secondary) }
        }
        .panel()
    }

    private var slowdownText: String {
        if slowdowns.allSatisfy(\.isCertain) { return "Red lines show when the drive slowed down because of heat." }
        return slowdowns.contains(where: \.isCertain)
            ? "Red lines show when the drive slowed down, or may have slowed down, because of heat. "
                + "Logs tells them apart."
            : "Red lines show when the drive may have slowed down because of heat."
    }

    private func space(_ space: SpaceHistory) -> some View {
        let line = ChartSeries("Free", points: space.points.map { .init(time: $0.time, value: $0.freeBytes) })
        let start = min(now.addingTimeInterval(-range.duration), space.points[0].time)
        return TimeChart(
            title: "Free space on \(space.pool.name)", series: [line], times: start...now,
            values: 0...Double(max(space.pool.totalBytes, 1)),
            // Free space is saved once an hour.
            gap: Double(max(range.bucket, 3600)) * 2.5, format: formatBytes)
    }

    private var temperature: some View {
        let line = series("Temperature") { unit.convert($0.averageCelsius) }
        // A day is drawn finely enough for the average to show every peak.
        guard range != .day else {
            return chart("Temperature", padded([line], by: 5), [line], isShared: true, unit.label)
        }
        let average = ChartSeries("Average", points: line.points)
        let highest = series("Highest", .second) { unit.convert($0.highestCelsius) }
        return chart("Temperature", padded([average, highest], by: 5), [average, highest], isShared: true, unit.label)
    }

    private var written: some View {
        let line = series("Total data written") { $0.bytesWritten }
        return chart("Total data written", padded([line], by: 1e9), [line], formatBytes)
    }

    private var speed: some View {
        let read = series("Read") { $0.readBytesPerSecond }
        let write = series("Write", .second) { $0.writtenBytesPerSecond }
        let peak = (read.points + write.points).map(\.value).max() ?? 0
        return chart("Average transfer speed", 0...max(peak * 1.1, 1e6), [read, write], isShared: true, formatRate)
    }

    private func series(
        _ name: String, _ role: ChartSeries.Role = .first, _ value: (HistoryPoint) -> Double?
    ) -> ChartSeries {
        ChartSeries(name, role, points: points.compactMap { point in
            value(point).map { .init(time: point.time, value: $0) }
        })
    }

    /// The range of a line with some room around it, so that a flat line sits in the middle.
    private func padded(_ lines: [ChartSeries], by margin: Double) -> ClosedRange<Double> {
        let values = lines.flatMap(\.points).map(\.value)
        let low = values.min() ?? 0, high = values.max() ?? 0
        let room = max(margin, (high - low) * 0.1)
        return max(0, low - room)...(high + room)
    }

    private func chart(
        _ title: String, _ values: ClosedRange<Double>, _ series: [ChartSeries],
        isShared: Bool = false, _ format: @escaping (Double) -> String
    ) -> TimeChart {
        // The first bucket can begin before the range does.
        let start = min(now.addingTimeInterval(-range.duration), points[0].time)
        return TimeChart(
            title: title, series: series, times: start...now, values: values,
            gap: Double(range.bucket) * 2.5, format: format,
            marks: isShared ? slowdowns.map(\.time).filter { $0 >= start && $0 <= now } : [],
            sharedPointer: isShared ? $pointer : nil)
    }
}
