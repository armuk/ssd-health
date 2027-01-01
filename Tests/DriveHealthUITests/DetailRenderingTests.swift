import SwiftUI
import XCTest
@testable import DriveHealthCore
@testable import DriveHealthUI

@MainActor
final class DetailRenderingTests: XCTestCase {
    /// Set SCREENSHOT_DIR to keep the images.
    private func render(_ content: some View, _ scheme: ColorScheme, as name: String) throws {
        let view = content
            .frame(width: 780)
            .fixedSize(horizontal: false, vertical: true)
            .background(scheme == .dark ? Color(white: 0.12) : .white)
            .environment(\.colorScheme, scheme)
        let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
        XCTAssertGreaterThan(image.height, 100)
        if let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] {
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            try XCTUnwrap(png).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
    }

    private func example(health: HealthLog?, problem: String? = nil, freeBytes: Int64 = 380_000_000_000) -> DriveSnapshot {
        var identify = [UInt8](repeating: 0, count: 4096)
        identify.replaceSubrange(4..<24, with: Array("EXAMPLE0000000000001".utf8))
        identify.replaceSubrange(24..<64, with: Array("Example SSD 1TB".utf8) + [UInt8](repeating: 32, count: 25))
        identify.replaceSubrange(64..<72, with: Array("1.0     ".utf8))
        identify[82] = 2
        identify[256] = 1 << 4
        identify[266] = UInt8((273 + 90) & 0xFF); identify[267] = 1
        identify[268] = UInt8((273 + 94) & 0xFF); identify[269] = 1
        identify[520] = 1 << 2; identify[322] = 1
        return DriveSnapshot(
            id: 1, model: "Example SSD 1TB", interconnect: health == nil ? "USB" : "PCI-Express",
            isExternal: true, bsdName: "disk4", capacityBytes: 1_000_204_886_016,
            controller: health == nil ? nil : ControllerInfo(identify), health: health,
            healthProblem: problem,
            volumes: [Volume(id: "disk5s1", name: "Projects", fileSystem: "APFS",
                             totalBytes: 1_000_000_000_000, freeBytes: freeBytes, path: "/Volumes/Projects", uuid: "A")],
            currentLink: health == nil ? nil : PCIeLink(generation: 4, lanes: 4),
            maximumLink: health == nil ? nil : PCIeLink(generation: 4, lanes: 4))
    }

    private func log(_ change: (inout [UInt8]) -> Void = { _ in }) throws -> HealthLog {
        var bytes = [UInt8](repeating: 0, count: 512)
        bytes[1] = UInt8((273 + 39) & 0xFF); bytes[2] = 1
        bytes[3] = 100; bytes[4] = 10; bytes[5] = 1
        bytes[50] = 0xA0; bytes[49] = 0x30; bytes[34] = 0x75
        bytes[128] = 0x7D; bytes[129] = 1; bytes[144] = 8
        bytes[200] = UInt8((273 + 52) & 0xFF); bytes[201] = 1
        change(&bytes)
        return try XCTUnwrap(HealthLog(bytes))
    }

    func testHealthyDrive() throws {
        let drive = example(health: try log())
        try render(DriveDetailView(drive: drive), .light, as: "healthy-light")
        try render(DriveDetailView(drive: drive), .dark, as: "healthy-dark")
    }

    func testFailingDrive() throws {
        try render(DriveDetailView(drive: example(health: try log { $0[0] = 1 << 3; $0[5] = 96; $0[160] = 4 })), .light, as: "critical")
    }

    func testDriveWithoutHealthData() throws {
        try render(
            DriveDetailView(drive: example(health: nil, problem: "macOS can't read health data over USB.")), .light, as: "no-data")
    }

