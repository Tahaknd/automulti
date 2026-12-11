import XCTest
@testable import OpenCar

/// Where the tests read the data package and its golden vectors from.
///
/// Both are folder references in the test bundle (`project.yml`). The source tree is the fallback, so the
/// same files run under the command-line harness on a machine without Xcode; `testPackageIsBundled` is the
/// one test that insists on the bundle, because a folder that silently failed to bundle would otherwise
/// only show up as an app with empty tables.
enum TestData {
    static let sourceRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    static func bundled(_ folder: String) -> URL? {
        for bundle in [Bundle(for: DataPackageTests.self), Bundle.main] {
            if let url = bundle.url(forResource: folder, withExtension: nil),
               FileManager.default.fileExists(atPath: url.appendingPathComponent("MANIFEST.json").path) {
                return url
            }
        }
        return nil
    }

    static let packageRoot: URL = bundled("obd-data") ?? sourceRoot.appendingPathComponent("OpenCar/Resources/obd-data")
    static let vectorRoot: URL = bundled("obd-vectors") ?? sourceRoot.appendingPathComponent("OpenCarTests/Fixtures/obd-vectors")

    /// One package for the whole run, also installed as the app's copy so that the code under test
    /// (`OBD.nrcText`, `Signals`, `DTCInfo`…) reads the same files whether or not the app hosts the tests.
    static let package: DataPackage = {
        let package = DataPackage(root: packageRoot)
        DataPackage.install(package)
        return package
    }()

    /// CAN frames as an ELM327 prints them with headers on, through the app's parser (`ElmReply`).
    static func can(_ lines: [String], extRx: UInt8? = nil) -> [EcuResponse] {
        var settings = ElmReply.Settings()
        settings.extRx = extRx
        return ElmReply.parse(lines.joined(separator: "\r"), settings: settings).messages
    }

    /// What the manifests list, so that counts follow a re-sync instead of being written into the tests.
    static func manifest(_ root: URL) -> (version: String, files: [String]) {
        let data = (try? Data(contentsOf: root.appendingPathComponent("MANIFEST.json"))) ?? Data()
        let doc = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return (doc["version"] as? String ?? "", ((doc["files"] as? [String: Any]) ?? [:]).keys.sorted())
    }

    /// `brands/<brand>/*.json` as the package manifest lists them.
    static var manifestBrandFiles: [String] { manifest(packageRoot).files.filter { $0.hasPrefix("brands/") && $0.hasSuffix(".json") } }

    /// `vectors/brands_*.json` as the vector manifest lists them.
    static var manifestBrandVectorFiles: [String] {
        manifest(vectorRoot).files.filter { $0.hasPrefix("vectors/brands_") && $0.hasSuffix(".json") }
    }

    /// A brand file's rows, counted from the raw JSON (not through the app's decoder), with its licence.
    static func rawBrandFile(_ path: String) -> (rows: Int, license: String?) {
        let data = (try? Data(contentsOf: packageRoot.appendingPathComponent(path))) ?? Data()
        let doc = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ((doc["parameters"] as? [Any])?.count ?? -1, doc["license"] as? String)
    }

    /// Vectors in the brand vector files, counted from the raw JSON.
    static var rawBrandVectorCount: Int {
        manifestBrandVectorFiles.map { file -> Int in
            let data = (try? Data(contentsOf: vectorRoot.appendingPathComponent(file))) ?? Data()
            let doc = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            return (doc["vectors"] as? [Any])?.count ?? 0
        }.reduce(0, +)
    }

    /// Every brand file decoded, in path order: the app never holds them all (it opens one at a time,
    /// `DataPackage.brandModule(id:)`), a test that walks the whole package may.
    static let brandModules: [BrandModule] = package.brandIndex.compactMap { entry in
        defer { package.releaseBrandModule() }
        return package.brandModule(id: entry.id)
    }

