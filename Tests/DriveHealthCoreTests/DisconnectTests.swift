import XCTest
@testable import DriveHealthCore

final class DisconnectTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let key = "Example SSD SERIAL1"

    private func drive(
        id: UInt64 = 1, volumes: [String] = ["/Volumes/A"], shutdowns: UInt8 = 8, readable: Bool = true,
        external: Bool = true
    ) -> DriveSnapshot {
        var identify = [UInt8](repeating: 0, count: 4096)
        identify.replaceSubrange(4..<24, with: Array("SERIAL1".utf8) + [UInt8](repeating: 32, count: 13))
        identify.replaceSubrange(24..<64, with: Array("Example SSD".utf8) + [UInt8](repeating: 32, count: 29))
        var health = [UInt8](repeating: 0, count: 512)
        health[1] = 40; health[2] = 1; health[144] = shutdowns
        return DriveSnapshot(
            id: id, model: "Example SSD", interconnect: "PCI-Express", isExternal: external, bsdName: nil,
            capacityBytes: nil, controller: readable ? ControllerInfo(identify) : nil,
            health: readable ? HealthLog(health) : nil, healthProblem: nil,
            volumes: volumes.map {
                Volume(id: $0, name: $0, fileSystem: "APFS", totalBytes: 1, freeBytes: 1, path: $0)
            },
            currentLink: nil, maximumLink: nil)
    }

    private func dropped(asleep: Bool = false, back: Bool = false) -> DisconnectTracker.Change {
        .dropped(drive: key, model: "Example SSD", duringSleep: asleep, isBack: back)
    }

    func testDroppingOutAndComingBack() {
        var tracker = DisconnectTracker()
        XCTAssertEqual(tracker.update([drive()], at: start), [])
        XCTAssertEqual(tracker.update([], at: start + 60), [dropped()])
        XCTAssertEqual(tracker.missing.count, 1)
        XCTAssertEqual(tracker.update([], at: start + 120), [])
        // Its first reading can fail.
        XCTAssertEqual(tracker.update([drive(id: 2, readable: false)], at: start + 170), [])
        XCTAssertEqual(
            tracker.update([drive(id: 2, shutdowns: 9)], at: start + 180),
            [.returned(drive: key, seconds: 120, lostPower: true)])
        XCTAssertEqual(tracker.missing.count, 0)
    }

    func testVolumesThatVanishJustBeforeTheDriveWereNotEjected() {
        var tracker = DisconnectTracker()
        _ = tracker.update([drive()], at: start)
        XCTAssertEqual(tracker.update([drive(volumes: [])], at: start + 1), [])
        XCTAssertEqual(tracker.update([], at: start + 2), [dropped()])
    }

    func testEjecting() {
        for seesTheVolumesGo in [true, false] {
            var tracker = DisconnectTracker()
            _ = tracker.update([drive(volumes: ["/Volumes/A", "/Volumes/B"])], at: start)
            tracker.willUnmount("/Volumes/A", at: start + 5)
            tracker.willUnmount("/Volumes/B", at: start + 5)
            if seesTheVolumesGo { _ = tracker.update([drive(volumes: [])], at: start + 6) }
            XCTAssertEqual(tracker.update([], at: start + 10), [.removed(drive: key)])
            XCTAssertEqual(tracker.update([drive(id: 2)], at: start + 90), [])
        }
        // Ejecting one of two volumes isn't enough.
        var tracker = DisconnectTracker()
        _ = tracker.update([drive(volumes: ["/Volumes/A", "/Volumes/B"])], at: start)
        tracker.willUnmount("/Volumes/A", at: start + 5)
        XCTAssertEqual(tracker.update([], at: start + 10), [dropped()])
    }

    func testRefusedEjectIsForgotten() {
        var tracker = DisconnectTracker()
        _ = tracker.update([drive()], at: start)
        tracker.willUnmount("/Volumes/A", at: start + 5)
        _ = tracker.update([drive()], at: start + 60)
        XCTAssertEqual(tracker.update([], at: start + 90), [dropped()])
    }

    func testQuickReconnect() {
        var tracker = DisconnectTracker()
        _ = tracker.update([drive()], at: start)
        XCTAssertEqual(
            tracker.update([drive(id: 2)], at: start + 5),
            [dropped(back: true), .returned(drive: key, seconds: 0, lostPower: false)])
    }

    func testSleep() {
        // Back soon after waking: logged as having dropped out during sleep.
        var tracker = DisconnectTracker()
        _ = tracker.update([drive()], at: start)
        tracker.willSleep()
        XCTAssertEqual(tracker.update([], at: start + 1), [])
        tracker.didWake(at: start + 3600)
        XCTAssertEqual(tracker.update([], at: start + 3605), [])
        XCTAssertEqual(
            tracker.update([drive(id: 2)], at: start + 3610),
            [dropped(asleep: true, back: true), .returned(drive: key, seconds: 3609, lostPower: false)])

        // Not back a minute after waking.
        tracker.willSleep()
        tracker.didWake(at: start + 7200)
        XCTAssertEqual(tracker.update([], at: start + 7205), [])
        XCTAssertEqual(tracker.update([], at: start + 7265), [dropped(asleep: true)])
    }

    func testOtherDrivesAreIgnored() {
        var tracker = DisconnectTracker()
        _ = tracker.update([drive(external: false), drive(id: 5, readable: false)], at: start)
        XCTAssertEqual(tracker.update([], at: start + 60), [])
    }

    func testDisconnectsInTheLog() async throws {
        let store = try HistoryStore(path: ":memory:")
        try await store.recordDisconnect(dropped(), at: start)
        try await store.recordDisconnect(.returned(drive: key, seconds: 130, lostPower: true), at: start + 130)
        try await store.recordDisconnect(dropped(), at: start + 600)
        let events = try await store.events(drive: key)
        XCTAssertEqual(events.map(\.message), [
            "Disconnected without being ejected.",
            "Came back after 2 minutes. The drive counted an unsafe shutdown.",
        ])
        XCTAssertEqual(events.map(\.count), [2, 1])
    }
}
