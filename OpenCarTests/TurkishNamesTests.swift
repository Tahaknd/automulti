import XCTest
@testable import OpenCar

/// Package 2026.12.4 carries a Turkish string beside every English one. These hold the app to using
/// them: every name, enumeration label, counter name and monitor name the screen can show has a Turkish
/// text to show, and the lookups return it when the app's language is Turkish.
final class TurkishNamesTests: XCTestCase {
    private let pack = TestData.package

    override func tearDown() {
        AppLanguage.forced = nil
        super.tearDown()
    }

    private static func turkishStrings() throws -> Set<String> {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("OpenCar/tr.lproj/Localizable.strings")
        let text = try String(contentsOf: url, encoding: .utf8)
        return Set(text.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("\""), let cut = line.range(of: "\" = \"") else { return nil }
            return String(line[line.index(after: line.startIndex)..<cut.lowerBound])
        })
    }

    /// A field's name, every enumeration label and every flag name.
    private func missing(_ fields: [FieldDef], _ owner: String) -> [String] {
        var out: [String] = []
        for f in fields {
            if (f.nameTR ?? "").isEmpty { out.append("\(owner).\(f.key): name") }
            for value in (f.labels ?? [:]).keys where (f.labelsTR?[value] ?? "").isEmpty { out.append("\(owner).\(f.key): enum \(value)") }
            for flag in f.flags ?? [] where (flag.nameTR ?? "").isEmpty { out.append("\(owner).\(f.key): flag \(flag.key)") }
        }
        return out
    }

    func testEveryPackageLabelTheAppShowsHasATurkishText() {
        var gaps: [String] = []
        for p in pack.pids {
            if (p.nameTR ?? "").isEmpty { gaps.append("pid \(p.key)") }
            gaps += missing(p.fields, "pid \(p.key)")
        }
        XCTAssertGreaterThan(pack.infoTypes.count, 20)
        for t in pack.infoTypes.values {
            if (t.nameTR ?? "").isEmpty { gaps.append("infotype \(t.key)") }
            gaps += missing(t.fields, "infotype \(t.key)")
            if t.counterNamesTR.count != t.counterNames.count || t.counterNamesTR.contains(where: \.isEmpty) { gaps.append("infotype \(t.key): counter names") }
        }
        for d in (pack.zevOnUds?.dids.items ?? []) + (pack.obdOnUds?.dids.items ?? []) {
            if (d.nameTR ?? "").isEmpty { gaps.append("did \(d.key)") }
            gaps += missing(d.fields, "did \(d.key)")
        }
        for m in pack.mode06?.mids.items ?? [] where (m.nameTR ?? "").isEmpty { gaps.append("mid \(m.key)") }
        for t in pack.mode06?.tids.items ?? [] where (t.nameTR ?? "").isEmpty { gaps.append("tid \(t.id)") }
        for u in pack.mode06Units.values where (u.nameTR ?? "").isEmpty { gaps.append("unit \(u.id)") }
        for r in pack.obdTables?.extendedDataRecords.items ?? [] {
            if (r.nameTR ?? "").isEmpty { gaps.append("record \(r.key)") }
            gaps += missing(r.fields, "record \(r.key)")
        }
        for s in (pack.zevOnUds?.services.items ?? []) + (pack.obdOnUds?.services.items ?? []) where (s.nameTR ?? "").isEmpty { gaps.append("service \(s.key)") }
        for n in pack.nrcs.values where (n.nameTR ?? "").isEmpty { gaps.append("nrc \(n.id)") }
        for f in pack.failureTypes.values where (f.nameTR ?? "").isEmpty { gaps.append("failure type \(f.id)") }
        for b in pack.statusBits where (b.nameTR ?? "").isEmpty { gaps.append("status bit \(b.key)") }
        XCTAssertEqual(gaps, [], "\(gaps.count) label(s) without Turkish")
    }

    /// What this app names itself: each has the package's Turkish or an entry in the Turkish strings file.
    func testEveryNameWrittenInTheAppHasATurkishText() throws {
        let strings = try Self.turkishStrings()
        var gaps: [String] = []
        for s in Signals.pollable where (pack.field(s.key)?.field.nameTR ?? "").isEmpty && !strings.contains(s.name) { gaps.append("signal \(s.key) (\(s.name))") }
        for key in Set(MonitorStatus.f501Monitors.flatMap { $0 }).union(MonitorStatus.packageKeys.keys).union(["MON_AC_REFRIGERANT_OLD"]) where !strings.contains(key) {
            gaps.append("monitor \(key)")
        }
        for (key, packageKey) in MonitorStatus.packageKeys where (pack.monitorNames[packageKey]?.nameTR ?? "").isEmpty { gaps.append("package monitor \(key) → \(packageKey)") }
        let fuel = try XCTUnwrap(pack.pid(0x51)?.fields.first)
        for f in FuelType.allCases where (fuel.labelsTR?[String(f.rawValue)] ?? "").isEmpty { gaps.append("fuel type \(f.rawValue)") }
        let standard = try XCTUnwrap(pack.pid(0x1C)?.fields.first)
        for byte in VehicleID.standards.keys where (standard.labelsTR?[String(byte)] ?? "").isEmpty { gaps.append("obd standard \(byte)") }
        XCTAssertEqual(gaps.sorted(), [])
    }

    func testTheLookupsAnswerInTheAppsLanguage() throws {
        let fuelSystem = try XCTUnwrap(pack.field("fuel_system_1")?.field)
        let rpm = try XCTUnwrap(Signals.byKey["rpm"])
        let misfire = try MonitorStatus(data: [0x00, 0x07, 0x00, 0x00], sinceCleared: true).monitors.first { $0.key == "MON_MISFIRE" }
        let ipt = try XCTUnwrap(pack.infoType(0x08))
        let f49a = try XCTUnwrap(pack.zevOnUds?.dids.items.first { $0.id == 0xF49A })

        AppLanguage.forced = false
        XCTAssertEqual(fuelSystem.label("2"), fuelSystem.labels?["2"])
        XCTAssertEqual(fuelSystem.shownLabels, fuelSystem.labels)
        XCTAssertEqual(try DataDecode.decodeField(fuelSystem, [0x02, 0x00])?.label, fuelSystem.labels?["2"])
        XCTAssertEqual(rpm.displayName, "Engine speed")
        XCTAssertEqual(FuelType.diesel.label, "diesel")
        XCTAssertEqual(VehicleID.obdStandardName("EOBD"), "EOBD")
        XCTAssertEqual(ipt.shownCounterNames, ipt.counterNames)
        let english = ZEVLive.items(f49a, [UInt8](repeating: 0x01, count: 16)).map(\.name)

        AppLanguage.forced = true
        XCTAssertEqual(fuelSystem.label("2"), fuelSystem.labelsTR?["2"])
        XCTAssertNotEqual(fuelSystem.label("2"), fuelSystem.labels?["2"])
        XCTAssertEqual(try DataDecode.decodeField(fuelSystem, [0x02, 0x00])?.label, fuelSystem.labelsTR?["2"])
        XCTAssertEqual(fuelSystem.shownLabels?["2"], fuelSystem.labelsTR?["2"])
        XCTAssertEqual(rpm.displayName, pack.field("rpm")?.field.nameTR)
        XCTAssertEqual(misfire?.displayName, pack.monitorNames["misfire"]?.nameTR)
        XCTAssertEqual(FuelType.diesel.displayName, pack.pid(0x51)?.fields.first?.labelsTR?["4"])
        XCTAssertEqual(VehicleID.obdStandardName("EOBD"), pack.pid(0x1C)?.fields.first?.labelsTR?["6"])
        XCTAssertEqual(VehicleID.obdStandardName("something stored by an older build"), "something stored by an older build")
        XCTAssertEqual(ipt.shownCounterNames, ipt.counterNamesTR)
        XCTAssertEqual(ipt.shownCounterNames.count, ipt.counterNames.count)
        XCTAssertEqual(Mode06.test(mid: 0x01, tid: 0x01, unitID: 0x01, value: 1, min: 0, max: 2, unit: nil).monitorName(pack), pack.monitor(0x01)?.nameTR)
        let turkish = ZEVLive.items(f49a, [UInt8](repeating: 0x01, count: 16)).map(\.name)
        XCTAssertEqual(turkish.count, english.count)
        XCTAssertNotEqual(turkish, english)

        // The all-values list: PID name and field name.
        var support = SupportMap(); support.add(ecu: "7E8", [0x0C, 0x03])
        let rows = SupportedValues.rows(support: support, readings: [])
        XCTAssertEqual(rows.first { $0.pid == 0x0C }?.name, pack.pid(0x0C)?.nameTR)
        XCTAssertEqual(rows.first { $0.pid == 0x03 }?.values.first?.name, pack.field(Signals.pollable.first { $0.pid == 0x03 }!.key)?.field.nameTR)

        // A set flag is shown by name, not by key.
        let flagged = try XCTUnwrap(pack.pids.flatMap(\.fields).first { ($0.flags?.count ?? 0) > 0 && $0.validIf == nil })
        let value = try XCTUnwrap(try DataDecode.decodeField(flagged, [UInt8](repeating: 0xFF, count: 12)))
        XCTAssertEqual(value.flagNames?.first, flagged.flags?.first { f in value.flags?.first == f.key }?.nameTR)
        XCTAssertEqual(DecodedText.value(value), value.flagNames?.joined(separator: ", "))
    }
}
