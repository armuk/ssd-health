import IOKit
import XCTest
@testable import DriveHealthCore

final class SharedAccessTests: XCTestCase {
    /// macOS allows one SMART connection per drive, so readers have to take turns.
    func testReadersTakeTurns() throws {
        let hasDrive = try Drive.all().contains { $0.supportsNVMeSMART }
        try XCTSkipUnless(hasDrive, "This Mac has no NVMe drive to read")

        let failures = LockedList()
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            for _ in 0..<5 {
                do {
                    for drive in try Drive.all() { _ = try drive.withSMART { try $0.healthBytes() } }
                } catch {
                    failures.add("\(error)")
                }
            }
        }
        XCTAssertEqual(failures.items, [])
    }

    func testErrorsAreReadable() {
        let busy = IOKitError(code: kIOReturnNoResources).localizedDescription
        XCTAssertEqual(busy, "Another program is using the drive. The app will try again shortly.")
        let other = IOKitError(code: kIOReturnIOError).localizedDescription
        XCTAssertTrue(other.contains("0xe00002ca"), other)
        XCTAssertEqual(HistoryStore.DatabaseError(description: "disk full").localizedDescription, "disk full")
    }

    private final class LockedList: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var items: [String] = []
        func add(_ item: String) { lock.withLock { items.append(item) } }
    }
}
