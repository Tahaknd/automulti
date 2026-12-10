import Foundation
import XCTest
@testable import OpenCar

/// The BMW D-CAN scan decoders, CVN/CALID decoding and the VIN model year, against bytes from the owner's
/// G20 320i (2021) as the iOS app captured them on 2026-12-10.
final class BMWScanTests: XCTestCase {
    /// Module 0x01's answer to 19 02 FF: 139 bytes over 24 frames, extended addressing (F1 first).
    let faultReply = "601F1108B59027F02FF 601F1210150C94BFF50 601F122020100400201 601F123084002010B40 601F12402010D40C954 601F1253250C9543450 601F126930BD150930A 601F1271150930A9050 601F128930A8F50930A 601F1295D50930A9150 601F12A930A8E50930B 601F12B0250930AB950 601F12CC9543350930A 601F12DB750930A9350 601F12EC9543550930B 601F12F9B50930B9C50 601F120930A5350930B 601F1218C50930BC850 601F122C94D0050C954 601F1231C50C9541D50 601F124C9550450C955 601F1250550930A8D50 601F126C9542850930C 601F1272D50FFFFFFFF"

    func testFaultMemoryKeepsOnlyRealFaults() throws {
        let lines = faultReply.split(separator: " ").map(String.init)
        let rs = try Elm327.parseCanReply(lines, headerLen: 3, extRx: 0xF1)
        XCTAssertEqual(rs.first?.payload.count, 0x8B)
        let f = BMWScan.faults(rs)
        XCTAssertTrue(f.read)
        XCTAssertEqual(f.records, 34)
        XCTAssertTrue(f.faults.isEmpty, "every record is 'test not completed' (40/50) or clear: no faults")
    }

    func testFaultBits() {
        XCTAssertTrue(BMWScan.isFault(DTCStatus(raw: 0x09)))   // failed + confirmed
        XCTAssertTrue(BMWScan.isFault(DTCStatus(raw: 0x24)))   // pending + failed since clear
        XCTAssertFalse(BMWScan.isFault(DTCStatus(raw: 0x50)))  // not completed (since clear / this cycle)
        XCTAssertFalse(BMWScan.isFault(DTCStatus(raw: 0x40)))
    }

    func testIdentification() {
        XCTAssertNil(BMWScan.ident(.vin, .positive(Array("00000000000000000".utf8))), "zeros = not stored")
        XCTAssertEqual(BMWScan.ident(.manufactured, .positive([0x20, 0x11, 0x05])), "2020-11-05")
        XCTAssertEqual(BMWScan.ident(.supplier, .positive([0x00, 0x00, 0x17])), "000017")
        let refusal = try? Elm327.parseCanReply(["601F1037F2231"], headerLen: 3, extRx: 0xF1)
        XCTAssertEqual(BMWScan.classify(refusal ?? [], did: .serial), .negative(0x31))
        XCTAssertEqual(BMWScan.addresses.count, 238)
        XCTAssertFalse(BMWScan.addresses.contains(0xDF))
    }

    func testCVNIsHexAndEveryOneIsKept() throws {
        let ecm = try Elm327.parseCanReply(["7E8074906018AA00540"], headerLen: 3)
        XCTAssertEqual(try OBD.cvns(ecm[0].payload), ["8AA00540"])  // read as text this was "@"
        let bscm = try Elm327.parseCanReply(["7EF100F490603B62E48", "7EF215D812B4AC2A83A", "7EF2214E5FFFFFFFFFF"], headerLen: 3)
        XCTAssertEqual(try OBD.cvns(bscm[0].payload), ["B62E485D", "812B4AC2", "A83A14E5"])
        let cal = try Elm327.parseCanReply(["7E81013490401384141", "7E82130303534300000", "7E82200000000000000"], headerLen: 3)
        XCTAssertEqual(try OBD.calibrationIDs(cal[0].payload), ["8AA00540"])
    }

    func testModelYearFromVIN() {
        XCTAssertEqual(VehicleID.statedModelYear("WBA5F5108MF000000"), 2021)
        XCTAssertEqual(VehicleID.statedModelYear("WAUZZZGYXRA000000"), 2024)
        XCTAssertNil(VehicleID.statedModelYear("VF1RFB00000000000"))
    }

    func testAdapterGivesUpBeforeWeDo() {
        for t in [0.25, 0.5, 0.6, 1.5, 5.0] {
            let elm = Double(Int(Elm327Adapter.elmTimeoutHex(t), radix: 16)!) * 0.004
            XCTAssertGreaterThan(Elm327Adapter.readTimeout(forElm: t), elm + 1.0)
        }
    }
}
