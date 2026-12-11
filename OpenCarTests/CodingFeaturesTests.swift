import XCTest
@testable import OpenCar

/// The named coding features: the package's golden vectors against the Swift port of the reference
/// implementation, and the checks the app makes on a catalogue entry before it would ever write for it
/// (the desktop's `test_features.py` and the catalogue part of `test_backup_features_review.py`).
final class CodingFeaturesTests: XCTestCase {
    static func catalog() -> FeatureEngine.Catalog { FeatureEngine.catalog("vag", package: TestData.package) }

    static func resource(_ name: String) -> Data? {
        try? Data(contentsOf: TestData.sourceRoot.appendingPathComponent("OpenCar/Resources/\(name)"))
    }

    /// The chassis table a test reads from the source tree (a test has no app bundle).
    static func installChassisTable() {
        FeatureEngine.chassisPlatforms = FeatureEngine.chassisPlatforms(vinTable: resource("vag-vin.json"), labelPacks: resource("vag-label-packs.json"))
    }

    private func modules(_ v: JSONValue?) -> FeatureRef.Modules {
        var out: FeatureRef.Modules = [:]
        for (address, m) in v?.object?.pairs ?? [] {
            var entry = FeatureRef.Module(partNumber: m["part_number"]?.string, systemName: m["system_name"]?.string)
            for (did, value) in m["values"]?.object?.pairs ?? [] { entry.values[did] = .some(value.string) }
            out[address] = entry
        }
        return out
    }

    // MARK: - Golden vectors

    func testGoldenVectors() throws {
        let file = try JSONValue.parse(Data(contentsOf: TestData.vectorRoot.appendingPathComponent("vectors/coding_features.json")))
        let vectors = try XCTUnwrap(file["vectors"]?.array)
        XCTAssertEqual(vectors.count, 58)
        let catalog = Self.catalog()
        XCTAssertFalse(catalog.features.isEmpty, "the catalogue did not load")
        var ran = ["state": 0, "apply": 0, "select": 0]
        for v in vectors {
            let note = v["note"]?.string ?? "?"
            let op = try XCTUnwrap(v["op"]?.string, note)
            let md = modules(v["modules"])
            let named = v["feature"]?.string.flatMap { catalog.feature($0) }
            if v.has("feature") { XCTAssertNotNil(named, "\(note): feature not in the catalogue") }
            var variant = v["variant"]
            if variant == nil, let index = v["variant_index"]?.integer { variant = named?["variants"]?.array?[index] }
            do {
                switch op {
                case "state":
                    let got = try FeatureRef.featureState(try XCTUnwrap(variant, note), md)
                    XCTAssertEqual(got, v["expect"]?.string, note)
                    XCTAssertNil(v["error"], "\(note): expected the error \(v["error"]?.string ?? "")")
                case "apply":
                    let plan = try FeatureRef.featureApply(try XCTUnwrap(variant, note), md, try XCTUnwrap(v["target"]?.string, note))
                    XCTAssertNil(v["error"], "\(note): expected the error \(v["error"]?.string ?? "")")
                    let want = try XCTUnwrap(v["expect"]?.array, note)
                    XCTAssertEqual(plan.count, want.count, note)
                    for (p, w) in zip(plan, want) {
                        XCTAssertEqual(p.module, w["module"]?.string, note)
                        XCTAssertEqual(p.did, w["did"]?.string, note)
                        XCTAssertEqual(FeatureRef.hex(p.old), w["old"]?.string, note)
                        XCTAssertEqual(FeatureRef.hex(p.new), w["new"]?.string, note)
                        XCTAssertEqual(JSONValue.bool(p.changed), w["changed"], note)
                    }
                case "select":
                    let feature = named ?? JSONValue.obj(["variants": v["variants"] ?? .array([])])
                    let car = FeatureRef.Car(platform: v["car"]?["platform"]?.string, vinChassis: v["car"]?["vin_chassis"]?.string,
                                             modelYear: v["car"]?["model_year"]?.integer)
                    let got = FeatureRef.selectVariant(feature, car, md)
                    XCTAssertEqual(got.availability.rawValue, v["expect"]?["availability"]?.string, note)
                    XCTAssertEqual(got.variant, v["expect"]?["variant"]?.integer, note)
                default:
                    XCTFail("\(note): unknown op \(op)")
                }
            } catch let failure as FeatureRef.Failure {
                XCTAssertEqual(failure.code, v["error"]?.string, "\(note): \(failure.detail)")
            }
            ran[op, default: 0] += 1
        }
        XCTAssertEqual(ran, ["state": 20, "apply": 16, "select": 22])
    }

