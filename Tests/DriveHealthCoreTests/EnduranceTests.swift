import XCTest
@testable import DriveHealthCore

final class EnduranceTests: XCTestCase {
    /// `units` is in data units of 512,000 bytes.
    private func health(used: UInt8, units: UInt32) throws -> HealthLog {
        var bytes = [UInt8](repeating: 0, count: 512)
        bytes[1] = 0x39; bytes[2] = 1; bytes[3] = 100; bytes[5] = used
        for i in 0..<4 { bytes[48 + i] = UInt8((units >> (8 * UInt32(i))) & 0xFF) }
        return try XCTUnwrap(HealthLog(bytes))
    }

    func testPublishedRating() throws {
        let health = try health(used: 1, units: 44_062_500)  // 22.56 TB
        let model = "Sandisk Optimus GX 7100 1TB"
        let early = try XCTUnwrap(Endurance(
            model: model, health: health, pace: WritePace(days: 3, bytesPerDay: 1e12)))
        XCTAssertEqual(early.usedFraction, 0.0376, accuracy: 0.0001)
        XCTAssertNil(early.daysLeft)
        let later = try XCTUnwrap(Endurance(
            model: model, health: health, pace: WritePace(days: 7, bytesPerDay: 1e12)))
        XCTAssertEqual(try XCTUnwrap(later.daysLeft), 577.44, accuracy: 0.01)
    }

    func testRatingFromWear() throws {
        XCTAssertNil(Endurance(model: "Other", health: try health(used: 4, units: 1000), pace: nil))
        let worn = try XCTUnwrap(Endurance(model: "Other", health: try health(used: 10, units: 1000), pace: nil))
        XCTAssertFalse(worn.isPublishedRating)
        XCTAssertEqual(worn.usedFraction, 0.1, accuracy: 0.0001)
    }

    func testDailyWrites() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        func day(_ n: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: n, hour: 9))! }
        let writes = DailyWrites.from([
            (day(1), 100, 150), (day(2), 170, 200),
            // The app was off for two days, so the 300 written since then belongs to no known day.
            (day(5), 500, 540),
        ], calendar: calendar)
        XCTAssertEqual(writes.map(\.bytes), [50, 50, 40])
        XCTAssertEqual(writes[0].day, calendar.startOfDay(for: day(1)))
    }

    func testHistoryQueries() async throws {
        let store = try HistoryStore(path: ":memory:")
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let none = try await store.writePace(drive: "A", since: start)
        XCTAssertNil(none)
        for (days, units) in [(0.0, UInt32(1000)), (2, 3000)] {
            try await store.add(
                HistorySample(time: start + days * 86_400, health: try health(used: 0, units: units), rate: nil),
                drive: "A")
        }
        let pace = try await store.writePace(drive: "A", since: start)
        XCTAssertEqual(pace, WritePace(days: 2, bytesPerDay: 512_000_000))
        let lines = try await store.csv(drive: "A").split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[1].split(separator: ",", omittingEmptySubsequences: false).dropFirst(),
                       ["40", "100", "512000000", "", "", "", ""])
    }
}
