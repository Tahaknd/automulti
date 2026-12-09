import XCTest
@testable import OpenCar

/// Offline VAG tools — the same vectors as the desktop engine's tests/test_vag_tools.py.
/// Also run outside Xcode with `swiftc` and an XCTest shim (Xcode not installed in the authoring env).
final class VAGToolsTests: XCTestCase {
    /// The knowledge base's verified MK60EC1 coding (A3 8P MY2009, 1K0907379AE) and a VIN consistent with it.
    let mk60Coding = "11424012092200FC881002EB901C00423900"
    let mk60VIN = "WAUZZZ8P09A002573"

    func testSVMKey() throws {
        XCTAssertEqual(try VAGTools.svmKey("1234").key, "dbe6")
        XCTAssertEqual(try VAGTools.svmKey("12345").key, String(12345 ^ 0xC9D2))
        XCTAssertThrowsError(try VAGTools.svmKey("123"))
        XCTAssertThrowsError(try VAGTools.svmKey("12G4"))
    }

    func testCarMenuValueChecksums() {
        XCTAssertEqual(VAGTools.datasetBlock([0x00]), [0x00, 0xE1, 0xF0])
        XCTAssertEqual(VAGTools.datasetBlock([0x02]), [0x02, 0xC1, 0xB2])
        XCTAssertEqual(VAGTools.datasetBlock([0x05]), [0x05, 0xB1, 0x55])
        XCTAssertEqual(VAGTools.datasetBlock([0x07]), [0x07, 0x91, 0x17])
    }

    func testBusAssignmentBlocksVerify() throws {
        let q3 = "00 00 00 01 05 05 02 00 00 02 02 00 00 00 01 00 01 01 00 00 00 00 00 04 04 04 05 00 02 00 04 00 31 30 19 AC"
        let c7 = "01 00 01 01 05 05 01 00 00 01 01 00 00 00 01 00 01 01 01 00 00 00 00 04 04 04 05 00 02 00 04 00 31 31 9E AF"
        XCTAssertTrue(try VAGTools.datasetVerify(XCTUnwrap(VAGTools.hexBytes(q3))).ok)
        XCTAssertTrue(try VAGTools.datasetVerify(XCTUnwrap(VAGTools.hexBytes(c7))).ok)
        let broken = try VAGTools.datasetVerify([0x05, 0x00, 0x00])
        XCTAssertFalse(broken.ok)
        XCTAssertEqual(broken.expected, 0xB155)
        XCTAssertEqual(broken.fixed, [0x05, 0xB1, 0x55])
    }

    func testMirror() {
        XCTAssertEqual(VAGTools.mirror8(0x11), 0x88)
        XCTAssertEqual(VAGTools.mirror8(0x40), 0x02)
        XCTAssertEqual(VAGTools.mirror8(0x09), 0x90)
    }

    func testMK60VerifiedCodingChecksOut() throws {
        let rows = try VAGTools.mk60Check(mk60Coding, vin: mk60VIN)
        XCTAssertEqual(rows.count, 11)
        XCTAssertTrue(rows.allSatisfy(\.ok))
        XCTAssertTrue(try VAGTools.mk60Check(mk60Coding, vin: nil).allSatisfy(\.ok))
    }

    func testMK60BuildReproducesVerifiedCoding() throws {
        var b = try XCTUnwrap(VAGTools.hexBytes(mk60Coding))
        for i in [1, 3, 5, 7, 8, 9, 10, 11, 12, 13, 14] { b[i] = 0 }
        let hex = b.map { String(format: "%02X", $0) }.joined()
        XCTAssertEqual(try VAGTools.mk60Build(hex, vin: mk60VIN.lowercased()).map { String(format: "%02X", $0) }.joined(), mk60Coding)
    }

    func testMK60DetectsAnotherCar() throws {
        let bad = try VAGTools.mk60Check(mk60Coding, vin: "WAUZZZ8P09A002574").filter { !$0.ok }
        XCTAssertEqual(bad.map(\.byte), [13])
        XCTAssertThrowsError(try VAGTools.mk60Check("1142", vin: nil))
        XCTAssertThrowsError(try VAGTools.mk60Check(mk60Coding, vin: "WAUZZZ8P09A00257O"))
    }

    func testBackupParse() throws {
        let text = """
        OBDeleven backup
        VIN: WVWZZZAUZHW000815
        Car: Volkswagen Golf 7
        ------------------------------
            Control unit: 09 Central Electrics
            Part number: 5Q0937084CQ
            Software version: 0254
            Long coding:
                3B1A8B3F86A2C0020301007C1E0D8040A0010000300A80000000
            Adaptation:
                Comfort operation:
                    Comfort opening:
                        activated
                Lights:
                    Daytime running lights:
                        not activated
        ------------------------------
            Control unit: 17 Dashboard
            Long coding: 0122A0
        """
        let b = try VAGTools.parseObdElevenBackup(text)
        XCTAssertEqual(b.car, "Volkswagen Golf 7")
        XCTAssertEqual(b.units.map(\.address), ["09", "17"])
        XCTAssertEqual(b.units[0].name, "Central Electrics")
        XCTAssertEqual(b.units[0].partNumber, "5Q0937084CQ")
        XCTAssertEqual(b.units[0].coding, "3B1A8B3F86A2C0020301007C1E0D8040A0010000300A80000000")
        XCTAssertEqual(b.units[0].adaptations, [
            .init(path: ["Comfort operation", "Comfort opening"], value: "activated"),
            .init(path: ["Lights", "Daytime running lights"], value: "not activated"),
        ])
        XCTAssertEqual(b.units[1].coding, "0122A0")
        XCTAssertThrowsError(try VAGTools.parseObdElevenBackup("nothing here"))
    }

    func testVinCRC() throws {
        XCTAssertEqual(CRC16.x25(Array("123456789".utf8)), 0x906E)
        let h = String(format: "%04X", CRC16.x25(Array(mk60VIN.utf8)))
        XCTAssertEqual(try VAGTools.vinCRC(mk60VIN.lowercased()), String(h.suffix(2)) + String(h.prefix(2)))
        XCTAssertThrowsError(try VAGTools.vinCRC("WAUZZZ8P09A00257O"))
    }

    func testWriteGuard() throws {
        var raw = try XCTUnwrap(VAGTools.hexBytes(mk60Coding))
        raw[2] ^= 0x01  // a configuration byte changed without its mirror (byte 10)
        let broken = VAGTools.spaced(raw)
        XCTAssertEqual(VAGTools.codingWriteGuard(vagAddress: "03", oldHex: mk60Coding, newHex: broken, vin: nil).count, 1)
        XCTAssertEqual(VAGTools.codingWriteGuard(vagAddress: "5F", oldHex: mk60Coding, newHex: broken, vin: nil), [])
        XCTAssertEqual(VAGTools.codingWriteGuard(vagAddress: "03", oldHex: "0102", newHex: "0103", vin: nil), [])

        let otherCar = VAGTools.spaced(try VAGTools.mk60Build(mk60Coding, vin: "WAUZZZ8P09A002574"))
        XCTAssertEqual(VAGTools.codingWriteGuard(vagAddress: "03", oldHex: mk60Coding, newHex: otherCar, vin: mk60VIN).count, 1)
        XCTAssertEqual(VAGTools.codingWriteGuard(vagAddress: "03", oldHex: mk60Coding, newHex: otherCar, vin: nil), [])

        XCTAssertEqual(VAGTools.safetyCritical("713"), "ABS / ESP")
        XCTAssertNil(VAGTools.safetyCritical("773"))
    }
}
