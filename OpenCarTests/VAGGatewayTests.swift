import XCTest
@testable import OpenCar

/// Gateway installation list — Bitwerk VAGKit's round-trip vector, the same as the desktop's
/// tests/test_write_hardening.py. Also run outside Xcode with `swiftc` and an XCTest shim.
final class VAGGatewayTests: XCTestCase {
    func testInstallationListCodec() {
        // Bit n is request id 0x710 + n (the reading an Audi A3 8Y's list supports, see `VAGGateway`);
        // the bits for 776 / 777 are the engine and gearbox.
        let ids = [0x710, 0x712, 0x713, 0x714, 0x715, 0x746, 0x74A, 0x74B, 0x767, 0x773, 0x7E0, 0x7E1]
        XCTAssertEqual(VAGGateway.decode(VAGGateway.encode(ids)), ids)
        XCTAssertEqual(VAGGateway.decode([0x01]), [0x710])
        XCTAssertEqual(VAGGateway.decode([0x00, 0x80]), [0x71F])
        XCTAssertEqual(VAGGateway.encode([0x70A, 0x70E]), [UInt8](repeating: 0, count: 24), "below 710: the list cannot name them")
        XCTAssertEqual(VAGGateway.responseID(0x710), 0x77A)
        XCTAssertEqual(VAGGateway.responseID(0x7E1), 0x7E9)
        XCTAssertNil(VAGGateway.responseID(0x7A0))
    }

    func testPlanNamesKnownAndSkipsUnaddressable() {
        let abs = VAGModule(req: "713", resp: "77D", vagAddress: "03", name: "ABS / ESP brakes",
                            nameTR: "ABS / ESP", obdRange: false)
        let plan = VAGGateway.plan(listed: [0x700, 0x713, 0x776, 0x790], catalog: [abs])
        XCTAssertEqual(plan.map(\.req), ["7E0", "7E1", "710", "713", "790"])
        XCTAssertEqual(plan[3].name, "ABS / ESP brakes")
        XCTAssertEqual(plan[4].resp, "7FA")
    }

    func testListedFromGatewayAnswers() {
        let bitmap = VAGGateway.encode([0x713, 0x715])
        let positive = [EcuResponse(source: "77A", payload: [0x62, 0x2A, 0x26] + bitmap)]
        XCTAssertEqual(VAGGateway.listed(from: [positive, []]), [0x713, 0x715])
        // 2A26 refused, 04A3 answers: the fallback is used.
        let refused = [EcuResponse(source: "77A", payload: [0x7F, 0x22, 0x31])]
        let fallback = [EcuResponse(source: "77A", payload: [0x62, 0x04, 0xA3] + bitmap)]
        XCTAssertEqual(VAGGateway.listed(from: [refused, fallback]), [0x713, 0x715])
        XCTAssertNil(VAGGateway.listed(from: [[], []]))
        XCTAssertNil(VAGGateway.listed(from: [[EcuResponse(source: "77A", payload: [0x62, 0x2A, 0x26, 0, 0])], []]))
    }
}
