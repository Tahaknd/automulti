import XCTest
@testable import OpenCar

/// ISO 14229-1 identification DIDs and the DTC snapshot (19 04): the same cases as the desktop engine's
/// `tests/test_uds_ident.py`. Run outside Xcode as a scratch Swift program (`swiftc` on the Core sources).
final class UDSIdentTests: XCTestCase {
    private let dtc: [UInt8] = [0x48, 0x12, 0x34]

    func testDates() {
        XCTAssertEqual(UDSIdent.decodeDate([0x21, 0x03, 0x15]), "2021-03-15")
        XCTAssertEqual(UDSIdent.decodeDate([0x20, 0x19, 0x12, 0x01]), "2019-12-01")
        XCTAssertNil(UDSIdent.decodeDate([0x21, 0x13, 0x15]))  // month 13
        XCTAssertNil(UDSIdent.decodeDate([0xAB, 0x01, 0x01]))  // not BCD
    }

    func testDecode() {
        XCTAssertEqual(UDSIdent.decode(0xF186, [0x01]), "1")
        XCTAssertEqual(UDSIdent.decode(0xF199, [0x22, 0x07, 0x04]), "2022-07-04")
        XCTAssertEqual(UDSIdent.decode(0xF187, Array("5WA907530AB ".utf8) + [0]), "5WA907530AB")
        XCTAssertNil(UDSIdent.decode(0xF190, Array(repeating: 0x30, count: 17)))
        XCTAssertEqual(UDSIdent.decode(0xF183, Array("ABCD".utf8)), "41424344")  // fingerprints stay hex
        XCTAssertEqual(UDSIdent.decode(0xF18A, [0x00, 0x12]), "0012")
        XCTAssertEqual(UDSIdent.dids.count, 31)
        XCTAssertEqual(UDSIdent.entry(0x1234, [1]).label(turkish: false), "DID 1234")
        XCTAssertEqual(UDSIdent.entry(0xF195, Array("0123".utf8)).label(turkish: true), "Tedarikçi ECU yazılım sürümü")
    }

    func testPositiveAnswerIsPicked() {
        let r = [EcuResponse(source: "748", payload: [0x7F, 0x22, 0x78]),
                 EcuResponse(source: "748", payload: [0x62, 0xF1, 0x8C] + Array("SN1".utf8))]
        XCTAssertEqual(UDSIdent.data(r, did: 0xF18C), Array("SN1".utf8))
        XCTAssertNil(UDSIdent.data(r, did: 0xF190))
    }

    func testSnapshot() {
        let p: [UInt8] = [0x59, 0x04] + dtc + [0x09, 0x01, 0x01, 0xDD, 0x01, 0x00, 0x2A]
        let s = FaultSnapshot.parse(p, dtc: dtc)
        XCTAssertEqual(s?.record, 1)
        XCTAssertEqual(s?.identifiers, 1)
        XCTAssertEqual(s?.firstDID, "DD01")
        XCTAssertEqual(s?.data, [0x00, 0x2A])
        XCTAssertEqual(s?.summary, "DID DD01 = 00 2A")
        XCTAssertEqual(FaultSnapshot.parse([0x59, 0x04] + dtc + [0x09], dtc: dtc)?.records, 0)
        XCTAssertNil(FaultSnapshot.parse([0x7F, 0x19, 0x31], dtc: dtc))
        XCTAssertNil(FaultSnapshot.parse([0x59, 0x04, 0, 0, 1, 9], dtc: dtc))  // another fault's snapshot
        XCTAssertEqual(FaultSnapshot.request(dtc: dtc), [0x19, 0x04, 0x48, 0x12, 0x34, 0xFF])
        XCTAssertTrue(VAGScan.isReadOnly(FaultSnapshot.request(dtc: dtc)))
        XCTAssertTrue(UDSIdent.dids.allSatisfy { VAGScan.isReadOnly(UDSIdent.request($0.0)) })
    }

    func testSharedSnapshotKeys() throws {
        let snap = SharePayload.ModuleDTC.Snapshot(record: 1, identifiers: 1, firstDID: "DD01", raw: "01 01 DD 01 00 2A")
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snap)) as? [String: Any]
        XCTAssertEqual(Set(json?.keys.map { $0 } ?? []), ["record", "identifiers", "first_did", "raw"])
    }
}
