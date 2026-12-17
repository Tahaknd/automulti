import XCTest
@testable import OpenCar

/// Broadcast CAN listening: the package's vectors (`vectors/can_signals.json`), the same ones the desktop's
/// `tests/test_can_listen.py` runs through the reference (`tools/can_signals.py`); the windowed census; the line
/// parser for `ATMA` output.
final class CANSignalsTests: XCTestCase {
    private var docs: [String: CANSignals.Catalogue] { CANSignals.catalogues(TestData.package) }

    private func vectors() throws -> [String: Any] {
        let url = TestData.vectorRoot.appendingPathComponent("vectors/can_signals.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= 1e-9 * max(1.0, abs(b)) }

    func testDecodeVectors() throws {
        let all = try XCTUnwrap(try vectors()["vectors"] as? [[String: Any]])
        XCTAssertFalse(all.isEmpty)
        for v in all {
            let doc = try XCTUnwrap(docs[v["file"] as? String ?? ""])
            let msg = try XCTUnwrap(doc.messages.first { $0.id == v["id"] as? String })
            let sig = try XCTUnwrap(msg.signals.first { $0.name == v["signal"] as? String })
            let got = try XCTUnwrap(CANSignals.decode(sig, FWFingerprint.hexBytes(v["data"] as? String ?? "")))
            XCTAssertTrue(close(got, (v["expect"] as? NSNumber)?.doubleValue ?? .nan), "\(v)")
        }
    }

    func testMatchAndFrameVectors() throws {
        let all = try XCTUnwrap(try vectors()["match"] as? [[String: Any]])
        for v in all {
            let note = v["note"] as? String ?? "?"
            let expect = try XCTUnwrap(v["expect"] as? [String: Any], note)
            if let frames = v["frames"] as? [String: String] {
                let doc = try XCTUnwrap(docs[v["file"] as? String ?? ""], note)
                let rows = CANSignals.decodeFrames(doc, frames.mapValues(FWFingerprint.hexBytes))
                let want = try XCTUnwrap(expect["rows"] as? [[String: Any]], note)
                XCTAssertEqual(rows.count, want.count, note)
                for (r, w) in zip(rows, want) {
                    XCTAssertEqual(r.id, w["id"] as? String, note)
                    XCTAssertEqual(r.message, w["message"] as? String, note)
                    XCTAssertEqual(r.signal, w["signal"] as? String, note)
                    XCTAssertEqual(r.unit, w["unit"] as? String, note)
                    XCTAssertEqual(r.text, w["text"] as? String, note)
                    XCTAssertTrue(close(r.value, (w["value"] as? NSNumber)?.doubleValue ?? .nan), note)
                }
                continue
            }
            let observed = (v["observed"] as? [[String: Any]] ?? []).map {
                CANSignals.Observed(id: $0["id"] as? String ?? "", dlc: $0["dlc"] as? Int)
            }
            let m = CANSignals.match(docs, observed: observed, brand: v["brand"] as? String)
            XCTAssertEqual(m.status.rawValue, expect["status"] as? String, note)
            XCTAssertEqual(m.best, expect["best"] as? String, note)
            if let first = expect["first"] as? [String: Any] {
                let c = try XCTUnwrap(m.candidates.first, note)
                XCTAssertEqual(c.file, first["file"] as? String, note)
                XCTAssertEqual(c.hits, first["hits"] as? Int, note)
                XCTAssertEqual(c.brand, first["brand"] as? Bool, note)
            } else {
                XCTAssertTrue(m.candidates.isEmpty, note)
            }
        }
    }

    func testWindows() {
        XCTAssertEqual(CANSignals.firstWindows(headerLen: 3).map(\.start), [0, 0x100, 0x200, 0x300, 0x400, 0x500, 0x600, 0x700])
        XCTAssertTrue(CANSignals.filterMask(start: 0x7C0, size: 0x10, headerLen: 3) == (0x7C0, 0x7F0))
    }

    func testCensusSplitsABusyWindow() async throws {
        let doc = try XCTUnwrap(docs["toyota_prius_2010_pt"])
        let bus = Dictionary(uniqueKeysWithValues: doc.messages.map { ($0.id, (1...max($0.length, 1)).map { UInt8($0) }) })
        let c = try await CANSignals.census(headerLen: 3) { filter, mask in
            let got = bus.filter { (Int($0.key, radix: 16) ?? 0) & mask == filter }.sorted { $0.key < $1.key }
            return (got.prefix(4).map { ($0.key, $0.value) }, got.count > 4)
        }
        XCTAssertGreaterThan(c.windows, 8)
        XCTAssertGreaterThan(c.overflowed, 0)
        let r = CANSignals.read(c, brand: "toyota", package: TestData.package)
        XCTAssertEqual(r.match.status, .matched)
        XCTAssertFalse(r.rows.isEmpty)
    }

    func testFrameLines() {
        XCTAssertTrue(CANSignals.frame("1C4 0102", headerLen: 3)! == ("1C4", [1, 2]))
        XCTAssertNil(CANSignals.frame("0AA1A2B3C4D5E6F708", headerLen: 3))  // a cut line: odd hex
        XCTAssertNil(CANSignals.frame("SEARCHING...", headerLen: 3))
        XCTAssertTrue(CANSignals.frame("18FEF100FF", headerLen: 8)! == ("18FEF100", [0xFF]))
    }
}
