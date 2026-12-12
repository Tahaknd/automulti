import XCTest
@testable import OpenCar

/// The golden vectors of the SAE J1979-2 / J1979-3 / J1979-DA based files: `vectors/obd_on_uds.json`,
/// `zev_on_uds.json`, `mode09_infotypes.json` and `j1979_da_tables.json`, run through `DataDecode`'s port
/// of `obd_decode.py`. Results are turned into the reference decoder's JSON shape and compared as such.
final class UDSVectorTests: XCTestCase {
    private var pack: DataPackage { TestData.package }

    /// The vectors carry the reference decoder's English text, and the package now holds a Turkish name
    /// beside every English one. `DataDecode` picks per language at decode time, so on a Turkish device
    /// these comparisons would be English against Turkish — a failure that says nothing about decoding.
    /// Pinned here rather than in the vectors: what is being checked is the arithmetic, not the wording.
    override func setUp() { AppLanguage.forced = false }
    override func tearDown() { AppLanguage.forced = nil }

    private func bytes(_ text: String) -> [UInt8] { TestData.bytes(text.replacingOccurrences(of: " ", with: "")) }
    private func hex(_ b: [UInt8]) -> String { Bytes.hex(b).uppercased() }
    private func did(_ d: UInt16) -> String { String(format: "%04X", d) }

    // MARK: - The reference decoder's JSON shape

    private func json(_ d: DataDecode.UDSDTC) -> [String: Any] {
        var out: [String: Any] = ["code": d.code, "raw": d.raw, "status": Int(d.status)]
        if let s = d.severity { out["severity"] = Int(s) }
        return out
    }

    private func json(_ l: DataDecode.DTCList) -> [String: Any] {
        var out: [String: Any] = ["subfunction": Int(l.subfunction), "status_availability": Int(l.statusAvailability),
                                  "dtcs": l.dtcs.map(json)]
        if let v = l.functionalGroup { out["functional_group"] = Int(v) }
        if let v = l.severityAvailability { out["severity_availability"] = Int(v) }
        if let v = l.format { out["format"] = Int(v) }
        if let v = l.readinessGroup { out["readiness_group"] = Int(v) }
        if let v = l.record { out["record"] = Int(v) }
        return out
    }

    private func json(_ items: [DataDecode.DIDData]) -> [[String: Any]] {
        items.map { ["did": did($0.did), "data": hex($0.data)] }
    }

    private func fieldsJSON(_ values: [DataDecode.Value]) -> [String: Any] {
        Dictionary(uniqueKeysWithValues: values.map { ($0.key, ($0.text as Any?) ?? ($0.number as Any)) })
    }

    /// Runs one `decoder` vector; nil result with the error kind when it throws.
    private func run(_ v: [String: Any]) throws -> (Any?, String?) {
        let name = try XCTUnwrap(v["decoder"] as? String)
        let response = bytes(try XCTUnwrap(v["response"] as? String))
        let args = v["args"] as? [String: Any] ?? [:]
        let lengths = Dictionary(uniqueKeysWithValues: ((args["did_lengths"] as? [String: Int]) ?? [:]).compactMap { k, n in
            UInt16(k, radix: 16).map { ($0, n) }
        })
        do {
            switch name {
            case "uds_dtc_list":
                return (json(try DataDecode.udsDTCList(response)), nil)
            case "uds_read_dids":
                return (json(try DataDecode.udsReadDIDs(response, didLengths: lengths)), nil)
            case "uds_snapshots":
                let s = try DataDecode.udsSnapshots(response, didLengths: lengths)
                var out = json(s.dtc)
                out["records"] = s.records.map { ["record": Int($0.record), "dids": json($0.dids)] as [String: Any] }
                return (out, nil)
            case "uds_test_results":
                let r = try DataDecode.udsTestResults(response)
                return (["mid": Int(r.mid), "tests": r.tests.map { t -> [String: Any] in
                    ["tid": Int(t.tid), "uasid": Int(t.uasid), "signed": t.signed, "value": t.value, "min": t.min,
                     "max": t.max, "completed": t.completed, "passed": t.passed.map { $0 as Any } ?? NSNull()]
                }] as [String: Any], nil)
            case "uds_extended_data":
                let record = (args["record"] as? String).flatMap { UInt8($0, radix: 16) }.flatMap { pack.obdTables?.record($0) }
                if args["record"] != nil { XCTAssertNotNil(record, "record \(args["record"] ?? "") is in the tables") }
                let e = try DataDecode.udsExtendedData(response, record: record?.fields)
                var out = json(e.dtc)
                out["record"] = Int(e.record)
                out["data"] = hex(e.data)
                if let results = e.results {
                    out["results"] = results.map { ["uasid": $0.uasid, "value": $0.value, "min": $0.min, "max": $0.max] }
                }
                if let fields = e.fields { out["fields"] = fieldsJSON(fields) }
                return (out, nil)
            default:
                XCTFail("unknown decoder \(name)")
                return (nil, nil)
            }
        } catch DataDecode.LayoutError.insufficientData {
            return (nil, "insufficient_data")
        } catch DataDecode.LayoutError.invalid {
            return (nil, "invalid")
        }
    }

