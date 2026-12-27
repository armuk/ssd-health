import XCTest
@testable import DriveHealthCore

final class DownloadTests: XCTestCase {
    private func stream(_ count: Int) -> AsyncStream<UInt8> {
        AsyncStream { continuation in
            for _ in 0..<count { continuation.yield(65) }
            continuation.finish()
        }
    }

    func testLargeRepliesAreRefused() async throws {
        let body = try await Download.collect(stream(10), limit: 10)
        XCTAssertEqual(body.count, 10)
        do {
            _ = try await Download.collect(stream(11), limit: 10)
            XCTFail("A reply over the limit was accepted")
        } catch is Download.Failure {}
    }

    func testRedirectsStayOnTheSameSecureSite() {
        let start = URL(string: "https://example.com/a")
        XCTAssertTrue(Download.allowsRedirect(from: start, to: URL(string: "https://example.com/b")))
        XCTAssertFalse(Download.allowsRedirect(from: start, to: URL(string: "http://example.com/b")))
        XCTAssertFalse(Download.allowsRedirect(from: start, to: URL(string: "https://example.org/a")))
    }

    func testAppVersions() throws {
        let old = try XCTUnwrap(AppVersion("1.9.0")), new = try XCTUnwrap(AppVersion("v1.10.0"))
        XCTAssertLessThan(old, new)
        XCTAssertEqual(new.description, "1.10.0")
        for text in ["1.4", "1.4.0-beta", "1.4.0 now", "", "99999.0.0", "x1.4.0"] {
            XCTAssertNil(AppVersion(text), text)
        }
        XCTAssertEqual(AppRelease.version(in: Data(#"{"tag_name":"v1.4.0","body":"Notes"}"#.utf8)), AppVersion("1.4.0"))
        XCTAssertNil(AppRelease.version(in: Data(#"{"message":"Not Found"}"#.utf8)))
    }
}
