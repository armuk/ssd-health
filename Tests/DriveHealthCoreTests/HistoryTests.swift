import XCTest
@testable import DriveHealthCore

final class HistoryTests: XCTestCase {
    private func health(celsius: Int = 40, change: (inout [UInt8]) -> Void = { _ in }) throws -> HealthLog {
        var bytes = [UInt8](repeating: 0, count: 512)
        bytes[1] = UInt8((273 + celsius) & 0xFF)
        bytes[2] = UInt8((273 + celsius) >> 8)
        bytes[3] = 100
        bytes[4] = 10
        change(&bytes)
        return try XCTUnwrap(HealthLog(bytes))
    }

    func testSamplesAreAveragedByBucketAndKeptPerDrive() async throws {
        let store = try HistoryStore(path: ":memory:")
        let start = Date(timeIntervalSince1970: 6_000)
        let rate = IORate(bytesRead: 100, bytesWritten: 50, reads: 2, writes: 1)
        try await store.add(HistorySample(time: start, health: try health(celsius: 40), rate: nil), drive: "A")
        try await store.add(HistorySample(time: start + 60, health: try health(celsius: 50), rate: rate), drive: "A")
        try await store.add(HistorySample(time: start + 600, health: try health(celsius: 60), rate: nil), drive: "A")
        try await store.add(HistorySample(time: start, health: try health(celsius: 10), rate: nil), drive: "B")

        let points = try await store.points(drive: "A", since: start, bucket: 300)
        XCTAssertEqual(points.map(\.averageCelsius), [45, 60])
        XCTAssertEqual(points.map(\.time), [start, start + 600])
        // A missing rate is ignored rather than counted as zero.
        XCTAssertEqual(points.map(\.readBytesPerSecond), [100, nil])
        let later = try await store.points(drive: "A", since: start + 300, bucket: 300)
        XCTAssertEqual(later.count, 1)
    }

    func testRates() {
        var meter = RateMeter()
        let start = Date(timeIntervalSince1970: 0)
        func counters(_ n: UInt64) -> IOCounters {
            IOCounters(bytesRead: n * 1000, bytesWritten: n * 500, reads: n * 10, writes: n)
        }
        XCTAssertNil(meter.rate(drive: 1, counters: counters(10), at: start))
        XCTAssertEqual(
            meter.rate(drive: 1, counters: counters(20), at: start + 10),
            IORate(bytesRead: 1000, bytesWritten: 500, reads: 10, writes: 1))
        // Counters restart when a drive is plugged in again.
        XCTAssertNil(meter.rate(drive: 1, counters: counters(1), at: start + 20))
        XCTAssertNil(meter.rate(drive: 2, counters: counters(5), at: start + 20))
    }

    func testEachIssueIsAnnouncedOnce() throws {
        var tracker = AlertTracker()
        func update(_ log: HealthLog) -> [HealthIssue] {
            tracker.update(drive: "A", health: log, controller: nil, temperatureLimit: 70)
        }
        XCTAssertEqual(update(try health()), [])
        XCTAssertEqual(update(try health { $0[160] = 1 }), [.mediaErrors])
        XCTAssertEqual(update(try health { $0[160] = 2 }), [])

        // Going a little below the limit and back must not announce the heat again.
        XCTAssertEqual(update(try health(celsius: 71) { $0[160] = 2 }), [.hot])
        XCTAssertEqual(update(try health(celsius: 67) { $0[160] = 2 }), [])
        XCTAssertEqual(update(try health(celsius: 72) { $0[160] = 2 }), [])
        XCTAssertEqual(update(try health(celsius: 60) { $0[160] = 2 }), [])
        XCTAssertEqual(update(try health(celsius: 72) { $0[160] = 2 }), [.hot])
    }
}