    func testPerformance() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let points = (0..<100).map { i -> ActivityPoint in
            let wave: Double = (sin(Double(i) / 9) + 1) / 2
            let rest: Double = 1 - wave
            let rate = IORate(
                bytesRead: wave * 1.8e9, bytesWritten: rest * 9e8,
                reads: wave * 14_000, writes: rest * 7_000,
                readTime: 0.0001 + wave * 0.0003, writeTime: i < 30 ? nil : 0.00005 + rest * 0.0001,
                readQueue: wave * 6, writeQueue: rest * 2)
            return ActivityPoint(time: now.addingTimeInterval(Double(i - 100) * 2), rate: rate)
        }
        try render(PerformanceView(points: points, now: now), .light, as: "performance")
    }

    func testHistory() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // The app was not running for part of the day, which must show as a gap.
        let points = (0..<288).filter { !(100..<150).contains($0) }.map { i -> HistoryPoint in
            let x = Double(i)
            let celsius: Double = 42 + 8 * sin(x / 20)
            let read: Double = 2e7 * (1 + sin(x / 11))
            let written: Double = 1e7 * (1 + cos(x / 15))
            return HistoryPoint(
                time: now.addingTimeInterval((x - 288) * 300), averageCelsius: celsius,
                lifeRemainingPercent: 99, bytesWritten: 22.56e12 + x * 4e8,
                readBytesPerSecond: read, writtenBytesPerSecond: written)
        }
        let slowdowns = [now - 40_000, now - 39_700].map { HeatSlowdown(time: $0, isCertain: true) }
        let space = SpaceHistory(
            pool: SpacePool(id: "A", names: ["Projects"], totalBytes: 1_000_000_000_000, freeBytes: 380_000_000_000),
            points: (0..<24).map { SpacePoint(time: now + Double($0 - 24) * 3600, freeBytes: 4.2e11 - Double($0) * 2e9) })
        try render(
            HistoryView(points: points, spaces: [space], slowdowns: slowdowns, range: .day, now: now),
            .light, as: "history-light")
        try render(HistoryView(points: points, range: .day, now: now), .dark, as: "history-dark")
    }

    func testGapsSplitTheLine() {
        let times = [0.0, 60, 120, 900, 960].map { Date(timeIntervalSince1970: $0) }
        let series = ChartSeries("A", points: times.map { .init(time: $0, value: 1) })
        XCTAssertEqual(series.segments(gap: 150).map(\.count), [3, 2])
        XCTAssertEqual(series.nearest(to: Date(timeIntervalSince1970: 100))?.time, times[2])
    }

    func testEnduranceAndSlowEnclosure() throws {
        let health = try log()
        let endurance = try XCTUnwrap(Endurance(
            model: "Sandisk Optimus GX 7100 1TB", health: health,
            pace: WritePace(days: 21, bytesPerDay: 2.1e11)))
        XCTAssertEqual(endurance.timeLeftText, "About 7.8 years")
        let slow = EnclosureStatus(link: EnclosureLink(name: "Example Enclosure", gigabitsPerSecond: 20), fastest: 40)
        try render(
            DriveDetailView(drive: example(health: health), enclosure: slow, endurance: endurance),
            .light, as: "endurance")
    }

    func testFastestLinkIsRemembered() throws {
        let name = "DetailRenderingTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let links = FastestLinks(defaults: defaults)
        XCTAssertFalse(links.status(of: EnclosureLink(name: "A", gigabitsPerSecond: 40)).isSlow)
        XCTAssertTrue(links.status(of: EnclosureLink(name: "A", gigabitsPerSecond: 20)).isSlow)
        XCTAssertFalse(links.status(of: EnclosureLink(name: "B", gigabitsPerSecond: 20)).isSlow)
    }

    func testWritesCharts() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let today = Calendar.current.startOfDay(for: now)
        let writes = (0..<28).map { i -> DailyWrites in
            let bytes: Double = 2e11 * (1.2 + sin(Double(i)))
            return DailyWrites(day: Calendar.current.date(byAdding: .day, value: i - 27, to: today)!, bytes: bytes)
        }
        try render(WritesChart(writes: writes, range: .month, now: now), .light, as: "writes-month")
        try render(WritesChart(writes: Array(writes.suffix(7)), range: .week, now: now), .dark, as: "writes-week")
        let total = writes.reduce(0) { $0 + $1.bytes }
        let months = WritesChart.grouped(writes, by: .month)
        XCTAssertEqual(months.count, 2)
        XCTAssertEqual(months.reduce(0) { $0 + $1.bytes }, total, accuracy: 1)
    }

    func testLogs() throws {
        let results = [
            SelfTestResult(kind: .extended, outcome: .passed, powerOnHours: 380),
            SelfTestResult(kind: .short, outcome: .stopped, powerOnHours: 214),
        ]
        let logs = DriveLogs(selfTests: SelfTestLog(runningPercent: 40, results: results), errors: [])
        try render(LogsView(logs: logs, supportsSelfTest: true), .light, as: "logs")
    }

    func testFirmwareNotices() throws {
        let drive = example(health: try log())
        let checked = Date(timeIntervalSince1970: 1_800_000_000)
        let update = FirmwareNotice(
            status: .listed(newest: "7619M0WD", .listIsNewer), installed: "7615M0WD", checked: checked)
        XCTAssertTrue(update.isUpdate)
        XCTAssertTrue(update.title.contains("7619M0WD"))
        let unlisted = FirmwareNotice(
            status: .notListed(sibling: .init(
                model: "WD_BLACK SN7100 1TB", newest: "7619M0WD", comparison: .same)),
            installed: "7619M0WD", checked: checked)
        XCTAssertFalse(unlisted.isUpdate)
        XCTAssertFalse(unlisted.title.contains("up to date"))
        try render(DriveDetailView(drive: drive, firmware: update), .light, as: "firmware-update")
        try render(DriveDetailView(drive: drive, firmware: unlisted), .light, as: "firmware-unlisted")
    }

    func testMenuBar() throws {
        let healthy = example(health: try log())
        let failing = example(health: try log { $0[0] = 1 << 3 })
        let unknown = example(health: nil)
        XCTAssertEqual(MenuBarLabel.temperature(of: [unknown, healthy]), 39)
        XCTAssertNil(MenuBarLabel.temperature(of: [unknown]))
        XCTAssertEqual(MenuBarLabel.symbol(for: [unknown, healthy]), "externaldrive")
        XCTAssertEqual(MenuBarLabel.symbol(for: [healthy, failing]), "exclamationmark.triangle.fill")
        XCTAssertEqual(MenuBarLabel.symbol(for: [healthy], hasStopped: true), "exclamationmark.triangle.fill")
    }

    func testStoppedReadingsAreNoticed() throws {
        let start = SuspendingClock.now
        let healthy = example(health: try log()), silent = example(health: nil)
        var watch = ReadingWatch(now: start)
        watch.read([healthy], at: start)
        XCTAssertNil(watch.problem(at: start + .seconds(599)))
        XCTAssertEqual(watch.problem(at: start + .seconds(600)), "Drives haven't been read for over 10 minutes")
        watch.read([silent], at: start + .seconds(600))
        XCTAssertEqual(
            watch.problem(at: start + .seconds(600)), "Example SSD 1TB hasn't given a reading for over 10 minutes")
        watch.read([], at: start + .seconds(660))
        XCTAssertNil(watch.problem(at: start + .seconds(660)))
        // A drive that never gave a reading isn't a fault.
        var other = ReadingWatch(now: start)
        other.read([silent], at: start + .seconds(900))
        XCTAssertNil(other.problem(at: start + .seconds(900)))
    }

    func testEventsAndPeaks() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = try HistoryStore(path: ":memory:")
        try await store.recordChanges(drive: "A", health: try log(), controller: nil, temperatureLimit: nil, at: now)
        let worse = try log { $0[5] = 2; $0[144] = 9; $0[160] = 1 }
        try await store.recordChanges(drive: "A", health: worse, controller: nil, temperatureLimit: nil, at: now)
        let events = try await store.events(drive: "A")
        XCTAssertEqual(events.count, 4)
        try render(EventsView(events: events), .light, as: "events")

        let points = (0..<168).map { i -> HistoryPoint in
            let celsius: Double = 42 + 5 * sin(Double(i) / 12)
            return HistoryPoint(
                time: now.addingTimeInterval(Double(i - 168) * 3600), averageCelsius: celsius,
                lifeRemainingPercent: 99, bytesWritten: 1e12, readBytesPerSecond: 1e7,
                writtenBytesPerSecond: 1e7, highestCelsius: celsius + (i == 90 ? 30 : 4))
        }
        try render(HistoryView(points: points, range: .week, now: now), .light, as: "history-week")
    }

    func testLowSpace() throws {
        let drive = example(health: try log { $0[216] = 3; $0[224] = 130 }, freeBytes: 60_000_000_000)
        try render(DriveDetailView(drive: drive, spaceForecasts: ["A": 24]), .light, as: "low-space")
        XCTAssertEqual(spaceLeftText(days: 0.5), "less than a day")
        XCTAssertEqual(spaceLeftText(days: 1.2), "about 1 day")
        XCTAssertEqual(spaceLeftText(days: 24), "about 3 weeks")
        XCTAssertEqual(spaceLeftText(days: 100), "about 3 months")
    }

    func testFahrenheit() {
        XCTAssertEqual(TemperatureUnit.fahrenheit.format(39), "102 °F")
        XCTAssertEqual(TemperatureUnit.celsius.format(39), "39 °C")
    }
}
