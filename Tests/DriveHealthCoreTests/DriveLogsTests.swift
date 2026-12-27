import XCTest
@testable import DriveHealthCore

final class DriveLogsTests: XCTestCase {
    func testSelfTests() throws {
        var bytes = [UInt8](repeating: 0, count: 564)
        for i in 0..<20 { bytes[4 + 28 * i] = 0x0F }
        XCTAssertEqual(try XCTUnwrap(SelfTestLog(bytes)).results, [])
        XCTAssertNil(try XCTUnwrap(SelfTestLog(bytes)).runningPercent)

        bytes[0] = 1; bytes[1] = 30
        bytes[4] = 0x20; bytes[8] = 200
        bytes[32] = 0x17
        let log = try XCTUnwrap(SelfTestLog(bytes))
        XCTAssertEqual(log.runningPercent, 30)
        XCTAssertEqual(log.results, [
            SelfTestResult(kind: .extended, outcome: .passed, powerOnHours: 200),
            SelfTestResult(kind: .short, outcome: .failed, powerOnHours: 0),
        ])
    }

    func testErrors() {
        var bytes = [UInt8](repeating: 0, count: 192)
        bytes[0] = 4
        bytes[64] = 5
        // Type 2, code 0x81, above the phase bit.
        bytes[76] = 0x02; bytes[77] = 0x05
        let errors = DriveLogs.parseErrors(bytes)
        XCTAssertEqual(errors.map(\.id), [5, 4])
        XCTAssertEqual(errors[0].message, "Data could not be read")
    }

    func testEnclosureLinks() {
        func bus(_ n: Int, _ devices: String) -> String { #"{"_name":"thunderboltusb4_bus_\#(n)","_items":[\#(devices)]}"# }
        func device(_ speed: String) -> String {
            #"{"device_name_key":"Box","receptacle_upstream_ambiguous_tag":{"current_speed_key":"\#(speed)"}}"#
        }
        let json = #"{"SPThunderboltDataType":["# + [
            bus(0, device("20 Gb/s") + "," + device("40 Gb/s")), bus(1, device("40 Gb/s")),
            #"{"_name":"thunderboltusb4_bus_2"}"#,
        ].joined(separator: ",") + "]}"
        XCTAssertEqual(EnclosureLink.parse(Data(json.utf8)), [1: EnclosureLink(name: "Box", gigabitsPerSecond: 40)])
        XCTAssertEqual(EnclosureLink.parse(Data()), [:])
    }

    func testResponseTimeAndQueue() throws {
        let old = IOCounters(bytesRead: 0, bytesWritten: 0, reads: 0, writes: 5)
        let new = IOCounters(
            bytesRead: 0, bytesWritten: 0, reads: 1000, writes: 5, readNanoseconds: 4_000_000_000)
        let rate = try XCTUnwrap(IORate(from: old, to: new, seconds: 2))
        XCTAssertEqual(try XCTUnwrap(rate.readTime), 0.004, accuracy: 1e-9)
        XCTAssertEqual(rate.readQueue, 2, accuracy: 1e-9)
        XCTAssertNil(rate.writeTime)
    }
}
