import XCTest
@testable import OpenCar

/// `Signals.swift` against the data package.
///
/// The hand-written decoders stay for now, so the two definitions of every signal have to agree: each
/// closure is run against the package's formula for the same field (found by key, or by the alias the
/// package keeps for this app's older keys) over a fixed corpus, and against the hand-worked golden vectors.
/// A difference here is a bug in one of the two, and a wrong conversion is a confident wrong number.
final class SignalsParityTests: XCTestCase {
    private var pack: DataPackage { TestData.package }

    override func setUp() {
        _ = TestData.package
    }

    /// `Signals.packOnly` is built once and its labels are frozen with it, in whatever language the device
    /// was in when it was first read. The golden vectors are English. So the label checks below read a
    /// table built here with the language pinned — the same production code path (`Signals.packSignals`),
    /// in the vectors' language. Pinning in `setUp` would not do: by then the frozen table may already
    /// exist. The Turkish names themselves are checked in `TurkishNamesTests`.
    private static let englishPack: [SignalDef] = {
        let was = AppLanguage.forced
        AppLanguage.forced = false
        defer { AppLanguage.forced = was }
        return Signals.packSignals(.bundled, excluding: Signals.builtin)
    }()

    private static let englishByKey: [String: SignalDef] =
        Dictionary(englishPack.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

    /// Deterministic, so a failure reproduces: all-zero and all-FF answers of every length 0...13 (which
    /// covers every truncation), then seeded pseudo-random answers of random and of full length.
    static func corpus() -> [[UInt8]] {
        var out: [[UInt8]] = []
        for n in 0...13 {
            out.append([UInt8](repeating: 0x00, count: n))
            out.append([UInt8](repeating: 0xFF, count: n))
        }
        var state: UInt64 = 20261211
        func next() -> UInt64 {   // SplitMix64
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        for _ in 0..<400 {
            let n = Int(next() % 14)
            out.append((0..<n).map { _ in UInt8(truncatingIfNeeded: next()) })
        }
        for _ in 0..<200 { out.append((0..<13).map { _ in UInt8(truncatingIfNeeded: next()) }) }
        return out
    }

    func testEveryBuiltinSignalAgreesWithThePackage() throws {
        let inputs = Self.corpus()
        var compared = 0
        for s in Signals.builtin {
            guard let pid = s.pid, let decoder = s.decoder else { continue }
            let hit = try XCTUnwrap(pack.field(s.key), "\(s.key) is not in the package, by key or alias")
            XCTAssertEqual(hit.pid.id, pid, "\(s.key) is on another PID in the package")
            compared += 1
            var differences = 0
            var first = ""
            for data in inputs {
                let ours = try? decoder(data)
                let theirs = try DataDecode.decodeField(hit.field, data)?.number
                let same: Bool
                switch (ours, theirs) {
                case (nil, nil): same = true   // both say "not reported"
                case (let a?, let b?): same = TestData.close(a, b)
                default: same = false
                }
                if !same {
                    differences += 1
                    if first.isEmpty {
                        first = "\(Bytes.hex(data)): Signals \(ours.map { String($0) } ?? "absent"), package \(theirs.map { String($0) } ?? "absent")"
                    }
                }
            }
            XCTAssertEqual(differences, 0, "\(s.key) (PID \(Bytes.hx(Int(pid)))) differs from '\(hit.field.formula ?? "")' on \(differences) inputs, e.g. \(first)")
        }
        XCTAssertEqual(compared, 149)
    }

    /// The same decoders against values worked out by hand from the standard's text.
    func testBuiltinSignalsPassTheGoldenVectors() throws {
        var checked = 0
        for v in try TestData.vectors("mode01_pids") {
            guard let pidText = v["pid"] as? String, let id = UInt8(pidText, radix: 16),
                  let dataText = v["data"] as? String, let want = v["expect"] as? [String: Any]
            else { continue }
            let payload = [0x41, id] + TestData.bytes(dataText)
            for s in Signals.builtin where s.pid == id {
                let field = try XCTUnwrap(pack.field(s.key)?.field, s.key)
                let got = try? Signals.decode(s, payload)
                if let expected = TestData.number(want[field.key]) {
                    XCTAssertTrue(got.map { TestData.close($0, expected) } ?? false,
                                  "\(s.key) on \(pidText) \(dataText): \(String(describing: got)), want \(expected)")
                } else {
                    XCTAssertNil(got, "\(s.key) on \(pidText) \(dataText) must be absent")
                }
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 400)
    }

    /// PID A4: byte A bit 0 announces the gear, bit 1 the ratio (the package's entry, after the published
    /// PID table). The two were swapped here before the parity check found it.
    func testTransmissionGearSupportBits() throws {
        let gear = try XCTUnwrap(Signals.byKey["transmission_gear"])
        let ratio = try XCTUnwrap(Signals.byKey["transmission_gear_ratio"])
        let onlyGear: [UInt8] = [0x41, 0xA4, 0x01, 0x30, 0x0B, 0xB8]
        let onlyRatio: [UInt8] = [0x41, 0xA4, 0x02, 0x30, 0x0B, 0xB8]
        XCTAssertEqual(try Signals.decode(gear, onlyGear), 3)
        XCTAssertThrowsError(try Signals.decode(ratio, onlyGear))
        XCTAssertEqual(try Signals.decode(ratio, onlyRatio), 3.0, accuracy: 1e-9)
        XCTAssertThrowsError(try Signals.decode(gear, onlyRatio))
    }

    // MARK: - PIDs only the package defines

    func testPackageSignalsExtendTheRegistryWithoutTouchingIt() {
        XCTAssertEqual(Signals.builtin.count, 154)
        XCTAssertEqual(Array(Signals.all.prefix(Signals.builtin.count)).map(\.key), Signals.builtin.map(\.key))
        XCTAssertGreaterThan(Signals.packOnly.count, 150)
        // No key twice, and none of the package's keys or aliases shadows a key this app already stores.
        XCTAssertEqual(Set(Signals.all.map(\.key)).count, Signals.all.count)
        let builtinPids = Set(Signals.builtin.compactMap { $0.pid })
        for s in Signals.packOnly {
            XCTAssertNotNil(s.pid)
            XCTAssertFalse(builtinPids.contains(s.pid ?? 0), "\(s.key) is on a PID the registry already decodes")
            XCTAssertFalse(Signals.identityPids.contains(s.pid ?? 0), s.key)
            XCTAssertGreaterThan(s.defaultInterval, 0)
        }
    }

    func testPackageSignalsPassTheGoldenVectors() throws {
        var checked = 0
        for v in try TestData.vectors("mode01_pids") {
            guard let pidText = v["pid"] as? String, let id = UInt8(pidText, radix: 16),
                  let dataText = v["data"] as? String, let want = v["expect"] as? [String: Any]
            else { continue }
            let payload = [0x41, id] + TestData.bytes(dataText)
            for s in Self.englishPack where s.pid == id {
                let got = try? Signals.decode(s, payload)
                if let object = want[s.key] as? [String: Any] {
                    let expected = try XCTUnwrap(TestData.number(object["value"]), s.key)
                    XCTAssertTrue(got.map { TestData.close($0, expected) } ?? false, "\(s.key) on \(pidText) \(dataText)")
                    if let label = object["label"] as? String {
                        XCTAssertEqual(got.flatMap { Signals.label(s, $0) }, label, "\(s.key) on \(pidText) \(dataText)")
                    }
                } else if let expected = TestData.number(want[s.key]) {
                    XCTAssertTrue(got.map { TestData.close($0, expected) } ?? false,
                                  "\(s.key) on \(pidText) \(dataText): \(String(describing: got)), want \(expected)")
                } else {
                    XCTAssertNil(got, "\(s.key) on \(pidText) \(dataText) must be absent")
                }
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 300)
    }

    func testEnumeratedSignalCarriesItsLabel() throws {
        let status = try XCTUnwrap(Self.englishByKey["fuel_system_1"])
        XCTAssertEqual(try Signals.decode(status, [0x41, 0x03, 0x02, 0x00]), 2)
        XCTAssertEqual(Signals.label(status, 2), "Closed loop - using oxygen sensor feedback")
        XCTAssertNil(Signals.label(status, 3), "a value the table does not list has no label")
        XCTAssertNil(Signals.label(try XCTUnwrap(Signals.byKey["rpm"]), 2))
    }

    /// A recording made by the desktop, or by a later version of this app, uses the package's keys.
    func testStoredKeysResolveByAlias() {
        XCTAssertEqual(Signals.resolve("distance_mil")?.key, "distance_mil")
        XCTAssertEqual(Signals.resolve("distance_with_mil")?.key, "distance_mil")
        XCTAssertEqual(Signals.resolve("cat_temp_b1s1")?.key, "catalyst_t_b1s1")
        XCTAssertEqual(Signals.resolve("egt_b1s1")?.pid, 0x78)   // a PID only the package defines
        XCTAssertNil(Signals.resolve("no_such_signal"))
    }

    // MARK: - SAE J1979-DA: not available, and PID 4F / 50 scaling

    /// FFFF on a wide-band lambda or current is "not available": no value, never 1.99997 or 128 mA.
    func testNotAvailableIsNoValue() throws {
        for key in ["o2s1_wr_lambda", "o2s1_lambda", "o2s1_current"] {
            let s = try XCTUnwrap(Signals.byKey[key])
            let pid = try XCTUnwrap(s.pid)
            XCTAssertThrowsError(try Signals.decode(s, [0x41, pid, 0xFF, 0xFF, 0xFF, 0xFF]), key)
        }
        let gone = Reading(key: "o2s1_lambda", name: "", value: .nan, unit: "λ", ecu: "7E8", at: Date())
        XCTAssertEqual(gone.display, "–")
        XCTAssertFalse(gone.available)
        XCTAssertEqual(Reading(key: "x", name: "", value: 0, unit: "", ecu: "7E8", at: Date()).display, "0")
    }

    /// PID 4F / 50 bytes of 00 keep the default; a non-zero byte rescales its PIDs (SAE J1979-DA).
    func testPID4FAnd50Rescale() {
        let none = ScalingOverride(pid4F: [0, 0, 0, 0], pid50: [0, 0, 0, 0])
        XCTAssertTrue(none.isDefault)
        XCTAssertNil(none.value(pid: 0x0B, key: "map", [100]))
        let o = ScalingOverride(pid4F: [4, 10, 50, 51], pid50: [200, 0, 0, 0])
        // MAP: raw x D x 10 / 255 = 100 x 51 x 10 / 255 = 200 kPa.
        XCTAssertEqual(o.value(pid: 0x0B, key: "map", [100]) ?? 0, 200, accuracy: 1e-9)
        // MAF: raw x A x 10 / 65535 = 65535 x 200 x 10 / 65535 = 2000 g/s.
        XCTAssertEqual(o.value(pid: 0x10, key: "maf", [0xFF, 0xFF]) ?? 0, 2000, accuracy: 1e-9)
        // Lambda: raw x A / 65535; 8000 x 4 / 65535.
        XCTAssertEqual(o.value(pid: 0x24, key: "o2s1_wr_lambda", [0x1F, 0x40, 0, 0]) ?? 0, 8000.0 * 4 / 65535, accuracy: 1e-12)
        XCTAssertEqual(o.value(pid: 0x44, key: "lambda_commanded", [0x1F, 0x40]) ?? 0, 8000.0 * 4 / 65535, accuracy: 1e-12)
        // O2 voltage (24-2B): raw x B / 65535; O2 current (34-3B): (raw - 32768) x C / 32768.
        XCTAssertEqual(o.value(pid: 0x24, key: "o2s1_wr_voltage", [0, 0, 0xFF, 0xFF]) ?? 0, 10, accuracy: 1e-9)
        XCTAssertEqual(o.value(pid: 0x34, key: "o2s1_current", [0, 0, 0xC0, 0x00]) ?? 0, 25, accuracy: 1e-9)
        XCTAssertNil(o.value(pid: 0x34, key: "o2s1_lambda", [0xFF, 0xFF, 0, 0]), "FFFF stays not available")
        XCTAssertNil(o.value(pid: 0x0C, key: "rpm", [0x1A, 0xF8]), "other PIDs keep their scaling")
    }

    /// The package's PIDs beyond the hand-picked ones are polled no faster than the slow tier.
    func testPackOnlySignalsAreSlow() {
        XCTAssertFalse(Signals.packOnly.isEmpty)
        XCTAssertTrue(Signals.packOnly.allSatisfy { $0.defaultInterval >= Signals.packFloor })
    }
}
