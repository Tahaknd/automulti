import XCTest
@testable import OpenCar

/// What the brand-module screen, the freeze frame and the monitor-test list show.
final class BrandDisplayTests: XCTestCase {
    private var pack: DataPackage { TestData.package }

    func testNumbersAndValues() {
        XCTAssertEqual(DecodedText.number(12), "12")
        XCTAssertEqual(DecodedText.number(-3), "-3")
        XCTAssertEqual(DecodedText.number(12.5), "12.5")
        XCTAssertEqual(DecodedText.number(0.12345), "0.123")
        XCTAssertEqual(DecodedText.number(.nan), "—")
        XCTAssertEqual(DecodedText.value(.init(key: "k", number: 90, text: nil, unit: "°C", label: nil, flags: nil)), "90 °C")
        XCTAssertEqual(DecodedText.value(.init(key: "k", number: 2, text: nil, unit: nil, label: "Closed loop", flags: nil)), "Closed loop")
        XCTAssertEqual(DecodedText.value(.init(key: "k", number: nil, text: "WVW", unit: nil, label: nil, flags: nil)), "WVW")
        XCTAssertEqual(DecodedText.value(.init(key: "k", number: 3, text: nil, unit: nil, label: nil, flags: ["a", "b"])), "a, b")
        XCTAssertEqual(DecodedText.value(.init(key: "k", number: 0, text: nil, unit: nil, label: nil, flags: [])), "—")
    }

    /// Selection: the VIN prefix selects a module, a hand choice always works, and each appears once.
    func testSelectionByVINAndByHand() throws {
        let all = TestData.brandModules
        let withPrefix = try XCTUnwrap(all.first { !$0.file.wmi.isEmpty })
        let prefix = try XCTUnwrap(withPrefix.file.wmi.first)
        let vin = prefix + String(repeating: "Z", count: 17 - prefix.count)
        let automatic = BrandSelection.modules(vin: vin, chosen: [], in: all)
        XCTAssertTrue(automatic.contains { $0.id == withPrefix.id })
        XCTAssertTrue(automatic.allSatisfy { $0.matches(vin: vin) })
        XCTAssertEqual(BrandSelection.modules(vin: nil, chosen: [], in: all).count, 0)
        XCTAssertEqual(BrandSelection.modules(vin: "XX", chosen: [], in: all).count, 0)
        let manual = try XCTUnwrap(all.first { !$0.matches(vin: vin) })
        let both = BrandSelection.modules(vin: vin, chosen: [manual.id, withPrefix.id], in: all)
        XCTAssertEqual(both.count, automatic.count + 1)
        XCTAssertEqual(Set(both.map(\.id)).count, both.count)
        XCTAssertFalse(BrandSelection.isAutomatic(manual, vin: vin))
        XCTAssertTrue(BrandSelection.isAutomatic(withPrefix, vin: vin))
        // Every module says whether it is verified, and the label follows the file.
        let statuses = TestData.manifestBrandFiles.map { path -> String in
            let data = (try? Data(contentsOf: TestData.packageRoot.appendingPathComponent(path))) ?? Data()
            return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["status"] as? String ?? ""
        }
        XCTAssertEqual(all.filter(\.isCommunity).count, statuses.filter { $0 != "verified" }.count)
        XCTAssertEqual(all.filter { !$0.isCommunity }.count, statuses.filter { $0 == "verified" }.count)
        XCTAssertTrue(all.allSatisfy { BrandModule.statuses.contains($0.file.status) })
    }

    /// Why a row is not asked: every package row is either planned or carries a reason.
    func testEveryPackageRowIsPlannedOrExplained() {
        var reasons: [String: Int] = [:]
        var extended = 0
        for module in TestData.brandModules {
            for headerLen in [3, 8] {
                let plan = BrandRead.plan(module, headerLen: headerLen, extendedSessionPermitted: true, pro: true)
                let asked = plan.ecus.flatMap { $0.steps + $0.extendedSteps }.map(\.parameter)
                XCTAssertEqual(Set(asked).union(plan.skipped.keys), Set(module.parameters.map(\.key)), module.id)
                XCTAssertTrue(Set(asked).isDisjoint(with: plan.skipped.keys), module.id)
                if headerLen == 3 {
                    for skip in plan.skipped.values { reasons[skip.stringKey, default: 0] += 1 }
                    extended += plan.ecus.map(\.extendedSteps.count).reduce(0, +)
                }
                // Without the session, the same rows are skipped with that reason instead.
                let strict = BrandRead.plan(module, headerLen: headerLen, extendedSessionPermitted: false)
                XCTAssertTrue(strict.ecus.allSatisfy { $0.extendedSteps.isEmpty })
                XCTAssertEqual(strict.skipped.values.filter { $0 == .sessionNotPermitted }.count,
                               plan.ecus.map(\.extendedSteps.count).reduce(0, +), module.id)
            }
        }
        XCTAssertGreaterThan(reasons["BRAND_SKIP_NO_RX", default: 0], 0, "ECUs without a response id are skipped with a reason")
        XCTAssertGreaterThan(reasons["BRAND_SKIP_EXT_ADDR", default: 0] + reasons["BRAND_SKIP_NO_RX", default: 0], 0)
        XCTAssertNil(reasons["BRAND_SKIP_REQUEST"], "no package row asks for anything but 01/21/22/1A")
        XCTAssertNil(reasons["BRAND_SKIP_ECU"])
        XCTAssertGreaterThan(extended, 0)
    }

