import Foundation
import XCTest
@testable import OpenCar

/// BMW ECU catalogue (PSdZData): the same vectors as the desktop's tests/test_bmw_catalog.py. The data file is read
/// from the source tree, so this also runs outside Xcode with `swiftc` and an XCTest shim.
final class BMWCatalogTests: XCTestCase {
    private func catalog() throws -> BMWCatalog {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try BMWCatalog.decode(Data(contentsOf: root.appendingPathComponent("OpenCar/Resources/bmw-ecu-catalog.json")))
    }

    func testSeriesForChassis() throws {
        let c = try catalog()
        XCTAssertEqual(c.series(forChassis: "G020"), "S18A")
        XCTAssertEqual(c.series(forChassis: "G20"), "S18A")
        XCTAssertEqual(c.series(forChassis: "g20 LCI"), "S18A")
        XCTAssertEqual(c.series(forChassis: "BMW F30 320d"), "F020")
        XCTAssertNil(c.series(forChassis: "320i"))
        XCTAssertNil(c.series(forChassis: nil))
    }

    func testCandidatesG20() throws {
        let c = try catalog()
        XCTAssertEqual(c.candidates(series: "S18A", address: 0x40).map(\.name), ["BDC_BODY3"])
        let gw = c.candidates(series: "S18A", address: 0x10).map(\.name)
        XCTAssertTrue(gw.contains("BDC_GW3") && gw.count > 1)
        XCTAssertEqual(c.label(series: "S18A", address: 0x40), "BDC_BODY3 · Body Domain Controller Modul Body SP2018")
        XCTAssertNil(c.label(series: "S18A", address: 0xEE))
    }

    func testDCANPlanLabels() throws {
        let c = try catalog()
        let named = VAGCatalog.bmwDCAN(chassis: "G20", catalog: c)
        XCTAssertEqual(named.count, 238)
        let bdc = try XCTUnwrap(named.first { $0.req == "6F1:40" })
        XCTAssertEqual(bdc.resp, "640:F1")
        XCTAssertTrue(bdc.name.hasPrefix("BMW 0x40 · BDC_BODY3"))
        let plain = VAGCatalog.bmwDCAN(chassis: nil, catalog: c)
        XCTAssertEqual(plain.first { $0.req == "6F1:40" }?.name, "BMW 0x40")
    }
}
