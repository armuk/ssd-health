import XCTest
@testable import DriveHealthCore
@testable import DriveHealthUI

@MainActor
final class UpdateCheckerTests: XCTestCase {
    private func check(_ latest: @escaping @Sendable () async throws -> AppVersion?) async -> UpdateChecker {
        let checker = UpdateChecker(current: AppVersion("1.4.0"), latest: latest)
        await checker.check()
        return checker
    }

    func testOnlyNewerVersionsAreOffered() async {
        let newer = await check { AppVersion("1.5.0") }
        XCTAssertEqual(newer.available, AppVersion("1.5.0"))
        let same = await check { AppVersion("1.4.0") }
        XCTAssertNil(same.available)
        XCTAssertEqual(same.result, "Version 1.4.0 is up to date.")
        let older = await check { AppVersion("1.3.0") }
        XCTAssertNil(older.available)
    }

    func testMissingReleasesAndFailuresAreNotCalledUpToDate() async {
        let none = await check { nil }
        XCTAssertEqual(none.result, "No releases have been published yet.")
        let failed = await check { throw URLError(.notConnectedToInternet) }
        XCTAssertNil(failed.available)
        XCTAssertTrue(failed.result?.hasPrefix("Updates could not be checked") == true)
    }
}