    /// JSON equality with the validator's tolerance for numbers.
    private func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (is NSNull, is NSNull): return true
        case (let x as [String: Any], let y as [String: Any]):
            return Set(x.keys) == Set(y.keys) && x.allSatisfy { same($0.value, y[$0.key]) }
        case (let x as [Any], let y as [Any]):
            return x.count == y.count && zip(x, y).allSatisfy { same($0, $1) }
        case (let x as String, let y as String): return x == y
        case (let x as Bool, let y as NSNumber) where CFGetTypeID(y) == CFBooleanGetTypeID(): return x == y.boolValue
        case (let x as NSNumber, let y as NSNumber):
            if CFGetTypeID(x) == CFBooleanGetTypeID() || CFGetTypeID(y) == CFBooleanGetTypeID() {
                return CFGetTypeID(x) == CFGetTypeID(y) && x.boolValue == y.boolValue
            }
            return TestData.close(x.doubleValue, y.doubleValue)
        default: return false
        }
    }

    // MARK: - DID vectors

    /// `expect` lists exactly the fields that come out: a number, a string (label or text) or
    /// `{value, flags}`.
    private func check(_ got: [DataDecode.Value], _ want: [String: Any], _ tag: String) {
        XCTAssertEqual(Set(got.map(\.key)), Set(want.keys), tag)
        for value in got {
            guard let expected = want[value.key] else { continue }
            if let object = expected as? [String: Any] {
                if let flags = object["flags"] as? [String] { XCTAssertEqual(value.flags, flags, "\(tag) \(value.key)") }
                if let n = TestData.number(object["value"]) {
                    XCTAssertTrue(value.number.map { TestData.close($0, n) } ?? false, "\(tag) \(value.key)")
                }
                if object.keys.contains("label") { XCTAssertEqual(value.label, object["label"] as? String, "\(tag) \(value.key)") }
            } else if let text = expected as? String {
                XCTAssertEqual(value.text ?? value.label, text, "\(tag) \(value.key)")
            } else if let n = TestData.number(expected) {
                XCTAssertTrue(value.number.map { TestData.close($0, n) } ?? false,
                              "\(tag) \(value.key): \(String(describing: value.number)), want \(n)")
            } else {
                XCTFail("\(tag) \(value.key): unreadable expectation")
            }
        }
    }

    private func runDID(_ v: [String: Any], zev: Bool) throws {
        let idText = try XCTUnwrap(v["did"] as? String)
        let id = try XCTUnwrap(UInt16(idText, radix: 16))
        let data = bytes(try XCTUnwrap(v["data"] as? String))
        let tag = "DID \(idText) \(v["data"] ?? "")"
        let def = try XCTUnwrap((zev ? pack.zevOnUds?.dids.items.first { $0.id == id } : nil) ?? pack.udsDID(id), tag)
        if let supported = v["expect_supported"] as? [String] {
            XCTAssertEqual(def.decoder, "uds_supported_dids", tag)
            XCTAssertEqual(DataDecode.udsSupportedDIDs(data, did: id).map(did), supported, tag)
            return
        }
        let want = try XCTUnwrap(v["expect"] as? [String: Any], tag)
        if let pid = def.pid {
            check(try DataDecode.decodeFields(try XCTUnwrap(pack.pid(pid), tag), data), want, tag)
        } else if let it = def.infotype {
            let info = try XCTUnwrap(pack.infoType(it), tag)
            check(try DataDecode.infoTypeRecords(info.fields, itemBytes: info.itemBytes, data).first ?? [], want, tag)
        } else {
            check(try DataDecode.decodeFields(def.fields, data), want, tag)
        }
    }

    private func runFile(_ name: String, zev: Bool) throws -> Int {
        var count = 0
        for v in try TestData.vectors(name) {
            count += 1
            if v["did"] != nil { try runDID(v, zev: zev); continue }
            let tag = "\(v["decoder"] ?? "") \(v["response"] ?? "")"
            let (got, error) = try run(v)
            if let wanted = v["error"] as? String {
                XCTAssertEqual(error, wanted, tag)
            } else {
                XCTAssertNil(error, tag)
                XCTAssertTrue(same(got, v["expect"]), "\(tag): got \(String(describing: got)), want \(v["expect"] ?? "")")
            }
        }
        return count
    }

    func testOBDonUDSVectors() throws {
        XCTAssertEqual(try runFile("obd_on_uds", zev: false), 59)
    }

    func testZEVonUDSVectors() throws {
        XCTAssertEqual(try runFile("zev_on_uds", zev: true), 45)
    }

    func testMode09InfoTypeVectors() throws {
        let vectors = try TestData.vectors("mode09_infotypes")
        XCTAssertEqual(vectors.count, 25)
        for v in vectors {
            let idText = try XCTUnwrap(v["infotype"] as? String)
            let info = try XCTUnwrap(pack.infoType(try XCTUnwrap(UInt8(idText, radix: 16))), idText)
            let data = bytes(try XCTUnwrap(v["data"] as? String))
            let records = try DataDecode.infoTypeRecords(info.fields, itemBytes: info.itemBytes, data)
            let tag = "InfoType \(idText) \(v["data"] ?? "")"
            if let items = v["expect_items"] as? [[String: Any]] {
                XCTAssertEqual(records.count, items.count, tag)
                for (got, want) in zip(records, items) { check(got, want, tag) }
            } else {
                XCTAssertEqual(records.count, 1, tag)
                check(records.first ?? [], try XCTUnwrap(v["expect"] as? [String: Any], tag), tag)
            }
        }
    }

    func testExtendedDataRecordVectors() throws {
        let vectors = try TestData.vectors("j1979_da_tables")
        XCTAssertEqual(vectors.count, 8)
        for v in vectors {
            let idText = try XCTUnwrap(v["record"] as? String)
            let record = try XCTUnwrap(pack.obdTables?.record(try XCTUnwrap(UInt8(idText, radix: 16))), idText)
            check(try DataDecode.decodeFields(record.fields, bytes(try XCTUnwrap(v["data"] as? String))),
                  try XCTUnwrap(v["expect"] as? [String: Any]), "record \(idText)")
        }
    }

    /// Every DID with fields of both files has a vector, as the files promise (`require_full_coverage`).
    func testEveryUDSDIDWithFieldsHasAVector() throws {
        for (name, file) in [("obd_on_uds", pack.obdOnUds?.dids.items ?? []), ("zev_on_uds", pack.zevOnUds?.dids.items ?? [])] {
            let covered = Set(try TestData.vectors(name).compactMap { ($0["did"] as? String).flatMap { UInt16($0, radix: 16) } })
            for d in file where !d.fields.isEmpty {
                XCTAssertTrue(covered.contains(d.id), "\(name): no vector for \(did(d.id))")
            }
        }
        XCTAssertGreaterThan(pack.zevOnUds?.dids.items.count ?? 0, 80)
        XCTAssertEqual(pack.obdOnUds?.dids.items.count, 27)
    }
}