    static func vectors(_ name: String, list: String = "vectors") throws -> [[String: Any]] {
        let data = try Data(contentsOf: vectorRoot.appendingPathComponent("vectors/\(name).json"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(object[list] as? [[String: Any]])
    }

    static func bytes(_ hex: String) -> [UInt8] {
        let digits = Array(hex)
        return stride(from: 0, to: digits.count - 1, by: 2).compactMap { UInt8(String(digits[$0...$0 + 1]), radix: 16) }
    }

    /// The tolerance the package's own validator uses.
    static func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= 1e-9 * max(1.0, abs(b)) }

    static func number(_ any: Any?) -> Double? { (any as? NSNumber)?.doubleValue }
}

final class DataPackageTests: XCTestCase {
    private var pack: DataPackage { TestData.package }

    // MARK: - Loading

    #if !CORE_HARNESS
    func testPackageIsBundled() {
        XCTAssertNotNil(TestData.bundled("obd-data"), "obd-data is not a folder in the bundle: run xcodegen generate")
        XCTAssertNotNil(TestData.bundled("obd-vectors"), "obd-vectors is not a folder in the test bundle")
    }
    #endif

    func testTablesLoad() {
        // The app's copy and the test vectors come from one sync of one package version.
        XCTAssertEqual(pack.version, TestData.manifest(TestData.vectorRoot).version)
        XCTAssertFalse((pack.version ?? "").isEmpty)
        XCTAssertEqual(pack.pids.count, 220)
        XCTAssertEqual(pack.nrcs.count, 70)
        XCTAssertEqual(pack.dids.count, 58)
        XCTAssertEqual(pack.dtcRanges.count, 31)
        XCTAssertEqual(pack.failureTypes.count, 116)
        XCTAssertEqual(pack.statusBits.count, 8)
        XCTAssertEqual(pack.mode06Units.count, 109)
        XCTAssertEqual(pack.infoTypes.count, 139)
        XCTAssertEqual(pack.elmErrors.count, 28)
        XCTAssertEqual(pack.elmProtocols.map(\.id), ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "A", "B", "C"])
        XCTAssertEqual(pack.brandIndex.count, TestData.manifestBrandFiles.count)
        XCTAssertGreaterThanOrEqual(pack.brandIndex.count, 42)
        XCTAssertEqual(pack.brandIndex.filter { !$0.isCommunity }.count, 3)
        XCTAssertNotNil(pack.obdOnUds)
        XCTAssertEqual(pack.diagnostics, [])
    }

    func testAccessors() {
        XCTAssertEqual(pack.pid(0x0C)?.fields.first?.key, "rpm")
        XCTAssertEqual(pack.field("rpm")?.pid.id, 0x0C)
        // The keys this app stored before the package existed still resolve.
        XCTAssertEqual(pack.field("distance_mil")?.field.key, "distance_with_mil")
        XCTAssertEqual(pack.nrc(0x22)?.key, "conditionsNotCorrect")
        XCTAssertEqual(pack.nrc(0x78)?.action, "wait")
        XCTAssertEqual(pack.did(0xF190)?.key, "vin")
        XCTAssertEqual(pack.did(0x0123)?.key, "vehicle_manufacturer_specific")   // a range entry
        XCTAssertEqual(pack.failureType(0x13)?.name, "Circuit open")
        XCTAssertNotNil(pack.dtcTitle("P0301"))
        XCTAssertEqual(pack.dtcTitle("p0301"), pack.dtcTitle("P0301"))
        // The Turkish titles are their own file; a code it lacks falls back to English, not to nothing.
        let turkish = try? XCTUnwrap(pack.dtcTitle("P0301", turkish: true))
        XCTAssertNotEqual(turkish, pack.dtcTitle("P0301"))
        XCTAssertEqual(pack.dtcTitle("P0301", turkish: false), pack.dtcTitle("P0301"))
        XCTAssertNil(pack.dtcTitle("P1234"))
        XCTAssertEqual(pack.mode06Unit(0x24)?.unit, "counts")
        XCTAssertNotNil(pack.monitor(0xA2))
        XCTAssertEqual(pack.infoType(0x02)?.key, "vin")
    }