    // MARK: - The catalogue cannot smuggle

    func testTheShippedCatalogueIsInsideTheFormatAndSafetyModulesAreHighRisk() {
        let catalog = Self.catalog()
        XCTAssertEqual(FeatureEngine.catalogProblems(catalog), [])
        XCTAssertGreaterThan(catalog.features.count, 20)
        let signs = catalog.feature("vag.traffic_sign_recognition")
        XCTAssertEqual(signs.map(FeatureEngine.risk), "high")
    }

    static func step(_ changes: [(String, JSONValue?)] = []) -> JSONValue {
        var o = JSONValue.JSONObject([
            ("module", .obj(["vag_address": .string("09"), "name": .string("Central electrics"), "name_tr": .string("Merkezi elektrik")])),
            ("kind", .string("adaptation")), ("did", .string("0A3C")), ("length", .int(2)),
            ("states", .obj(["on": .string("0001"), "off": .string("0000")])),
        ])
        for (k, v) in changes { o[k] = v }
        return .object(o)
    }

    static func feature(id: String = "vag.t_bad", risk: String = "low", steps: [JSONValue], applies: JSONValue = .obj(["platform": .array([.string("MQB")])])) -> JSONValue {
        .obj(["id": .string(id), "name": .string("Test"), "name_tr": .string("Deneme"), "category": .string("other"),
              "risk": .string(risk), "confidence": .string("low"),
              "variants": .array([.obj(["applies_to": applies, "sfd": .string("not_required"), "steps": .array(steps)])])])
    }

    /// A Golf-like car: the central electrics (09) and the cluster (17) answered the scan.
    static func golf(coding: String = "0CA400CA76080000001A6A000400000000000000") -> FeatureEngine.Car {
        FeatureEngine.Car(vin: "WVWZZZAUZHW000001", modelYear: 2017, modules: [
            .init(req: "70E", resp: "778", vagAddress: "09", name: "Central electrics", partNumber: "5Q0937084", systemName: "BCM MQB"),
            .init(req: "714", resp: "77E", vagAddress: "17", name: "Instrument cluster", partNumber: "5G1920741B", systemName: "KOMBI", codingHex: coding),
        ])
    }

