import XCTest
@testable import DriveHealthCore

final class FirmwareCatalogTests: XCTestCase {
    private func catalog(_ entries: String) throws -> FirmwareCatalog {
        try XCTUnwrap(FirmwareCatalog(xml: Data("<?xml version=\"1.0\"?><lista_devices>\(entries)</lista_devices>".utf8)))
    }

    private let sn7100 = """
        <lista_device model="WD_BLACK SN7100 1TB">
            <url>wdDashboard/firmware/WD_BLACK_SN7100_1TB/7615M0WD/device_properties.xml</url>
            <url>
                wdDashboard/firmware/WD_BLACK_SN7100_1TB/7619M0WD/device_properties.xml
            </url>
        </lista_device>
        """

    func testListedModel() throws {
        let catalog = try catalog(sn7100)
        func status(_ firmware: String) -> FirmwareStatus {
            catalog.status(model: "WD_BLACK SN7100 1TB", firmware: firmware)
        }
        XCTAssertEqual(status("7619M0WD"), .listed(newest: "7619M0WD", .same))
        XCTAssertEqual(status("7615M0WD").availableUpdate, "7619M0WD")
        // Older than anything listed.
        XCTAssertEqual(status("7612M0WD").availableUpdate, "7619M0WD")
        XCTAssertEqual(status("7620M0WD"), .listed(newest: "7619M0WD", .driveIsNewer))
        XCTAssertEqual(status("7616H0WD"), .listed(newest: "7619M0WD", .unclear))
        XCTAssertNil(status("7616H0WD").availableUpdate)
    }

    func testUnlistedModelIsNeverCalledUpToDate() throws {
        let catalog = try catalog(sn7100)
        XCTAssertEqual(
            catalog.status(model: "Sandisk Optimus GX 7100 1TB", firmware: "7619M0WD"),
            .notListed(sibling: .init(model: "WD_BLACK SN7100 1TB", newest: "7619M0WD", comparison: .same)))
        // Newer firmware for the older model is not an update for this one.
        XCTAssertNil(catalog.status(model: "Sandisk Optimus GX 7100 1TB", firmware: "7615M0WD").availableUpdate)
        XCTAssertEqual(
            catalog.status(model: "Sandisk Optimus GX 7100M 1TB", firmware: "1"), .notListed(sibling: nil))
    }

    func testImplausibleVersionsAreRefused() throws {
        func entry(_ model: String, _ version: String) -> String {
            "<lista_device model=\"\(model)\"><url>a/1/x.xml</url><url>a/\(version)/x.xml</url></lista_device>"
        }
        let catalog = try catalog(entry("Good", "7619M0WD") + entry("Bad", "Call us now on 555"))
        XCTAssertEqual(catalog.versions["Good"]?.last, "7619M0WD")
        XCTAssertNil(catalog.versions["Bad"])
        XCTAssertFalse(FirmwareCatalog.isPlausible(String(repeating: "1", count: 17)))
        XCTAssertFalse(FirmwareCatalog.isPlausible("1\u{202E}2"))
    }

    func testUnreadableListIsRejected() {
        XCTAssertNil(FirmwareCatalog(xml: Data("<html>Sorry".utf8)))
        XCTAssertNil(FirmwareCatalog(xml: Data("<lista_devices/>".utf8)))
    }
}
