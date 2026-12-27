import XCTest
@testable import DriveHealthCore

final class NVMeStructuresTests: XCTestCase {
    private func put(_ value: UInt64, at offset: Int, bytes count: Int, in buffer: inout [UInt8]) {
        for i in 0..<count { buffer[offset + i] = UInt8((value >> (8 * UInt64(i))) & 0xFF) }
    }

    func testHealthLog() throws {
        var bytes = [UInt8](repeating: 0, count: 512)
        bytes[0] = 0b10
        put(273 + 41, at: 1, bytes: 2, in: &bytes)
        bytes[3] = 100
        bytes[4] = 10
        bytes[5] = 7
        put(2_000_000, at: 48, bytes: 8, in: &bytes)
        put(1234, at: 128, bytes: 8, in: &bytes)
        put(9, at: 192, bytes: 4, in: &bytes)
        put(273 + 55, at: 202, bytes: 2, in: &bytes)

        let log = try XCTUnwrap(HealthLog(bytes))
        XCTAssertEqual(log.criticalWarning, .temperature)
        XCTAssertEqual(log.temperatureCelsius, 41)
        XCTAssertEqual(log.availableSparePercent, 100)
        XCTAssertEqual(log.availableSpareThresholdPercent, 10)
        XCTAssertEqual(log.lifeRemainingPercent, 93)
        XCTAssertEqual(log.bytesWritten, 1.024e12)
        XCTAssertEqual(log.powerOnHours, 1234)
        XCTAssertEqual(log.warningTemperatureMinutes, 9)
        XCTAssertEqual(log.sensorsCelsius, [2: 55])
    }

    func testLifeRemainingStopsAtZero() throws {
        var bytes = [UInt8](repeating: 0, count: 512)
        put(300, at: 1, bytes: 2, in: &bytes)
        bytes[5] = 130
        XCTAssertEqual(try XCTUnwrap(HealthLog(bytes)).lifeRemainingPercent, 0)
    }

    func testCountersWiderThan64BitsSaturate() throws {
        var bytes = [UInt8](repeating: 0, count: 512)
        put(300, at: 1, bytes: 2, in: &bytes)
        bytes[32 + 8] = 1
        XCTAssertEqual(try XCTUnwrap(HealthLog(bytes)).dataUnitsRead, .max)
    }

    func testEmptyOrShortRepliesAreRejected() {
        XCTAssertNil(HealthLog([UInt8](repeating: 0, count: 512)))
        XCTAssertNil(HealthLog([1, 2, 3]))
        XCTAssertNil(ControllerInfo([UInt8](repeating: 0, count: 4096)))
    }

    func testControllerInfo() throws {
        var bytes = [UInt8](repeating: 0, count: 4096)
        bytes.replaceSubrange(4..<24, with: Array("SERIAL123".utf8) + [UInt8](repeating: 32, count: 11))
        bytes.replaceSubrange(24..<64, with: Array("Example SSD".utf8) + [UInt8](repeating: 32, count: 29))
        bytes.replaceSubrange(64..<72, with: Array("FW1.0   ".utf8))
        put(0x0002_0000, at: 80, bytes: 4, in: &bytes)
        put(1 << 4, at: 256, bytes: 2, in: &bytes)
        put(273 + 90, at: 266, bytes: 2, in: &bytes)
        put(1 << 2, at: 520, bytes: 2, in: &bytes)

        let info = try XCTUnwrap(ControllerInfo(bytes))
        XCTAssertEqual(info.serialNumber, "SERIAL123")
        XCTAssertEqual(info.model, "Example SSD")
        XCTAssertEqual(info.firmware, "FW1.0")
        XCTAssertEqual(info.nvmeVersion, "2.0.0")
        XCTAssertEqual(info.supportsSelfTest, true)
        XCTAssertTrue(info.supportsTrim)
        XCTAssertEqual(info.warningTemperatureCelsius, 90)
        XCTAssertNil(info.criticalTemperatureCelsius)
        XCTAssertNil(info.totalCapacityBytes)

        // A missing flag means "no" unless the drive left the version and the whole list blank.
        put(0, at: 256, bytes: 2, in: &bytes)
        XCTAssertEqual(try XCTUnwrap(ControllerInfo(bytes)).supportsSelfTest, false)
        put(0, at: 80, bytes: 4, in: &bytes)
        put(1 << 2, at: 256, bytes: 2, in: &bytes)
        XCTAssertEqual(try XCTUnwrap(ControllerInfo(bytes)).supportsSelfTest, false)
        put(0, at: 256, bytes: 2, in: &bytes)
        XCTAssertNil(try XCTUnwrap(ControllerInfo(bytes)).supportsSelfTest)
    }
}