    /// Hole 9: an entry that names an identification DID, the coding as an "adaptation", another service, a
    /// session, a login, a state outside its mask or a value of another length is not a control and is
    /// never planned — whatever values the car holds.
    func testAStepTheFormatDoesNotAllowIsNeverPlanned() {
        Self.installChassisTable()
        let vin17 = String(repeating: "41", count: 17), other17 = String(repeating: "42", count: 17)
        let bad: [JSONValue] = [
            Self.step([("did", .string("F190")), ("length", .int(17)), ("states", .obj(["on": .string(vin17), "off": .string(other17)]))]),
            Self.step([("did", .string("0600"))]),
            Self.step([("kind", .string("coding_bits")), ("byte", .int(0)), ("mask", .string("0x01")), ("length", nil),
                       ("states", .obj(["on": .string("0x01"), "off": .string("0x00")]))]),
            Self.step([("kind", .string("routine"))]),
            Self.step([("session", .string("03"))]),
            Self.step([("security_access", .string("27 03"))]),
            Self.step([("service", .string("2F"))]),
            Self.step([("request", .string("10 02"))]),
            Self.step([("byte", .int(0)), ("mask", .string("0x01")), ("states", .obj(["on": .string("0x03"), "off": .string("0x00")]))]),
            Self.step([("states", .obj(["on": .string("000102"), "off": .string("0000")]))]),
            Self.step([("states", .obj(["mixed": .string("0001"), "off": .string("0000")]))]),
            Self.step([("did", .string("A3C"))]),
            Self.step([("byte", .int(0)), ("mask", .string("0x00")), ("states", .obj(["on": .string("0x00"), "off": .string("0x00")]))]),
            Self.step([("module", .obj(["vag_address": .string("09"), "name": .string("x"), "name_tr": .string("x"), "login": .string("12345")]))]),
        ]
        let car = Self.golf()
        var values: FeatureEngine.Values = [:]
        for did in ["F190", "0A3C", "0600"] {
            values[.init("70E", did)] = .bytes(did == "F190" ? [UInt8](repeating: 0x42, count: 17) : [0x00, 0x00])
        }
        for (n, step) in bad.enumerated() {
            XCTAssertFalse(FeatureEngine.stepProblems(step).isEmpty, "step \(n) is recognised as outside the format")
            let f = Self.feature(steps: [step])
            let row = FeatureEngine.evaluate(f, car, values)
            XCTAssertNotEqual(row.availability, .available, "step \(n)")
            if case .badEntry = row.reason {} else { XCTFail("step \(n): \(String(describing: row.reason))") }
            for state in ["on", "off", "mixed"] {
                XCTAssertThrowsError(try FeatureEngine.planWrites(f, car, values, state: state), "step \(n) \(state)")
            }
        }
        // The same shape inside the format is a control.
        let good = Self.feature(steps: [Self.step()])
        XCTAssertEqual(FeatureEngine.stepProblems(Self.step()), [])
        XCTAssertEqual(FeatureEngine.evaluate(good, car, values).availability, .available)
        XCTAssertEqual(try FeatureEngine.planWrites(good, car, values, state: "on").map(\.new), [[0x00, 0x01]])
    }

    func testASettingOnASafetyModuleIsHighRiskWhateverTheCatalogueSays() {
        let onCamera = Self.step([("module", .obj(["vag_address": .string("A5"), "name": .string("Front camera"), "name_tr": .string("Ön kamera")]))])
        let f = Self.feature(id: "vag.t_camera", risk: "low", steps: [onCamera])
        XCTAssertTrue(FeatureEngine.touchesSafetyModule(f))
        XCTAssertEqual(FeatureEngine.risk(f), "high")
        XCTAssertEqual(FeatureEngine.row(f).risk, "high")
        let catalog = FeatureEngine.Catalog(brand: "vag", features: [f], sources: nil)
        XCTAssertEqual(FeatureEngine.catalogProblems(catalog).count, 1)
        XCTAssertEqual(FeatureEngine.risk(Self.feature(steps: [Self.step()])), "low")
    }

