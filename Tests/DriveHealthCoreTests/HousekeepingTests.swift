import XCTest
@testable import DriveHealthCore

final class HousekeepingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private var file: String { folder.appendingPathComponent("history.sqlite").path }

    private func health(
        celsius: Int = 40, used: UInt8 = 1, mediaErrors: UInt8 = 0, shutdowns: UInt8 = 0
    ) throws -> HealthLog {
        var bytes = [UInt8](repeating: 0, count: 512)
        bytes[1] = UInt8((273 + celsius) & 0xFF); bytes[2] = UInt8((273 + celsius) >> 8)
        bytes[3] = 100; bytes[4] = 10; bytes[5] = used; bytes[144] = shutdowns; bytes[160] = mediaErrors
        return try XCTUnwrap(HealthLog(bytes))
    }

    /// One reading a minute, 50 °C apart from one minute at 80 °C each day.
    private func fill(_ store: HistoryStore, drive: String, days: Range<Int>) async throws {
        try await store.fill(drive: drive, from: now.addingTimeInterval(-Double(days.upperBound) * 86_400),
                             minutes: days.count * 1440)
    }

    func testTwoYearsStaySmallAndKeepEveryPeak() async throws {
        let store = try HistoryStore(path: file)
        // Tidied every month, as if the app had been running all along.
        for month in (0..<24).reversed() {
            try await fill(store, drive: "A", days: month * 30..<(month + 1) * 30)
            try await store.housekeep(now: now.addingTimeInterval(-Double(month) * 30 * 86_400))
        }
        for _ in 0..<10 { try await store.housekeep(now: now) }

        let info = try await store.info()
        XCTAssertLessThan(info.bytes, 12_000_000)
        let samples = try await store.count("SELECT SUM(samples) FROM history")
        XCTAssertEqual(samples, 720 * 1440)
        let readings = try await store.count("SELECT COUNT(*) FROM samples")
        XCTAssertLessThanOrEqual(readings, 31 * 1440 + 60)
        XCTAssertGreaterThanOrEqual(readings, 31 * 1440)

        let year = try await store.points(drive: "A", since: now.addingTimeInterval(-720 * 86_400), bucket: 86_400)
        XCTAssertTrue(year.dropFirst().dropLast().allSatisfy { $0.highestCelsius == 80 })
        XCTAssertEqual(try XCTUnwrap(year.last).readBytesPerSecond, 100)
        let writes = try await store.dailyWrites(drive: "A", since: now.addingTimeInterval(-700 * 86_400))
        XCTAssertEqual(writes[300].bytes, 1_440_000, accuracy: 1)
    }

    func testInterruptedHousekeepingLosesNothing() async throws {
        let store = try HistoryStore(path: ":memory:")
        try await fill(store, drive: "A", days: 0..<40)
        let before = try await store.points(drive: "A", since: .distantPast, bucket: 3600)
        struct Interruption: Error {}
        do {
            try await store.housekeep(now: now, limits: HistoryLimits()) { throw Interruption() }
            XCTFail("The interruption was ignored")
        } catch is Interruption {}
        let readings = try await store.count("SELECT COUNT(*) FROM samples")
        XCTAssertEqual(readings, 40 * 1440)
        try await store.housekeep(now: now)
        let after = try await store.points(drive: "A", since: .distantPast, bucket: 3600)
        XCTAssertEqual(after, before)
    }

    func testLargeFileShortensReadingsOnly() async throws {
        let store = try HistoryStore(path: ":memory:")
        try await fill(store, drive: "A", days: 0..<31)
        try await store.recordChanges(
            drive: "A", health: try health(mediaErrors: 1), controller: nil, temperatureLimit: nil, at: now)
        var limits = HistoryLimits()
        limits.bytes = 1_500_000
        let kept = try await store.housekeep(now: now, limits: limits)
        XCTAssertTrue([14, 7, 3].contains(kept), "\(kept)")
        let samples = try await store.count("SELECT SUM(samples) FROM history")
        XCTAssertEqual(samples, 31 * 1440)
        let events = try await store.events(drive: "A")
        XCTAssertEqual(events.count, 1)
    }

    func testOlderFileIsConvertedAndBackedUp() async throws {
        do {
            let old = try Database(path: file)
            try old.execute("""
                CREATE TABLE samples (drive TEXT NOT NULL, time INTEGER NOT NULL, celsius INTEGER NOT NULL,
                    life INTEGER NOT NULL, bytes_written REAL NOT NULL, read_rate REAL, write_rate REAL,
                    read_iops REAL, write_iops REAL, PRIMARY KEY (drive, time)) WITHOUT ROWID;
                INSERT INTO samples VALUES ('A', 1800000000, 41, 99, 5, NULL, NULL, NULL, NULL);
                """)
        }
        let store = try HistoryStore(path: file)
        let points = try await store.points(drive: "A", since: .distantPast, bucket: 60)
        XCTAssertEqual(points.map(\.averageCelsius), [41])
        let backup = folder.appendingPathComponent("history.backup.sqlite")
        XCTAssertEqual(try Database(path: backup.path).integer("SELECT COUNT(*) FROM samples"), 1)
        // Opening it again must not convert it twice.
        _ = try HistoryStore(path: file)

        try await store.housekeep(now: Date.now.addingTimeInterval(29 * 86_400))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
        try await store.housekeep(now: Date.now.addingTimeInterval(31 * 86_400))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    func testNewerFileIsLeftAlone() throws {
        try Database(path: file).execute("PRAGMA user_version = 99")
        XCTAssertThrowsError(try HistoryStore(path: file))
    }

    func testDeleting() async throws {
        let store = try HistoryStore(path: file)
        for drive in ["Model SERIAL-ONE", "Model SERIAL-TWO"] {
            try await fill(store, drive: drive, days: 0..<40)
            try await store.recordChanges(
                drive: drive, health: try health(mediaErrors: 1), controller: nil, temperatureLimit: nil, at: now)
        }
        try await store.housekeep(now: now)
        try await store.delete(drive: "Model SERIAL-ONE")
        let left = try await store.info()
        XCTAssertEqual(left.drives, ["Model SERIAL-TWO"])
        let raw = try Data(contentsOf: URL(fileURLWithPath: file))
        XCTAssertNil(raw.range(of: Data("SERIAL-ONE".utf8)))
        XCTAssertNotNil(raw.range(of: Data("SERIAL-TWO".utf8)))
        try await store.delete(drive: nil)
        let empty = try await store.info()
        XCTAssertEqual(empty.drives, [])
        XCTAssertNil(empty.since)
        XCTAssertLessThan(empty.bytes, 200_000)
    }

    func testEvents() async throws {
        let store = try HistoryStore(path: ":memory:")
        func record(_ log: HealthLog, _ minutes: Double) async throws {
            try await store.recordChanges(
                drive: "A", health: log, controller: nil, temperatureLimit: 70, at: now + minutes * 60)
        }
        // A new drive's old counts are not news.
        try await record(try health(shutdowns: 8), 0)
        let first = try await store.events(drive: "A")
        XCTAssertEqual(first, [])

        try await record(try health(shutdowns: 9), 1)
        try await record(try health(shutdowns: 11), 2)
        try await record(try health(used: 2, shutdowns: 11), 3)
        try await record(try health(celsius: 75, used: 2, shutdowns: 11), 4)
        try await record(try health(celsius: 67, used: 2, shutdowns: 11), 5)
        try await record(try health(celsius: 50, used: 2, shutdowns: 11), 6)
        let events = try await store.events(drive: "A")
        XCTAssertEqual(events.map(\.message), [
            "No longer reported: The drive is too hot.", "The drive is too hot.",
            "Life remaining fell from 99% to 98%.", "Unsafe shutdowns rose from 8 to 11.",
        ])
        XCTAssertEqual(events.last?.count, 2)

        // A day later it is a new event.
        try await record(try health(used: 2, shutdowns: 12), 60 * 25)
        let later = try await store.events(drive: "A")
        XCTAssertEqual(later.first?.message, "Unsafe shutdowns rose from 11 to 12.")
        XCTAssertEqual(later.count, 5)
    }

    func testExports() async throws {
        XCTAssertEqual(HistoryStore.field("=1+1"), "'=1+1")
        XCTAssertEqual(HistoryStore.field("a \"b\", c"), "\"a \"\"b\"\", c\"")
        let store = try HistoryStore(path: ":memory:")
        try await fill(store, drive: "A", days: 0..<40)
        try await store.housekeep(now: now)
        let daily = try await store.csv(drive: "A", .daily).split(separator: "\n")
        XCTAssertTrue((41...42).contains(daily.count), "\(daily.count)")
        XCTAssertEqual(daily[5].split(separator: ",").dropFirst(3).first, "80")
        try await store.recordSlowEnclosure("Box, slow", drive: "A", at: now)
        let events = try await store.csv(drive: "A", .events)
        XCTAssertTrue(events.contains("\"Box, slow\""))
    }

    func testNamesFromDrivesAreCleaned() {
        XCTAssertEqual("  Good\u{202E} Drive\u{0}\n ".cleaned(), "Good Drive")
        XCTAssertEqual(String(repeating: "a", count: 100).cleaned().count, 64)
        XCTAssertEqual("A/B:C".fileNameSafe, "A-B-C")
    }

    func testStuckProgramsAreStopped() {
        let start = Date.now
        XCTAssertNil(EnclosureLink.output(of: "/bin/sleep", ["20"], within: 0.3))
        XCTAssertLessThan(Date.now.timeIntervalSince(start), 5)
        XCTAssertEqual(EnclosureLink.output(of: "/bin/echo", ["hi"], within: 5), Data("hi\n".utf8))
        XCTAssertNil(EnclosureLink.output(of: "/usr/bin/false", [], within: 5))
    }
}

private extension HistoryStore {
    func count(_ sql: String) throws -> Int { Int(try database.integer(sql)) }

    func fill(drive: String, from start: Date, minutes: Int) throws {
        try database.run("""
            WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < ?3 - 1)
            INSERT INTO samples
            SELECT ?1, ?2 + i * 60, CASE WHEN i % 1440 = 700 THEN 80 ELSE 50 END, 99,
                   (?2 + i * 60) / 60 * 1000.0, 100, 50, 2, 1 FROM n
            """, [.text(drive), .date(start), .integer(Int64(minutes))])
    }
}
