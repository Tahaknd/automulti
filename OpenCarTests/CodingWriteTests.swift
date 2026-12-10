import XCTest
@testable import OpenCar

/// The pure rules of a Pro-mode DID write (`CodingWrite`) and the write journal: the same refusals as the
/// desktop's `CodingSession.write_coding` / `write_adaptation`. Run outside Xcode as a scratch Swift program.
final class CodingWriteTests: XCTestCase {
    func testLoginKeyAddsTheCodeAtTheSeedWidth() {
        XCTAssertEqual(CodingWrite.loginKey(seed: [0x12, 0x34], code: 0x0001), [0x12, 0x35])
        XCTAssertEqual(CodingWrite.loginKey(seed: [0xFF, 0xFF], code: 1), [0x00, 0x00])  // wraps at the width
        XCTAssertEqual(CodingWrite.loginKey(seed: [0x00, 0x00, 0x00, 0x10], code: 20103), [0x00, 0x00, 0x4E, 0x97])
        XCTAssertEqual(CodingWrite.loginKey(seed: [0x01, 0xFF], code: 0x01), [0x02, 0x00])  // carry
    }

    func testRefusals() throws {
        XCTAssertThrowsError(try CodingWrite.shouldWrite(current: [1, 2], expected: [1, 3], new: [1, 4])) {
            XCTAssertEqual($0 as? CodingWrite.Refusal, .stale)
        }
        XCTAssertThrowsError(try CodingWrite.shouldWrite(current: [1, 2], expected: nil, new: [1, 2, 3])) {
            XCTAssertEqual($0 as? CodingWrite.Refusal, .length(new: 3, old: 2))
        }
        XCTAssertFalse(try CodingWrite.shouldWrite(current: [1, 2], expected: [1, 2], new: [1, 2]))
        XCTAssertTrue(try CodingWrite.shouldWrite(current: [1, 2], expected: [1, 2], new: [1, 3]))
    }

    func testBitsRequestsAndDiff() {
        XCTAssertEqual(CodingWrite.setBit([0x00, 0x10], byte: 1, bit: 0, on: true), [0x00, 0x11])
        XCTAssertEqual(CodingWrite.setBit([0x00, 0x11], byte: 1, bit: 4, on: false), [0x00, 0x01])
        XCTAssertEqual(CodingWrite.setBit([0x00], byte: 3, bit: 0, on: true), [0x00])  // out of range: unchanged
        XCTAssertEqual(CodingWrite.writeRequest(did: 0x0600, value: [0xAA]), [0x2E, 0x06, 0x00, 0xAA])
        XCTAssertFalse(WritePolicy.mayApprove(CodingWrite.writeRequest(did: 0x0600, value: [1]), pro: false))
        XCTAssertTrue(WritePolicy.mayApprove(CodingWrite.writeRequest(did: 0x0600, value: [1]), pro: true))
        let d = CodingWrite.diff([1, 2, 3], [1, 9, 3])
        XCTAssertEqual(d.count, 1)
        XCTAssertEqual(d.first?.byte, 1)
        XCTAssertEqual(d.first?.to, 9)
    }

    func testDecisiveSkipsResponsePending() {
        let r = [EcuResponse(source: "77E", payload: [0x7F, 0x2E, 0x78]), EcuResponse(source: "77E", payload: [0x6E, 0x06, 0x00]),
                 EcuResponse(source: "7E8", payload: [0x41, 0x00])]
        XCTAssertEqual(CodingWrite.decisive(r, from: "77e"), [0x6E, 0x06, 0x00])
        XCTAssertEqual(CodingWrite.nrc([0x7F, 0x2E, 0x33]), 0x33)
        XCTAssertNil(CodingWrite.nrc([0x6E, 0x06, 0x00]))
        let res = CodingWrite.Result(unchanged: false, old: [1], new: [2], readback: [2])
        XCTAssertTrue(res.verified)
    }

    func testJournalKeepsTheBackupAndMarksUndo() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wj-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var j = WriteJournal(url: url)
        let first = WriteJournal.Entry(req: "714", resp: "77E", module: "Dash", did: "0600", oldHex: "01", newHex: "02")
        try j.begin(first)
        j.finish(first.id, verified: true)
        let undo = WriteJournal.Entry(req: "714", resp: "77E", module: "Dash", did: "0600", oldHex: "02", newHex: "01",
                                      undoOf: first.id)
        try j.begin(undo)
        j.finish(undo.id, verified: true)
        let again = WriteJournal(url: url)  // persisted
        XCTAssertEqual(again.entries.count, 2)
        XCTAssertEqual(again.entries.first { $0.id == first.id }?.undone, true)
        XCTAssertEqual(again.forModule("714").count, 2)
        XCTAssertTrue(again.forModule("715").isEmpty)
    }
}