    /// The compiled-in write policy and the package must agree on what a read is.
    ///
    /// One difference is known and left as it is here, because changing the policy is its own decision:
    /// the package classes 0x23 ReadMemoryByAddress as `security` (it can read out protected memory),
    /// while `WritePolicy` allows it as a read. Anything else that drifts fails this test.
    func testWritePolicyAgreesWithThePackage() {
        XCTAssertEqual(pack.service(0x02)?.access, "read", "freeze frame is a read")
        XCTAssertEqual(pack.service(0x23)?.access, "security")
        XCTAssertFalse(WritePolicy.readServices.contains(0x23), "ReadMemoryByAddress is not a read here either")
        for sid in WritePolicy.readServices {
            if let service = pack.service(sid) {
                XCTAssertEqual(service.access, "read", "service \(String(format: "%02X", sid)) is a read in WritePolicy")
            }
        }
        for sid in WritePolicy.proWriteServices.union([WritePolicy.obdClear]) {
            if let service = pack.service(sid) {
                XCTAssertNotEqual(service.access, "read", "service \(String(format: "%02X", sid)) is a write in WritePolicy")
            }
        }
        XCTAssertEqual(pack.service(WritePolicy.sessionService)?.access, "session")
    }

    func testMissingPackageGivesEmptyTablesAndADiagnostic() {
        let none = DataPackage(root: nil)
        XCTAssertTrue(none.pids.isEmpty)
        XCTAssertNil(none.nrc(0x22))
        XCTAssertNil(none.dtcTitle("P0301"))
        XCTAssertNil(none.version)
        XCTAssertFalse(none.diagnostics.isEmpty)
    }

