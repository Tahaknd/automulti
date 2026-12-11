import XCTest
@testable import OpenCar

/// AUD-03: Mode 03/07/0A per responding ECU, and an unreadable answer is never a clean one.
final class OBDFaultReadTests: XCTestCase {
    private func r(_ ecu: String, _ payload: [UInt8]) -> EcuResponse { EcuResponse(source: ecu, payload: payload) }

    override func setUp() {
        _ = TestData.package
    }

    func testEachCodeKeepsItsECU() {
        let read = OBD.faultRead([
            r("7E8", [0x43, 0x02, 0x03, 0x01, 0x01, 0x71]),   // P0301, P0171
            r("7E9", [0x43, 0x01, 0x07, 0x00]),               // P0700
        ], kind: .stored)
        XCTAssertEqual(read.faults, [OBDFault(code: "P0301", ecu: "7E8"), OBDFault(code: "P0171", ecu: "7E8"),
                                     OBDFault(code: "P0700", ecu: "7E9")])
        XCTAssertEqual(read.answered, ["7E8", "7E9"])
        XCTAssertEqual(read.codes, ["P0301", "P0171", "P0700"])
        XCTAssertEqual(read.ecus(reporting: "P0700"), ["7E9"])
        XCTAssertTrue(read.problems.isEmpty)
        XCTAssertFalse(read.undecodable)
    }

    func testTheSameCodeFromTwoECUsIsOneCodeWithTwoSources() {
        let read = OBD.faultRead([
            r("7E8", [0x47, 0x01, 0xC1, 0x00]),   // U0100
            r("7E9", [0x47, 0x01, 0xC1, 0x00]),
        ], kind: .pending)
        XCTAssertEqual(read.codes, ["U0100"])
        XCTAssertEqual(read.ecus(reporting: "U0100"), ["7E8", "7E9"])
        XCTAssertEqual(read.faults.count, 2)
    }

    func testAnEmptyAnswerIsAnAnswer() {
        let read = OBD.faultRead([r("7E8", [0x43, 0x00])], kind: .stored)
        XCTAssertEqual(read.answered, ["7E8"])
        XCTAssertTrue(read.codes.isEmpty)
        XCTAssertFalse(read.undecodable)
    }

    /// One ECU answers, the other refuses: the codes stand and the refusal is reported beside them.
    func testADecodeFailureIsSurfacedBesideTheAnswers() {
        let read = OBD.faultRead([
            r("7E8", [0x4A, 0x01, 0x04, 0x20]),   // P0420
            r("7E9", [0x7F, 0x0A, 0x11]),
        ], kind: .permanent)
        XCTAssertEqual(read.codes, ["P0420"])
        XCTAssertEqual(read.problems.count, 1)
        XCTAssertEqual(read.problems.first?.ecu, "7E9")
        XCTAssertTrue(read.problems.first?.message.contains("NRC 11") ?? false)
        XCTAssertFalse(read.undecodable)
    }

    /// Nobody's answer could be read: this must not become "answered, zero codes".
    func testNothingDecodableIsNotAZeroCount() {
        let read = OBD.faultRead([r("7E8", [0x7F, 0x03, 0x11]), r("7E9", [0x41, 0x0C, 0x00, 0x00])], kind: .stored)
        XCTAssertTrue(read.undecodable)
        XCTAssertTrue(read.answered.isEmpty)
        XCTAssertEqual(read.problems.map(\.ecu), ["7E8", "7E9"])
        XCTAssertTrue(read.problemText.contains("7E8: NRC 11"))
    }

    func testNoResponsesIsNeitherAnsweredNorUndecodable() {
        let read = OBD.faultRead([], kind: .stored)
        XCTAssertTrue(read.answered.isEmpty)
        XCTAssertFalse(read.undecodable)
    }

    func testAnswerToAnotherKindIsAProblem() {
        // A Mode 07 frame is not an answer to Mode 03.
        let read = OBD.faultRead([r("7E8", [0x47, 0x01, 0x03, 0x01])], kind: .stored)
        XCTAssertTrue(read.undecodable)
    }

    /// K-line and J1850 (AUD-37): no count byte, three pairs per message padded with zeros, and an ECU
    /// with more than three codes sends several messages. Read as CAN, the first pair was taken for a count.
    func testNonCANAnswersCarryNoCountByte() {
        var kline = ElmReply.Settings(); kline.can = false
        let block = "48 6B 10 43 01 33 03 01 04 20 AE\r48 6B 10 43 01 71 00 00 00 00 78\r48 6B 18 43 00 00 00 00 00 00 0E\r\r>"
        let parsed = ElmReply.parse(block, request: "03", settings: kline, errors: TestData.package.elmErrors)
        XCTAssertEqual(parsed.messages.map(\.source), ["10", "10", "18"])

        let read = OBD.faultRead(parsed.messages, kind: .stored, can: false)
        XCTAssertEqual(read.codes, ["P0133", "P0301", "P0420", "P0171"])
        XCTAssertEqual(read.answered, ["10", "18"], "the second ECU answered: no codes")
        XCTAssertEqual(read.ecus(reporting: "P0171"), ["10"])
        XCTAssertTrue(read.problems.isEmpty)

        // The same bytes read the CAN way lose the first code to the count and keep one pair.
        XCTAssertEqual(try OBD.dtcs([0x43, 0x01, 0x33, 0x03, 0x01, 0x04, 0x20], kind: .stored, can: true), ["P3303"])
        XCTAssertEqual(try OBD.dtcs([0x43, 0x01, 0x33, 0x03, 0x01, 0x04, 0x20], kind: .stored, can: false), ["P0133", "P0301", "P0420"])
    }
}
