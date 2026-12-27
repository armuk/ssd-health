import XCTest
@testable import DriveHealthCore

final class HealthVerdictTests: XCTestCase {
    private func verdict(_ change: (inout [UInt8]) -> Void) throws -> HealthVerdict {
        var bytes = [UInt8](repeating: 0, count: 512)
        bytes[1] = UInt8((273 + 40) & 0xFF)
        bytes[2] = UInt8((273 + 40) >> 8)
        bytes[3] = 100
        bytes[4] = 10
        change(&bytes)
        return HealthVerdict(health: try XCTUnwrap(HealthLog(bytes)), controller: nil)
    }

    func testHealthy() throws {
        XCTAssertEqual(try verdict { _ in }, .healthy)
    }

    func testMediaErrorsAndWearNeedAttention() throws {
        XCTAssertEqual(
            try verdict { $0[160] = 1; $0[5] = 95 }, .attention([.endOfLife, .mediaErrors]))
    }

    func testLowSpareAndReadOnlyAreCritical() throws {
        XCTAssertEqual(try verdict { $0[3] = 5 }, .critical([.spareLow]))
        XCTAssertEqual(try verdict { $0[0] = 1 << 3 }, .critical([.readOnly]))
    }

    func testPCIeLink() {
        XCTAssertEqual(PCIeLink(register: 0x1044)?.description, "PCIe 4.0 x4")
        XCTAssertNil(PCIeLink(register: 0))
    }
}
