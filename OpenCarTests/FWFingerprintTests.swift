import XCTest
@testable import OpenCar

/// Model identification from control-unit firmware: the package's vectors (`vectors/fw_fingerprints.json`), the
/// same ones the desktop's `tests/test_fw_fingerprint.py` runs through the reference matcher.
final class FWFingerprintTests: XCTestCase {
    private var files: [String: FWFingerprint.BrandFile] { FWFingerprint.brandFiles(TestData.package) }

    func testEveryBrandFileLoads() {
        XCTAssertTrue(["vag", "toyota", "hyundai_kia", "honda", "ford", "subaru", "mazda", "nissan", "chrysler"]
            .allSatisfy { files[$0] != nil })
    }

    func testGoldenVectors() throws {
        let url = TestData.vectorRoot.appendingPathComponent("vectors/fw_fingerprints.json")
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let vectors = try XCTUnwrap(doc["vectors"] as? [[String: Any]])
        XCTAssertFalse(vectors.isEmpty)
        for v in vectors {
            let note = v["note"] as? String ?? "?"
            let file = try XCTUnwrap(files[v["file"] as? String ?? ""], note)
            let obs = (v["observations"] as? [[String: Any]] ?? []).map { o in
                FWFingerprint.Observation(tx: o["tx"] as? String ?? "", sub: o["sub"] as? String,
                                          data: (o["data"] as? String).map(FWFingerprint.hexBytes), text: o["text"] as? String)
            }
            let r = FWFingerprint.match(file, obs, vin: v["vin"] as? String)
            let expect = try XCTUnwrap(v["expect"] as? [String: Any], note)
            XCTAssertEqual(r.status.rawValue, expect["status"] as? String, note)
            XCTAssertEqual(r.best, expect["best"] as? [String], note)
            if let first = expect["first"] as? [String: Any] {
                let c = try XCTUnwrap(r.candidates.first, note)
                XCTAssertEqual(c.id, first["id"] as? String, note)
                XCTAssertEqual(c.matched.map { [$0.ecu, $0.how] },
                               (first["matched"] as? [[String: String]] ?? []).map { [$0["ecu"] ?? "", $0["how"] ?? ""] }, note)
                XCTAssertEqual(c.mismatched, first["mismatched"] as? [String], note)
                XCTAssertEqual(c.vin, first["vin"] as? Bool, note)
            } else {
                XCTAssertTrue(r.candidates.isEmpty, note)
            }
        }
    }

    func testOnlySingleIdentificationReadsAreSent() {
        XCTAssertTrue(FWFingerprint.plannedReads(files["vag"]!, answered: ["7E0", "7E1"]).isEmpty)  // 22 F187 F189 F182
        let toyota = FWFingerprint.plannedReads(files["toyota"]!, answered: ["7E0", "7B0"])
        XCTAssertFalse(toyota.isEmpty)
        XCTAssertTrue(toyota.allSatisfy { ["1A8801", "0904"].contains($0.query.request) })  // 22 F181 needs 10 03
        for payload: [UInt8] in [[0x2E, 0xF1, 0x90, 0x00], [0x27, 0x01], [0x10, 0x03], [0x22, 0xF1, 0x87, 0xF1, 0x89], [0x31, 0x01, 0x02, 0x03]] {
            XCTAssertFalse(FWFingerprint.isIdentificationRead(payload))
        }
    }

    func testBrandAndAddresses() {
        XCTAssertEqual(FWFingerprint.brand(vin: "WVWZZZAUZHW000001", package: TestData.package), "vag")
        XCTAssertEqual(FWFingerprint.brand(vin: nil, manufacturer: "Hyundai Assan", package: TestData.package), "hyundai_kia")
        XCTAssertNil(FWFingerprint.brand(vin: "VF1RFB00000000000", manufacturer: "Renault", package: TestData.package))
        XCTAssertEqual(FWFingerprint.replyID("7E4", rxOffset: -0x280), "564")
        XCTAssertEqual(FWFingerprint.replyID("18DA60F1", rxOffset: 8), "18DAF160")
        XCTAssertTrue(FWFingerprint.namedModules("toyota", headerLen: 3, package: TestData.package).allSatisfy { $0.req.count == 3 })
    }
}