    func testCorruptFilesGiveEmptyTablesNotACrash() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("obd-data-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in ["uds", "pids"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try "{ not json".write(to: root.appendingPathComponent("uds/nrc.json"), atomically: true, encoding: .utf8)
        try #"{"schema": 2, "pids": []}"#
            .write(to: root.appendingPathComponent("pids/sae_j1979_mode01.json"), atomically: true, encoding: .utf8)
        // One good entry with a key from the future, one with a bad id, one that is not an object.
        try #"{"schema": 1, "dids": [{"id": "F190", "key": "vin", "name": "VIN", "future": 1}, {"id": "ZZ", "key": "x", "name": "bad"}, 7]}"#
            .write(to: root.appendingPathComponent("uds/dids.json"), atomically: true, encoding: .utf8)

        let bad = DataPackage(root: root)
        XCTAssertTrue(bad.nrcs.isEmpty)
        XCTAssertTrue(bad.pids.isEmpty, "another schema version is not read")
        XCTAssertEqual(bad.dids.map(\.key), ["vin"], "unknown keys are ignored and bad entries skipped")
        XCTAssertTrue(bad.mode06Units.isEmpty)
        XCTAssertNil(bad.dtcTitle("P0301"))
        XCTAssertGreaterThanOrEqual(bad.diagnostics.count, 4)
    }

    /// A hand edit of a vendored file must fail here: definitions change in the package, then get synced.
    func testVendoredFilesExistAsListedInTheManifest() {
        XCTAssertFalse(pack.manifestFiles.isEmpty)
        for relative in pack.manifestFiles.keys {
            XCTAssertTrue(FileManager.default.fileExists(atPath: TestData.packageRoot.appendingPathComponent(relative).path),
                          "\(relative) is in MANIFEST.json but not in the package folder")
        }
    }

    // MARK: - Golden vectors

    func testFormulaConformanceVectors() throws {
        let vectors = try TestData.vectors("formula_conformance")
        XCTAssertEqual(vectors.count, 89)
        for v in vectors {
            let text = try XCTUnwrap(v["formula"] as? String)
            let data = TestData.bytes(try XCTUnwrap(v["data"] as? String))
            var outcome = "ok"
            var value: Double?
            do {
                value = try Formula(text)(data)
            } catch Formula.Failure.insufficientData {
                outcome = "insufficient_data"
            } catch {
                outcome = "invalid"
            }
            if let wanted = v["error"] as? String {
                XCTAssertEqual(outcome, wanted, "\(text) on \(data)")
            } else {
                let wanted = try XCTUnwrap(TestData.number(v["expect"]))
                XCTAssertEqual(outcome, "ok", "\(text) on \(data)")
                XCTAssertTrue(value.map { TestData.close($0, wanted) } ?? false, "\(text) on \(data): \(String(describing: value)), want \(wanted)")
            }
        }
    }

    func testMode01Vectors() throws {
        let vectors = try TestData.vectors("mode01_pids")
        XCTAssertEqual(vectors.count, 718)
        var covered = Set<UInt8>()
        for v in vectors {
            let pidText = try XCTUnwrap(v["pid"] as? String)
            let dataText = try XCTUnwrap(v["data"] as? String)
            let id = try XCTUnwrap(UInt8(pidText, radix: 16))
            let data = TestData.bytes(dataText)
            let tag = "PID \(pidText) \(dataText)"
            let pid = try XCTUnwrap(pack.pid(id), tag)
            covered.insert(id)

            if pid.decoder == "supported_bitmap" {
                let got = DataDecode.supportedBitmap(data, base: Int(id)).map { String(format: "%02X", $0) }
                XCTAssertEqual(got, v["expect_supported"] as? [String], tag)
                continue
            }
            if pid.decoder == "monitor_status" {
                let want = try XCTUnwrap(v["expect_status"] as? [String: Any], tag)
                let wantMonitors = try XCTUnwrap(want["monitors"] as? [String: [String: Bool]], tag)
                let got = try DataDecode.monitorStatus(data)
                XCTAssertEqual(got.mil, want["mil"] as? Bool, tag)
                XCTAssertEqual(got.dtcCount, (want["dtc_count"] as? NSNumber)?.intValue, tag)
                XCTAssertEqual(got.ignition, want["ignition"] as? String, tag)
                XCTAssertEqual(Set(got.monitors.map(\.key)), Set(wantMonitors.keys), tag)
                for monitor in got.monitors {
                    XCTAssertEqual(monitor.available, wantMonitors[monitor.key]?["available"], "\(tag) \(monitor.key)")
                    XCTAssertEqual(monitor.complete, wantMonitors[monitor.key]?["complete"], "\(tag) \(monitor.key)")
                }
                continue
            }

            let got = Dictionary(uniqueKeysWithValues: try DataDecode.decodeFields(pid, data).map { ($0.key, $0) })
            let want = try XCTUnwrap(v["expect"] as? [String: Any], tag)
            // Exactly these fields: one that is absent (support bit clear, bytes missing) must not appear.
            XCTAssertEqual(Set(got.keys), Set(want.keys), tag)
            for (key, expected) in want {
                guard let field = got[key] else { continue }
                if let object = expected as? [String: Any] {
                    if let flags = object["flags"] as? [String] { XCTAssertEqual(field.flags, flags, "\(tag) \(key)") }
                    if object.keys.contains("label") { XCTAssertEqual(field.label, object["label"] as? String, "\(tag) \(key)") }
                    if let text = object["value"] as? String {
                        XCTAssertEqual(field.text, text, "\(tag) \(key)")
                    } else if let number = TestData.number(object["value"]) {
                        XCTAssertTrue(field.number.map { TestData.close($0, number) } ?? false, "\(tag) \(key): \(String(describing: field.number)), want \(number)")
                    }
                } else if let text = expected as? String {
                    XCTAssertEqual(field.text, text, "\(tag) \(key)")
                } else {
                    let number = try XCTUnwrap(TestData.number(expected), "\(tag) \(key)")
                    XCTAssertTrue(field.number.map { TestData.close($0, number) } ?? false, "\(tag) \(key): \(String(describing: field.number)), want \(number)")
                }
            }
        }
        // The vector file promises full coverage; hold it to that.
        for pid in pack.pids where !pid.fields.isEmpty || pid.decoder != nil {
            XCTAssertTrue(covered.contains(pid.id), "no golden vector for PID \(String(format: "%02X", pid.id))")
        }
    }

    func testDTCVectors() throws {
        let vectors = try TestData.vectors("dtc")
        XCTAssertEqual(vectors.count, 108)
        for v in vectors {
            // Failure-type bytes: name (nil = no entry of its own) and the category the byte falls in.
            if let ftbText = v["ftb"] as? String {
                let ftb = try XCTUnwrap(UInt8(ftbText, radix: 16))
                XCTAssertEqual(pack.failureType(ftb)?.name, v["name"] as? String, "FTB \(ftbText)")
                XCTAssertEqual(pack.failureCategory(ftb)?.name, v["category"] as? String, "FTB \(ftbText) category")
                if let name = v["name"] as? String { XCTAssertEqual(FailureType.names[ftb], name, "compiled-in FTB \(ftbText)") }
                continue
            }
            let code = try XCTUnwrap(v["code"] as? String)
            if let raw = v["bytes"] as? String {
                let b = TestData.bytes(raw)
                XCTAssertEqual(DataDecode.dtcCode(b[0], b[1]), code, raw)
                XCTAssertEqual(OBD.j2012Code(b[0], b[1]), code, "the Mode 03 renderer must agree: \(raw)")
            }
            if let owner = v["owner"] as? String {
                XCTAssertEqual(pack.dtcOwner(code).rawValue, owner, code)
            }
        }
        for malformed in ["P030", "X0300", "P4000", "P03G0", ""] {
            XCTAssertEqual(pack.dtcOwner(malformed), .unknown, malformed)
        }
    }

    func testMode06UnitVectors() throws {
        let vectors = try TestData.vectors("mode06_units")
        XCTAssertEqual(vectors.count, 101)
        for v in vectors {
            let unitText = try XCTUnwrap(v["unit"] as? String)
            let rawText = try XCTUnwrap(v["raw"] as? String)
            let unit = try XCTUnwrap(pack.mode06Unit(try XCTUnwrap(UInt8(unitText, radix: 16))), "unit \(unitText)")
            let got = DataDecode.mode06Value(try XCTUnwrap(Int(rawText, radix: 16)), unit: unit)
            let want = try XCTUnwrap(TestData.number(v["expect"]))
            XCTAssertTrue(TestData.close(got, want), "unit \(unitText) raw \(rawText): \(got), want \(want)")
        }
    }

    // MARK: - Decoder semantics the vectors do not pin on their own

    private func field(_ json: String) throws -> FieldDef {
        try JSONDecoder().decode(FieldDef.self, from: Data(json.utf8))
    }

    /// As `obd_decode.py`: a label or a bit set is read off a whole, non-negative number only.
    func testEnumAndFlagsNeedAWholeNumber() throws {
        let flags = try field(#"{"key":"f","name":"f","formula":"A/2","flags":[{"bit":0,"key":"b0","name":"b0"},{"bit":1,"key":"b1","name":"b1"}]}"#)
        XCTAssertEqual(try DataDecode.decodeField(flags, [0x06])?.flags, ["b0", "b1"])   // 3
        XCTAssertEqual(try DataDecode.decodeField(flags, [0x05])?.flags, [], "2.5 is not truncated to 2")
        let negative = try field(#"{"key":"f","name":"f","formula":"0-A","flags":[{"bit":0,"key":"b0","name":"b0"}]}"#)
        XCTAssertEqual(try DataDecode.decodeField(negative, [0x01])?.flags, [], "a bit set is never negative")
        let labels = try field(#"{"key":"e","name":"e","formula":"A/2","enum":{"1":"one","-1":"minus"}}"#)
        XCTAssertEqual(try DataDecode.decodeField(labels, [0x02])?.label, "one")
        XCTAssertNil(try DataDecode.decodeField(labels, [0x03])?.label, "1.5 has no label")
        let signed = try field(#"{"key":"e","name":"e","formula":"0-A","enum":{"-1":"minus"}}"#)
        XCTAssertEqual(try DataDecode.decodeField(signed, [0x01])?.label, "minus")
    }

    func testTextFieldsAreNilWhenEmptyAndNeverTrap() throws {
        let ascii = try field(#"{"key":"t","name":"t","text":"ascii","offset":1,"length":4}"#)
        XCTAssertEqual(try DataDecode.decodeField(ascii, [0x00, 0x41, 0x42, 0x20, 0x00])?.text, "AB")
        XCTAssertNil(try DataDecode.decodeField(ascii, [0x00, 0x00, 0xFF, 0x00, 0x20]), "padding only is no text")
        XCTAssertNil(try DataDecode.decodeField(ascii, [0x41]), "offset past the end")
        let hex = try field(#"{"key":"t","name":"t","text":"hex","offset":0,"length":2}"#)
        XCTAssertEqual(try DataDecode.decodeField(hex, [0x00, 0xAB, 0xCD])?.text, "00AB")
        // Not possible under the schema, but a definition is data and must not be able to crash the app.
        for bad in [#"{"key":"t","name":"t","text":"hex","offset":-3,"length":2}"#,
                    #"{"key":"t","name":"t","text":"hex","offset":1,"length":-2}"#,
                    #"{"key":"t","name":"t","text":"ascii","offset":2,"length":9223372036854775807}"#] {
            _ = try DataDecode.decodeField(try field(bad), [0x41, 0x42, 0x43])
        }
        XCTAssertEqual(try DataDecode.decodeField(try field(#"{"key":"t","name":"t","text":"hex","offset":-3,"length":2}"#), [0x41, 0x42, 0x43])?.text, "4142")
        XCTAssertNil(try DataDecode.decodeField(try field(#"{"key":"t","name":"t","text":"hex","offset":1,"length":-2}"#), [0x41, 0x42, 0x43]))
    }

    func testSupportBitmapNeverNamesAnIdPastFF() {
        XCTAssertEqual(DataDecode.supportedBitmap([0x00, 0x00, 0x00, 0x03], base: 0xE0), [0xFF])
        XCTAssertEqual(DataDecode.supportedBitmap([0xFF, 0xFF, 0xFF, 0xFF], base: 0xE0).max(), 0xFF)
        XCTAssertEqual(DataDecode.supportedBitmap([0xFF, 0xFF, 0xFF, 0xFF], base: 0xE0).count, 31)
    }

    // MARK: - Attribution

    /// The licences screen and the notices file name every source whose licence asks for it, in both
    /// languages: OBDb (CC-BY-SA-4.0, with the change made), ddt4all (GPL-3.0, facts only), the VAG VIN
    /// data, and the fault-code sources of dtc/NOTICE.md.
    func testAttributionIsShown() throws {
        let root = TestData.sourceRoot.appendingPathComponent("OpenCar")
        let notices = try String(contentsOf: root.appendingPathComponent("Resources/THIRD_PARTY_NOTICES.txt"), encoding: .utf8)
        for name in ["OBDb", "CC-BY-SA-4.0", "ddt4all", "GPL-3.0", "vag-vin.json", "OBDex", "dtc/NOTICE.md"] {
            XCTAssertTrue(notices.contains(name), name)
        }
        for language in ["en", "tr"] {
            let strings = try String(contentsOf: root.appendingPathComponent("\(language).lproj/Localizable.strings"), encoding: .utf8)
            func value(_ key: String) -> String {
                strings.split(separator: "\n").first { $0.hasPrefix("\"\(key)\" = ") }.map(String.init) ?? ""
            }
            let obdb = value("DATA_SOURCES_OBDB")
            for part in ["obdb_*", "https://github.com/OBDb", "OBDb", "CC-BY-SA-4.0", "https://creativecommons.org/licenses/by-sa/4.0/"] {
                XCTAssertTrue(obdb.contains(part), "\(language) \(part)")
            }
            XCTAssertTrue(value("DATA_SOURCES_RENAULT").contains("https://github.com/cedricp/ddt4all"), language)
            XCTAssertTrue(value("DATA_SOURCES_RENAULT").contains("GPL-3.0"), language)
            XCTAssertTrue(value("DATA_SOURCES_VAG").contains("Bitwerk"), language)
            XCTAssertTrue(value("DATA_SOURCES_DTC").contains("OBDex"), language)
            XCTAssertTrue(value("BRAND_COMMUNITY").count > 0, language)
        }
        // The package's own notices travel with the data and are readable from the screen.
        XCTAssertFalse(pack.noticeParagraphs("brands/NOTICE.md").isEmpty)
        XCTAssertFalse(pack.noticeParagraphs("dtc/NOTICE.md").isEmpty)
    }

    // MARK: - Brand vectors

    /// Every `vectors/brands_*.json` file through the brand loader and decoder, the way the package's own
    /// validator runs them: the response minus `skip` bytes (default: the request's length).
    func testBrandVectors() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: TestData.vectorRoot.appendingPathComponent("vectors").path)
            .filter { $0.hasPrefix("brands_") && $0.hasSuffix(".json") }.sorted()
        XCTAssertEqual(names.map { "vectors/\($0)" }, TestData.manifestBrandVectorFiles)
        XCTAssertGreaterThanOrEqual(names.count, 39)
        var count = 0
        for name in names {
            let data = try Data(contentsOf: TestData.vectorRoot.appendingPathComponent("vectors/\(name)"))
            let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let target = try XCTUnwrap(doc["target"] as? String, name)
            let module = try XCTUnwrap(pack.brandModule(id: BrandModule.id(path: target)), "\(name): no module \(target)")
            for v in try XCTUnwrap(doc["vectors"] as? [[String: Any]]) {
                count += 1
                let key = try XCTUnwrap(v["parameter"] as? String)
                let parameter = try XCTUnwrap(module.parameter(key), "\(target) \(key)")
                let request = try BrandRead.requestBytes(parameter)
                let response = TestData.bytes(try XCTUnwrap(v["response"] as? String))
                guard case .values(let values) = BrandRead.decode(parameter, request: request, response: response) else {
                    XCTFail("\(target) \(key): \(BrandRead.decode(parameter, request: request, response: response))")
                    continue
                }
                let got = Dictionary(values.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
                for (field, want) in try XCTUnwrap(v["expect"] as? [String: Any]) {
                    let tag = "\(target) \(key).\(field)"
                    let value = try XCTUnwrap(got[field], tag)
                    if let text = want as? String {
                        XCTAssertEqual(value.text, text, tag)
                    } else {
                        let number = try XCTUnwrap(TestData.number(want), tag)
                        XCTAssertTrue(value.number.map { TestData.close($0, number) } ?? false, "\(tag): \(String(describing: value.number)), want \(number)")
                    }
                }
            }
        }
        // Every vector the files hold was run (2026.12.2: 167 for the hand-made files, 2,349 recorded by
        // OBDb contributors for the share-alike packs).
        XCTAssertEqual(count, TestData.rawBrandVectorCount)
        XCTAssertGreaterThanOrEqual(count, 2516)
        pack.releaseBrandModule()
    }

    /// How a negative response is classified with the NRC table. The `sequences` list of the same file
    /// (waiting out 0x78, retrying after 0x21) is run in `ElmReplyTests`.
    func testNRCClassificationVectors() throws {
        let vectors = try TestData.vectors("uds_nrc")
        XCTAssertEqual(vectors.count, 47)
        for v in vectors {
            let response = try XCTUnwrap(v["response"] as? String)
            let got = DataDecode.negative(TestData.bytes(response), nrcs: pack.nrcs)
            if v["malformed"] as? Bool == true || v["negative"] as? Bool == false {
                XCTAssertNil(got, "\(response) is not a negative response")
                continue
            }
            let negative = try XCTUnwrap(got, response)
            XCTAssertEqual(String(format: "%02X", negative.service), v["service"] as? String, response)
            XCTAssertEqual(String(format: "%02X", negative.nrc), v["nrc"] as? String, response)
            XCTAssertEqual(negative.key, v["key"] as? String, response)
            XCTAssertEqual(negative.action, v["action"] as? String, response)
        }
    }
}