    func testRowsFromOutcomes() throws {
        // A module with a vector: decode the vector's response and look at the row it makes.
        let data = try Data(contentsOf: TestData.vectorRoot.appendingPathComponent("vectors/brands_toyota_bz4x_etnga.json"))
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let module = try XCTUnwrap(TestData.brandModules.first { $0.path == doc["target"] as? String })
        let vector = try XCTUnwrap((doc["vectors"] as? [[String: Any]])?.first)
        let parameter = try XCTUnwrap(module.parameter(try XCTUnwrap(vector["parameter"] as? String)))
        let request = try BrandRead.requestBytes(parameter)
        let outcome = BrandRead.decode(parameter, request: request, response: TestData.bytes(try XCTUnwrap(vector["response"] as? String)))
        let rows = BrandDisplay.rows(module, outcomes: [parameter.key: outcome])
        XCTAssertFalse(rows.isEmpty)
        XCTAssertTrue(rows.allSatisfy { $0.source.hasSuffix("· \(parameter.ecu)") && !$0.value.isEmpty })
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        XCTAssertEqual(BrandDisplay.unanswered(module, outcomes: [parameter.key: outcome]), [])

        let other = try XCTUnwrap(module.parameters.first { $0.key != parameter.key })
        let unanswered = BrandDisplay.unanswered(module, outcomes: [parameter.key: .silent, other.key: .refused(0x31)])
        XCTAssertEqual(unanswered.count, 2)
        XCTAssertTrue(unanswered.contains { $0.value == OBD.nrcLabel(0x31) })
        XCTAssertEqual(BrandDisplay.rows(module, outcomes: [parameter.key: .silent]), [])
        // An answer to another request is not decoded as this one.
        XCTAssertEqual(BrandRead.decode(parameter, request: request, response: [0x62, 0x00, 0x00, 0x01]), .unreadable("not an answer to \(Bytes.hex(request))"))
        XCTAssertEqual(BrandRead.decode(parameter, request: request, response: nil), .silent)
        XCTAssertEqual(BrandRead.decode(parameter, request: request, response: [0x7F, request[0], 0x31]), .refused(0x31))
    }

    func testSkipReasonsAreGrouped() {
        let reasons = BrandDisplay.skipReasons(["a": .noResponseID, "b": .noResponseID, "c": .bus("ms_can"), "d": .idWidth(needs: 29)])
        XCTAssertEqual(reasons.first?.count, 2)
        XCTAssertEqual(reasons.map(\.count).reduce(0, +), 4)
        XCTAssertEqual(reasons.count, 3)
    }

    /// Mode 06 with units, limits and a verdict: a signed result inside its limits passes.
    func testMonitorTestText() throws {
        // MID 01 TID 01, unit 0A (voltage, 0.122 mV per bit in the package), value 0x0E68 within 0x0000-0xFFFF.
        let tests = try Mode06.tests([0x46, 0x01, 0x01, 0x0A, 0x0E, 0x68, 0x00, 0x00, 0xFF, 0xFF], mid: 0x01)
        let test = try XCTUnwrap(tests.first)
        let text = MonitorTestText(test)
        XCTAssertEqual(test.verdict, .passed)
        XCTAssertTrue(text.source.hasPrefix("06 01 · TID 01 · UAS 0A"))
        XCTAssertFalse(text.title.isEmpty)
        if !test.unit.isEmpty { XCTAssertTrue(text.value.hasSuffix(test.unit)) }
        // Not run: all three words zero.
        let idle = try XCTUnwrap(try Mode06.tests([0x46, 0x01, 0x01, 0x0A, 0, 0, 0, 0, 0, 0], mid: 0x01).first)
        XCTAssertEqual(idle.verdict, .notRun)
        // A signed unit this app has no entry for: the raw word is shown as hex and no verdict is claimed.
        let unknown = Mode06.test(mid: 0x01, tid: 0x01, unitID: 0xF0, value: 0xFFFF, min: 0, max: 10, unit: nil)
        XCTAssertEqual(unknown.verdict, .unknownScaling)
        XCTAssertEqual(MonitorTestText(unknown).value, "0xFFFF")
    }

    /// The title files load through their own lock and report when they are ready.
    func testTitlesCanBePreparedAhead() throws {
        let fresh = DataPackage(root: TestData.packageRoot)
        XCTAssertFalse(fresh.dtcTitlesReady(turkish: false))
        fresh.prepareDTCTitles(turkish: false)
        XCTAssertTrue(fresh.dtcTitlesReady(turkish: false))
        XCTAssertFalse(fresh.dtcTitlesReady(turkish: true))
        fresh.prepareDTCTitles(turkish: true)
        XCTAssertTrue(fresh.dtcTitlesReady(turkish: true))
        XCTAssertNotNil(fresh.dtcTitle("P0301"))
        XCTAssertNotEqual(fresh.dtcTitle("P0301", turkish: true), fresh.dtcTitle("P0301"))
        XCTAssertEqual(fresh.diagnostics, [])
        // From another thread while the main one asks: one parse, same answer.
        let other = DataPackage(root: TestData.packageRoot)
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) { other.prepareDTCTitles(turkish: true) }
        XCTAssertNotNil(other.dtcTitle("P0420"))
        XCTAssertEqual(group.wait(timeout: .now() + 30), .success)
        XCTAssertTrue(other.dtcTitlesReady(turkish: true))
    }
}
