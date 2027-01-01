import XCTest
@testable import DriveHealthCore

final class SpaceAndHeatTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func volume(
        _ id: String, free: Int64, total: Int64 = 1_000_000_000_000, container: String? = nil, readOnly: Bool = false
    ) -> Volume {
        Volume(id: id, name: "Name \(id)", fileSystem: "APFS", totalBytes: total, freeBytes: free,
               path: "/Volumes/\(id)", uuid: "UUID-\(id)", container: container, isReadOnly: readOnly)
    }

    private func health(celsius: Int = 40, slowdowns: UInt8 = 0, seconds: UInt8 = 0) throws -> HealthLog {
        var bytes = [UInt8](repeating: 0, count: 512)
        bytes[1] = UInt8((273 + celsius) & 0xFF); bytes[2] = UInt8((273 + celsius) >> 8)
        bytes[3] = 100; bytes[4] = 10
        bytes[216] = slowdowns; bytes[228] = seconds
        return try XCTUnwrap(HealthLog(bytes))
    }

    func testVolumesThatShareSpaceCountOnce() {
        let pools = SpacePool.pools(of: [
            volume("disk5s2", free: 50, container: "disk5"), volume("disk5s1", free: 50, container: "disk5"),
            volume("disk6s1", free: 10), volume("disk7s1", free: 0, readOnly: true),
            volume("disk8s1", free: 0, total: 1000),
        ])
        XCTAssertEqual(pools.map(\.id), ["UUID-disk5s1", "UUID-disk6s1"])
        XCTAssertEqual(pools.first?.names, ["Name disk5s1", "Name disk5s2"])
    }

    func testSpaceWarnings() {
        var watch = SpaceWatch()
        func update(_ percent: Double, limit: Int = 10) -> [String] {
            let pool = SpacePool(id: "A", names: ["Data"], totalBytes: 1000, freeBytes: Int64(percent * 10))
            return watch.update(drive: "D", pools: [pool], limit: limit)
        }
        XCTAssertEqual(update(50), [])
        XCTAssertEqual(update(9), ["Data has less than 10% of its space free."])
        XCTAssertEqual(update(8), [])
        XCTAssertEqual(update(4), ["Data has less than 5% of its space free."])
        // Hovering around a limit doesn't repeat the warning.
        XCTAssertEqual(update(6), [])
        XCTAssertEqual(update(4), [])
        XCTAssertEqual(update(11), [])
        XCTAssertEqual(update(9), [])
        XCTAssertEqual(update(20), [])
        XCTAssertEqual(watch.announced["D"], [:])
        XCTAssertEqual(update(9), ["Data has less than 10% of its space free."])
        XCTAssertEqual(update(1, limit: 0), [])
    }

    func testForecast() {
        func points(days: Int, perDay: Double) -> [SpacePoint] {
            (0...days * 24).map {
                SpacePoint(time: now + Double($0) * 3600, freeBytes: 500 - perDay * Double($0) / 24)
            }
        }
        XCTAssertEqual(
            try XCTUnwrap(SpaceForecast.daysLeft(points(days: 20, perDay: 10), totalBytes: 1000)), 30, accuracy: 0.01)
        XCTAssertNil(SpaceForecast.daysLeft(points(days: 13, perDay: 10), totalBytes: 1000))
        XCTAssertNil(SpaceForecast.daysLeft(points(days: 20, perDay: -10), totalBytes: 1000))
        XCTAssertNil(SpaceForecast.daysLeft(points(days: 20, perDay: 0.4), totalBytes: 1000))
        XCTAssertNil(SpaceForecast.daysLeft([], totalBytes: 1000))
    }

    func testSpaceHistoryIsHourlyAndThinsOut() async throws {
        let store = try HistoryStore(path: ":memory:")
        let old = now.addingTimeInterval(-500 * 86_400)
        for hour in 0..<240 {
            for minute in [0.0, 30] {
                try await store.addSpace(
                    [volume("a", free: Int64(hour))], drive: "D", at: old + Double(hour) * 3600 + minute * 60)
            }
        }
        try await store.addSpace([volume("a", free: 7)], drive: "D", at: now)
        let before = try await store.space(drive: "D", volume: "UUID-a", since: .distantPast, bucket: 3600)
        XCTAssertEqual(before.count, 241)
        try await store.housekeep(now: now)
        let after = try await store.space(drive: "D", volume: "UUID-a", since: .distantPast, bucket: 3600)
        XCTAssertTrue((11...12).contains(after.count), "\(after.count)")
        XCTAssertEqual(after.last?.freeBytes, 7)
        try await store.delete(drive: "D")
        let none = try await store.space(drive: "D", volume: "UUID-a", since: .distantPast, bucket: 3600)
        XCTAssertEqual(none, [])
    }

    func testDriveCountsItsSlowdowns() async throws {
        let store = try HistoryStore(path: ":memory:")
        func record(_ log: HealthLog, minutes: Double) async throws -> Bool {
            let time = now + minutes * 60
            try await store.add(HistorySample(time: time, health: log, rate: nil), drive: "D")
            return try await store.recordChanges(
                drive: "D", health: log, controller: nil, temperatureLimit: nil, at: time)
        }
        // Old counts are not news, and neither is a rise while the app was closed marked as just now.
        var results = [try await record(try health(slowdowns: 3), minutes: 0)]
        results.append(try await record(try health(slowdowns: 4), minutes: 60))
        results.append(try await record(try health(slowdowns: 5, seconds: 10), minutes: 61))
        results.append(try await record(try health(slowdowns: 5, seconds: 70), minutes: 62))
        results.append(try await record(try health(slowdowns: 5, seconds: 70), minutes: 63))
        XCTAssertEqual(results, [false, false, true, true, false])
        let marks = try await store.slowdowns(drive: "D", since: now)
        XCTAssertEqual(marks, [61.0, 62].map { HeatSlowdown(time: now + $0 * 60, isCertain: true) })
        let events = try await store.events(drive: "D")
        XCTAssertEqual(events.map(\.message), [
            "Slowed itself down because of heat. Its count rose from 3 to 5.",
        ])
    }

    func testLikelySlowdown() throws {
        func sample(_ celsius: Int, speed: Double, queue: Double, minutes: Double) throws -> HistorySample {
            HistorySample(
                time: now + minutes * 60, health: try health(celsius: celsius),
                rate: IORate(bytesRead: 0, bytesWritten: speed, reads: 0, writes: 1, writeQueue: queue))
        }
        let fast = try sample(86, speed: 2e9, queue: 4, minutes: 0)
        func isLikely(_ new: HistorySample, warning: Int? = 90) -> Bool {
            HeatSlowdown.isLikely(from: fast, to: new, warningTemperature: warning)
        }
        XCTAssertTrue(isLikely(try sample(88, speed: 5e8, queue: 4, minutes: 1)))
        // The work was simply finished, the drive was cool, or too much time had passed.
        XCTAssertFalse(isLikely(try sample(88, speed: 5e8, queue: 0.2, minutes: 1)))
        XCTAssertFalse(isLikely(try sample(88, speed: 1.5e9, queue: 4, minutes: 1)))
        XCTAssertFalse(isLikely(try sample(88, speed: 5e8, queue: 4, minutes: 1), warning: 100))
        XCTAssertFalse(isLikely(try sample(88, speed: 5e8, queue: 4, minutes: 1), warning: nil))
        XCTAssertFalse(isLikely(try sample(88, speed: 5e8, queue: 4, minutes: 10)))
    }

    /// A file as version 1.5.0 left it.
    func testVersion1FileIsUpgraded() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("history.sqlite").path
        do {
            let old = try Database(path: path)
            try old.execute(HistorySchema.version1)
            try old.execute("""
                INSERT INTO samples VALUES ('D', 1800000000, 41, 99, 5, NULL, NULL, NULL, NULL);
                INSERT INTO summaries VALUES ('D', 3600, 1790000000, 60, 2400, 39, 45, 99, 1, 2, 0, 0, 0, 0, 0);
                INSERT INTO events (drive, kind, detail, before, after, started, latest, count)
                    VALUES ('D', 'life', '', '100', '99', 1790000000, 1790000000, 1);
                INSERT INTO drive_states VALUES ('D', 0, 8, 0, 100, 100, 'FW', '');
                """)
        }
        let store = try HistoryStore(path: path)
        let points = try await store.points(drive: "D", since: .distantPast, bucket: 60)
        XCTAssertEqual(points.map(\.averageCelsius), [40, 41])
        let backup = try Database(path: folder.appendingPathComponent("history.backup.sqlite").path)
        XCTAssertEqual(try backup.integer("PRAGMA user_version"), 1)
        XCTAssertEqual(try backup.integer("SELECT COUNT(*) FROM events"), 1)

        // Slowdowns from before the upgrade are not news, but later ones are.
        _ = try await store.recordChanges(
            drive: "D", health: try health(slowdowns: 6), controller: nil, temperatureLimit: nil, at: now)
        let first = try await store.events(drive: "D")
        XCTAssertEqual(first.map(\.kind), [.life])
        _ = try await store.recordChanges(
            drive: "D", health: try health(slowdowns: 7), controller: nil, temperatureLimit: nil, at: now + 60)
        let second = try await store.events(drive: "D")
        XCTAssertEqual(second.first?.kind, .heat)
        _ = try HistoryStore(path: path)
    }
}
