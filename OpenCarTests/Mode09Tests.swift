import XCTest
@testable import OpenCar

/// Mode 09 beyond the VIN: the supported info types, and in-use performance tracking named from the
/// data package (`pids/mode09.json`).
final class Mode09Tests: XCTestCase {
    /// The expectations here are the standard's own English wording, and the package carries a Turkish
    /// name beside each one. Pinned so the test reads the side it was written against; the Turkish names
    /// are checked in `TurkishNamesTests`.
    override func setUp() { AppLanguage.forced = false }
    override func tearDown() { AppLanguage.forced = nil }

    func testSupportedInfoTypes() throws {
        // 55 = types 02 04 06 08, 40 = type 0A.
        XCTAssertEqual(try OBD.supportedInfoTypes([0x49, 0x00, 0x55, 0x40, 0x00, 0x00]), [0x02, 0x04, 0x06, 0x08, 0x0A])
        XCTAssertEqual(try OBD.supportedInfoTypes([0x49, 0x00, 0x01, 0x55, 0x40, 0x00, 0x00]), [0x02, 0x04, 0x06, 0x08, 0x0A],
                       "a legacy message count before the bitmap")
        XCTAssertEqual(try OBD.supportedInfoTypes([0x49, 0x00, 0x00, 0x10, 0x00, 0x00]), [0x0C])
        XCTAssertThrowsError(try OBD.supportedInfoTypes([0x7F, 0x09, 0x12]))
        XCTAssertThrowsError(try OBD.supportedInfoTypes([0x49, 0x02, 0x01, 0x57]))
    }

    func testInUsePerformanceCountersAreNamedFromThePackage() throws {
        let spark = try XCTUnwrap(TestData.package.infoType(0x08))
        XCTAssertEqual(spark.counterNames.prefix(2), ["OBDCOND", "IGNCNTR"])
        XCTAssertEqual(TestData.package.infoType(0x0B)?.counterNames.first, "OBDCOND")
        let payload: [UInt8] = [0x49, 0x08, 0x14, 0x01, 0x2C, 0x0B, 0xB8, 0x00, 0x05]
        let counters = try OBD.inUseCounters(payload, infoType: 0x08, names: spark.counterNames, ecu: "7E8")
        XCTAssertEqual(counters, [.init(ecu: "7E8", name: "OBDCOND", value: 300), .init(ecu: "7E8", name: "IGNCNTR", value: 3000),
                                  .init(ecu: "7E8", name: "CATCOMP1", value: 5)])
        // More counters than names: named by position, never dropped. A stray odd byte is not a counter.
        let extra = try OBD.inUseCounters([0x49, 0x0B, 0x01, 0x00, 0x01, 0x00, 0x02, 0x07], infoType: 0x0B, names: ["A"], ecu: "7E9")
        XCTAssertEqual(extra.map(\.name), ["A", "COUNTER2"])
        XCTAssertThrowsError(try OBD.inUseCounters(payload, infoType: 0x0B, names: [], ecu: "7E8"))
    }

    /// 28 counters (SAE J1979-DA, spark ignition with A/F and particulate filter pairs): all named.
    func testTwentyEightInUseCountersAreNamed() throws {
        let spark = try XCTUnwrap(TestData.package.infoType(0x08))
        XCTAssertEqual(spark.counterNames.count, 28)
        let payload: [UInt8] = [0x49, 0x08, 28] + (1...28).flatMap { [UInt8(0), UInt8($0)] }
        let counters = try OBD.inUseCounters(payload, infoType: 0x08, names: spark.counterNames, ecu: "7E8")
        XCTAssertEqual(counters.count, 28)
        XCTAssertEqual(counters.last, .init(ecu: "7E8", name: "PFCOND2", value: 28))
        XCTAssertEqual(TestData.package.infoType(0x0B)?.counterNames.count, 18)
    }

    /// Record InfoTypes decode with the package's fields: InfoType 10 (protocol identification) and a
    /// multi-item record (7A, auxiliary emission strategies). Bitmaps past 20 are read with their base.
    func testRecordInfoTypes() throws {
        let pack = TestData.package
        let protocolID = try XCTUnwrap(pack.infoType(0x10))
        XCTAssertEqual(protocolID.format, "record")
        let record = try XCTUnwrap(try OBD.infoRecord([0x49, 0x10, 0x01, 0x01], def: protocolID, ecu: "7E8"))
        XCTAssertEqual(record.lines, ["Protocol identification: OBDonUDS or ZEVonUDS"])
        let aes = try XCTUnwrap(pack.infoType(0x7A))
        let items = try XCTUnwrap(try OBD.infoRecord([0x49, 0x7A, 0x02, 0x00, 0x01, 0x01, 0x01, 0x02, 0x00], def: aes, ecu: "7E8"))
        XCTAssertEqual(items.lines.count, 4)
        XCTAssertTrue(items.lines[1].hasSuffix(": Active"), items.lines[1])
        XCTAssertTrue(items.lines[3].hasSuffix(": Not active"), items.lines[3])
        XCTAssertNil(try OBD.infoRecord([0x49, 0x0A, 0x01, 0x41], def: protocolID, ecu: "7E8"), "another InfoType")
        XCTAssertEqual(try OBD.supportedInfoTypes([0x49, 0x40, 0x00, 0x00, 0x00, 0x01], base: 0x40), [0x60])
    }
}