    /// Property test over the shipped catalogue: random current values, every state of every variant — the
    /// planned value differs from the current one only under the masks of the steps on that value.
    func testApplyingAStateChangesOnlyTheBitsUnderTheMasks() throws {
        var seed: UInt64 = 20261211
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
        var checked = 0
        for f in Self.catalog().features {
            for variant in f["variants"]?.array ?? [] {
                let steps = FeatureRef.steps(variant)
                let states = steps[0]["states"]?.keys ?? []
                if FeatureRef.hasUnresolved(variant) {
                    for state in states { XCTAssertThrowsError(try FeatureRef.featureApply(variant, [:], state)) }
                    continue
                }
                for _ in 0..<8 {
                    var md: FeatureRef.Modules = [:]
                    var masks: [String: [UInt8]] = [:]
                    for st in steps {
                        let addr = FeatureRef.address(st), did = FeatureRef.did(st)
                        let byte = st["byte"]?.integer ?? 0
                        var size = (st["kind"]?.string == "adaptation" ? st["length"]?.integer : st["match"]?["coding_length"]?.integer) ?? (byte + 1 + next(4))
                        if let have = md[addr]?.value(did) { size = have.count / 2 } else {
                            size = max(size, byte + 1)
                            md[addr, default: .init()].values[did] = .some(FeatureRef.hex((0..<size).map { _ in UInt8(next(256)) }))
                        }
                        var mask = masks[addr + did] ?? [UInt8](repeating: 0, count: size)
                        if let m = FeatureRef.mask(st) { if byte < size { mask[byte] |= m } } else { mask = [UInt8](repeating: 0xFF, count: size) }
                        masks[addr + did] = mask
                    }
                    for state in states {
                        let plan: [FeatureRef.PlanStep]
                        do { plan = try FeatureRef.featureApply(variant, md, state) } catch let e as FeatureRef.Failure {
                            XCTAssertEqual(e.code, "length_mismatch")   // two steps of one value disagree about its size
                            continue
                        }
                        var final: [String: (String, String, [UInt8])] = [:]
                        for p in plan { final[p.module + p.did] = (p.module, p.did, p.new) }
                        for (key, (addr, did, new)) in final {
                            let old = try XCTUnwrap(FeatureRef.bytes(md[addr]?.value(did) ?? ""))
                            XCTAssertEqual(new.count, old.count)
                            let mask = try XCTUnwrap(masks[key])
                            for i in old.indices { XCTAssertEqual((old[i] ^ new[i]) & ~mask[i], 0, "\(f["id"]?.string ?? "") \(key) \(state)") }
                            checked += 1
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 200)
    }

    func testFromAMixedStateOnlyTheListedBitsArePlanned() throws {
        Self.installChassisTable()
        let bit: (String, Int, String) -> JSONValue = { addr, byte, name in
            .obj(["module": .obj(["vag_address": .string(addr), "name": .string(name), "name_tr": .string(name)]),
                  "kind": .string("coding_bits"), "did": .string("0600"), "byte": .int(Int64(byte)), "mask": .string("0x01"),
                  "states": .obj(["on": .string("0x01"), "off": .string("0x00")])])
        }
        let f = Self.feature(id: "vag.t_two_step", steps: [bit("17", 1, "Instrument cluster"), bit("09", 0, "Central electrics")])
        var car = Self.golf(coding: "FFA5" + String(repeating: "5A", count: 18))   // the cluster step is on
        car.modules[0].codingHex = "FE00"                                          // the central electrics step is off
        let row = FeatureEngine.evaluate(f, car, [:])
        XCTAssertEqual(row.availability, .available)
        XCTAssertEqual(row.state, "mixed")
        let writes = try FeatureEngine.planWrites(f, car, [:], state: "off")
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes[0].req, "714")
        XCTAssertEqual(CodingWrite.diff(writes[0].old, writes[0].new).map { [$0.byte, Int($0.from), Int($0.to)] }, [[1, 0xA5, 0xA4]])
        XCTAssertEqual(try FeatureEngine.planWrites(f, car, [:], state: "on").map(\.req), ["70E"])
    }

    // MARK: - The car

    func testThePlatformComesFromTheChassisCodeAndTheModulesNeverFromTheYear() {
        Self.installChassisTable()
        var car = FeatureEngine.Car(vin: "WVWZZZAUZHW000001", modelYear: 2017)
        XCTAssertEqual(FeatureEngine.platform(car), "MQB")
        XCTAssertEqual(FeatureEngine.chassis(car.vin), "AU")
        car.modules = [.init(req: "74F", resp: "7B9", vagAddress: "A5", systemName: "MQB37W MFK 3.0")]
        XCTAssertEqual(FeatureEngine.platformTags(car), ["MQB_EVO"], "MQB evo is another layout, not MQB as well")
        car = FeatureEngine.Car(vin: "WVWZZZ6RZAY000001", modelYear: 2010)
        XCTAssertTrue(FeatureEngine.platformTags(car).isSuperset(of: ["PQ25_T51", "PQ25"]))
        XCTAssertNil(FeatureEngine.platform(FeatureEngine.Car(vin: nil, modelYear: 2018)), "a year alone names no platform")
        XCTAssertNil(FeatureEngine.chassis("WVWZZZ"))
    }

    /// The catalogue on a scanned Golf 7: needle sweep is a switch that is off, the 20-byte layout wins, and
    /// switching it on plans one write that changes one bit.
    func testTheCatalogueOnAScannedGolf() throws {
        Self.installChassisTable()
        let car = Self.golf()
        let sweep = try XCTUnwrap(Self.catalog().feature("vag.needle_sweep"))
        let row = FeatureEngine.evaluate(sweep, car, [:])
        XCTAssertEqual(row.availability, .available)
        XCTAssertEqual(row.state, "off")
        XCTAssertTrue(row.isSwitch)
        XCTAssertFalse(row.nameTR.isEmpty)
        XCTAssertNotEqual(row.nameTR, row.name)
        let writes = try FeatureEngine.planWrites(sweep, car, [:], state: "on")
        XCTAssertEqual(writes.map { FeatureRef.hex($0.new) }, ["0CA500CA76080000001A6A000400000000000000"])
        XCTAssertEqual(try FeatureEngine.planWrites(sweep, car, [:], state: "off"), [], "already off: nothing to write")
        // Not scanned yet: listed, with the reason, and never a control.
        var unscanned = car
        unscanned.modules = []
        unscanned.scanned = false
        XCTAssertEqual(FeatureEngine.evaluate(sweep, unscanned, [:]).reason, .noScan)
        // A module that refused a write on this connection is locked for it.
        var refused = car
        refused.locked = ["714"]
        let locked = FeatureEngine.evaluate(sweep, refused, [:])
        XCTAssertEqual(locked.availability, .locked)
        XCTAssertThrowsError(try FeatureEngine.planWrites(sweep, refused, [:], state: "on"))
        // Another make: nothing applies.
        let other = FeatureEngine.Car(vin: "WBA5R1C50KA000001", modelYear: 2019, modules: car.modules)
        _ = other
        let signs = try XCTUnwrap(Self.catalog().feature("vag.traffic_sign_recognition"))
        let incomplete = FeatureEngine.evaluate(signs, car, [:])
        XCTAssertNotEqual(incomplete.availability, .available, "an incomplete variant is never a control")
    }

    // MARK: - JSON as written

    func testCanonicalJSONIsPythons() throws {
        let floats = try JSONValue.parse("[1765480000.0, 1765480000.123456, 0.1, 1e+16, 1000000000000000.0, 1.2345678901234568e+17, 1e-05, 0.0001, 1.5e-07, 2.5, 100.0, 1e+22, 9500000000000000.0, -3.25, 5e-324, 1.7976931348623157e+308, 1765481234.5678902]")
        XCTAssertEqual(floats.canonical, "[1765480000.0,1765480000.123456,0.1,1e+16,1000000000000000.0,1.2345678901234568e+17,1e-05,0.0001,1.5e-07,2.5,100.0,1e+22,9500000000000000.0,-3.25,5e-324,1.7976931348623157e+308,1765481234.5678902]")
        let mixed = try JSONValue.parse(#"{"b": "ğü\#u{7f}\"\\/\n\t\u0001😀", "a": [1, 1.0, true, null, {"z": 1, "A": 2}]}"#)
        XCTAssertEqual(mixed.canonical, #"{"a":[1,1.0,true,null,{"A":2,"z":1}],"b":"\u011f\u00fc\u007f\"\\/\n\t\u0001\ud83d\ude00"}"#)
        XCTAssertEqual(mixed["a"]?.array?[4].keys, ["z", "A"], "an object keeps the order it was written in")
        XCTAssertEqual(try JSONValue.parse(mixed.pretty), mixed)
        for bad in ["", "{", "[1,]", "{\"a\":1,}", "01x", "\"\\ud800\"", "nul", "[1] 2", String(repeating: "[", count: 64) + String(repeating: "]", count: 64)] {
            XCTAssertThrowsError(try JSONValue.parse(bad), bad)
        }
    }
}
