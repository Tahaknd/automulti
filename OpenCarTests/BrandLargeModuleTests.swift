import XCTest
@testable import OpenCar

/// The share-alike packs: an index instead of decoding everything, rows for this vehicle, and reading
/// in runs with a memory of what is not there.
final class BrandLargeModuleTests: XCTestCase {
    private var pack: DataPackage { TestData.package }

    private func module(_ json: String, path: String = "brands/test/big.json") throws -> BrandModule {
        BrandModule(path: path, file: try JSONDecoder().decode(BrandFile.self, from: Data(json.utf8)))
    }

    // MARK: - Index

    /// One line per brand file, made without decoding the rows, and saying the same as the file.
    func testIndexAgreesWithTheFiles() throws {
        let index = pack.brandIndex
        XCTAssertEqual(index.map(\.path), TestData.manifestBrandFiles)
        XCTAssertEqual(index.map(\.path), index.map(\.path).sorted())
        XCTAssertEqual(Set(index.map(\.id)).count, index.count)
        for entry in index {
            let module = try XCTUnwrap(TestData.brandModules.first { $0.id == entry.id }, entry.id)
            XCTAssertEqual(entry.parameterCount, module.parameters.count, entry.id)
            XCTAssertEqual(entry.ecuCount, module.ecus.count, entry.id)
            XCTAssertEqual(entry.title, module.title, entry.id)
            XCTAssertEqual(entry.status, module.file.status, entry.id)
            XCTAssertEqual(entry.wmi, module.file.wmi, entry.id)
            XCTAssertEqual(entry.license, module.file.license, entry.id)
            XCTAssertEqual(entry.isCommunity, module.isCommunity, entry.id)
            XCTAssertEqual(entry.isAddressingTable, module.isAddressingTable, entry.id)
            XCTAssertEqual(entry.sha, pack.manifestFiles[entry.path], entry.id)
            XCTAssertFalse(entry.credit.isEmpty, entry.id)
        }
        XCTAssertEqual(pack.diagnostics, [])
    }

    /// The fourteen OBDb packs: named `obdb_*`, stamped CC-BY-SA-4.0, credited to OBDb's contributors,
    /// and shown as unverified community data. No other file carries the stamp.
    func testShareAlikePacksCarryTheirLicenceAndStanding() {
        let packs = pack.brandIndex.filter { $0.license != nil }
        let raw = TestData.manifestBrandFiles.map { ($0, TestData.rawBrandFile($0)) }.filter { $0.1.license != nil }
        XCTAssertEqual(packs.map(\.path), raw.map(\.0))
        XCTAssertEqual(packs.map(\.parameterCount), raw.map(\.1.rows))
        XCTAssertGreaterThanOrEqual(packs.count, 14)
        for entry in packs {
            XCTAssertEqual(entry.license, "CC-BY-SA-4.0", entry.id)
            XCTAssertEqual(entry.credit, "OBDb contributors", entry.id)
            XCTAssertTrue(entry.isCommunity, entry.id)
            XCTAssertTrue(entry.path.split(separator: "/").last?.hasPrefix("obdb_") ?? false, entry.id)
        }
        for entry in pack.brandIndex where entry.license == nil {
            XCTAssertFalse(entry.path.contains("/obdb_"), entry.id)
        }
        // Licences are not shown in the app: the credit line names only whose work it is.
        for entry in pack.brandIndex {
            for licence in ["CC-BY-SA", "GPL", "MIT", "Apache", "CC0"] {
                XCTAssertFalse(entry.credit.contains(licence), "\(entry.id) \(licence)")
            }
        }
        XCTAssertEqual(BrandCredit.holder("OBDb contributors, Audi (signalsets/v3/default.json) at commit 13997b7"), "OBDb contributors")
        XCTAssertEqual(BrandCredit.holder("evDash at commit 0f4ca24"), "evDash")
        XCTAssertEqual(pack.brandIndex.first { $0.id == "renault/can_ecus" }?.credit, "ddt4all")
    }

    /// Several modules match one vehicle, and all of them are listed, by brand.
    func testSeveralModulesMatchOneVehicle() {
        let modules = pack.brandIndex.filter { !$0.isAddressingTable }
        let vw = BrandSelection.modules(vin: "WVWZZZAUZHW000001", chosen: [], in: modules)
        XCTAssertEqual(Set(vw.map(\.id)), ["vag/identification", "vag/obdb_vag_engine", "vag/obdb_vag_other", "vag/obdb_vag_transmission"])
        let groups = BrandDisplay.groups(BrandSelection.modules(vin: "WVWZZZAUZHW000001", chosen: ["toyota/obdb_toyota"], in: modules))
        XCTAssertEqual(groups.map(\.id), ["toyota", "vag"])
        XCTAssertEqual(groups.map(\.entries.count), [1, 4])
        XCTAssertEqual(BrandDisplay.groups([]).count, 0)
        XCTAssertEqual(BrandDisplay.groups(pack.brandIndex.filter { $0.brand == "psa_opel" }).first?.title, "PSA / OPEL")
    }

    /// `renault/can_ecus` has control units and no rows: it loads, it plans nothing, and it is not
    /// offered as a module — a Renault VIN selects the Renault modules without it.
    func testAnAddressTableIsNotAModule() throws {
        let entry = try XCTUnwrap(pack.brandIndex.first { $0.id == "renault/can_ecus" })
        XCTAssertTrue(entry.isAddressingTable)
        XCTAssertEqual(entry.ecuCount, 217)
        XCTAssertEqual(entry.parameterCount, 0)
        XCTAssertEqual(pack.brandIndex.filter(\.isAddressingTable).map(\.id), ["renault/can_ecus"])
        let table = try XCTUnwrap(pack.brandModule(id: entry.id))
        XCTAssertTrue(table.isAddressingTable)
        XCTAssertEqual(table.ecus.count, 217)
        for headerLen in [3, 8] {
            XCTAssertEqual(BrandRead.plan(table, headerLen: headerLen, extendedSessionPermitted: true, pro: true), BrandRead.Plan())
        }
        XCTAssertEqual(BrandDisplay.rows(table, outcomes: [:]), [])
        XCTAssertEqual(BrandDisplay.categories(table.parameters), [])
        XCTAssertTrue(entry.matches(vin: "VF1RFB00000000001"), "its VIN prefixes are Renault's, so it has to be left out by kind")
        let offered = BrandSelection.modules(vin: "VF1RFB00000000001", chosen: [], in: pack.brandIndex.filter { !$0.isAddressingTable })
        XCTAssertFalse(offered.contains { $0.id == entry.id })
        XCTAssertTrue(offered.contains { $0.id == "renault/obdb_renault_engine" })
        pack.releaseBrandModule()
    }

    /// The index is kept on disk under the package version and read back instead of the brand files;
    /// a copy made from other files is not used.
    func testIndexIsKeptOnDiskUnderThePackageVersion() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("brand-index-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stale = folder.appendingPathComponent("brand-index-1999.1.1.json")
        try Data("{}".utf8).write(to: stale)

        let first = DataPackage(root: TestData.packageRoot, cacheDirectory: folder)
        XCTAssertFalse(first.brandIndexReady)
        let built = first.brandIndex
        XCTAssertTrue(first.brandIndexReady)
        XCTAssertEqual(built, pack.brandIndex)
        let version = try XCTUnwrap(pack.version)
        let file = folder.appendingPathComponent(BrandIndexCache.fileName(version: version))
        XCTAssertEqual(file.lastPathComponent, "brand-index-\(version).json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path), "an index of another version is removed")
        XCTAssertLessThan(try Data(contentsOf: file).count, 100_000, "the index is small: it is what a start reads")

        // Proof that the second start reads the kept file: a title changed in it comes back changed.
        let kept = try JSONDecoder().decode(BrandIndexCache.self, from: Data(contentsOf: file))
        XCTAssertEqual(kept.version, version)
        XCTAssertEqual(kept.entries, built)
        var text = try XCTUnwrap(String(data: try Data(contentsOf: file), encoding: .utf8))
        let title = try XCTUnwrap(built.first?.title)
        let escaped = try XCTUnwrap(String(data: JSONEncoder().encode(title), encoding: .utf8))
        XCTAssertTrue(text.contains(escaped))
        text = text.replacingOccurrences(of: escaped, with: "\"read from the kept index\"")
        try Data(text.utf8).write(to: file)
        XCTAssertEqual(DataPackage(root: TestData.packageRoot, cacheDirectory: folder).brandIndex.first?.title, "read from the kept index")

        // Made from other files (one hash differs): not used, built again and written again.
        let other = BrandIndexCache(version: kept.version, files: kept.files.mapValues { _ in "0" }, entries: [], notes: [])
        try JSONEncoder().encode(other).write(to: file)
        XCTAssertEqual(DataPackage(root: TestData.packageRoot, cacheDirectory: folder).brandIndex, built)
        XCTAssertEqual(try JSONDecoder().decode(BrandIndexCache.self, from: Data(contentsOf: file)).entries, built)
        // Not JSON at all: the same.
        try Data("not an index".utf8).write(to: file)
        XCTAssertEqual(DataPackage(root: TestData.packageRoot, cacheDirectory: folder).brandIndex, built)
        // Nowhere to keep it: built every time, never a crash.
        XCTAssertEqual(DataPackage(root: TestData.packageRoot).brandIndex, built)
        XCTAssertEqual(DataPackage(root: nil, cacheDirectory: folder).brandIndex, [])
    }

    /// A module is decoded when asked for, and only the last one is kept.
    func testModulesAreDecodedOneAtATime() throws {
        let fresh = DataPackage(root: TestData.packageRoot)
        let engine = try XCTUnwrap(fresh.brandModule(id: "vag/obdb_vag_engine"))
        XCTAssertEqual(engine.parameters.count, 1035)
        XCTAssertEqual(engine.parameter("engine_7e0_22028d")?.request, "22028D")
        XCTAssertNil(engine.parameter("no such row"))
        XCTAssertEqual(try XCTUnwrap(fresh.brandModule(id: "toyota/obdb_toyota")).parameters.count, 732)
        XCTAssertNil(fresh.brandModule(id: "vag/no_such_module"))
        XCTAssertNil(fresh.brandModule(id: "../../etc/passwd"))
        fresh.releaseBrandModule()
        XCTAssertEqual(fresh.brandModule(id: "vag/obdb_vag_engine")?.parameters.count, 1035)
        XCTAssertEqual(fresh.diagnostics, [])
        XCTAssertEqual(fresh.noticeParagraphs("brands/NOTICE.md").first, "# Third-party data in `brands/` — attribution and licences")
        XCTAssertTrue(fresh.noticeParagraphs("brands/NOTICE.md").contains { $0.contains("creativecommons.org/licenses/by-sa/4.0") && $0.contains("https://github.com/OBDb") })
        XCTAssertFalse(fresh.noticeParagraphs("dtc/NOTICE.md").isEmpty)
        XCTAssertEqual(fresh.noticeParagraphs("MANIFEST.json"), [])
        XCTAssertEqual(fresh.noticeParagraphs("../NOTICE.md"), [])
    }

    // MARK: - Rows for this vehicle

    func testYears() {
        for (text, year, want) in [
            ("2019-", 2019, true), ("2019-", 2018, false), ("-2018", 2018, true), ("-2018", 2019, false),
            ("2015-2017", 2016, true), ("2015-2017", 2018, false), ("2016", 2016, true), ("2016", 2017, false),
            ("-2012, 2019-", 2011, true), ("-2012, 2019-", 2015, false), ("-2012, 2019-", 2020, true),
            ("2011, 2013, 2015", 2013, true), ("2011, 2013, 2015", 2014, false),
            // Not years: excludes nothing.
            ("early cars", 2015, true), ("", 2015, true), ("2019-2015", 2016, true),
        ] {
            XCTAssertEqual(BrandApplies.years(text, include: year), want, "\(text) \(year)")
        }
        XCTAssertTrue(BrandApplies.years(nil, include: 2020))
    }

    func testModels() {
        XCTAssertTrue(BrandApplies.models([], include: "A3"))
        XCTAssertTrue(BrandApplies.models(["Audi A3", "Audi Q2"], include: "A3"))
        XCTAssertTrue(BrandApplies.models(["Audi A3 e tron"], include: "A3"))
        XCTAssertTrue(BrandApplies.models(["Audi A3"], include: "Audi A3 Sportback", make: "Audi"))
        XCTAssertTrue(BrandApplies.models(["Volkswagen ID.4"], include: "id.4"))
        XCTAssertFalse(BrandApplies.models(["Audi A4", "Audi Q2"], include: "A3"))
        XCTAssertFalse(BrandApplies.models(["Audi A30"], include: "A3"), "whole words only")
        XCTAssertTrue(BrandApplies.models(["Audi A4"], include: "Audi", make: "Audi"), "the make alone is not a model")
        XCTAssertFalse(BrandApplies.Vehicle(make: "Audi", model: "", year: nil).narrows)
        XCTAssertTrue(BrandApplies.Vehicle(make: nil, model: nil, year: 2017).narrows)
    }

    /// On the package's own rows: a row without `models` / `years` is for every car; the others are
    /// shown only to the cars they name, unless everything is asked for.
    func testRowsAreNarrowedToTheVehicle() throws {
        let engine = try XCTUnwrap(TestData.brandModules.first { $0.id == "vag/obdb_vag_engine" })
        let unknown = BrandApplies.Vehicle()
        XCTAssertEqual(BrandDisplay.shown(engine, vehicle: unknown, allModels: false, category: nil, search: "").count, engine.parameters.count)
        let general = engine.parameters.filter { $0.models.isEmpty && $0.years == nil }
        let specific = engine.parameters.filter { !$0.models.isEmpty || $0.years != nil }
        XCTAssertGreaterThan(general.count, 0)
        XCTAssertGreaterThan(specific.count, 0)

        let a4 = BrandApplies.Vehicle(make: "Audi", model: "A4", year: 2017)
        let shown = BrandDisplay.shown(engine, vehicle: a4, allModels: false, category: nil, search: "")
        XCTAssertTrue(Set(general.map(\.key)).isSubset(of: Set(shown.map(\.key))), "rows without models or years apply to all")
        XCTAssertLessThan(shown.count, engine.parameters.count)
        XCTAssertTrue(shown.allSatisfy { BrandApplies.years($0.years, include: 2017) })
        XCTAssertTrue(shown.allSatisfy { $0.models.isEmpty || $0.models.contains { $0.contains("A4") } })
        XCTAssertEqual(BrandDisplay.shown(engine, vehicle: a4, allModels: true, category: nil, search: "").count, engine.parameters.count)
        // Only the year known: rows are held against the year alone.
        let byYear = BrandDisplay.shown(engine, vehicle: .init(make: nil, model: nil, year: 2017), allModels: false, category: nil, search: "")
        XCTAssertGreaterThanOrEqual(byYear.count, shown.count)
        XCTAssertTrue(byYear.allSatisfy { BrandApplies.years($0.years, include: 2017) })

        // Category and search narrow further, and the categories add up.
        let categories = BrandDisplay.categories(engine.parameters)
        XCTAssertEqual(categories.map(\.count).reduce(0, +), engine.parameters.count)
        XCTAssertEqual(categories.map(\.count), categories.map(\.count).sorted(by: >))
        let first = try XCTUnwrap(categories.first)
        let inCategory = BrandDisplay.shown(engine, vehicle: unknown, allModels: false, category: first.id, search: "")
        XCTAssertEqual(inCategory.count, first.count)
        let found = BrandDisplay.shown(engine, vehicle: unknown, allModels: false, category: nil, search: "22028d")
        XCTAssertFalse(found.isEmpty)
        XCTAssertTrue(found.allSatisfy { $0.request == "22028D" }, "a request can be searched for; its variants come with it")
        XCTAssertEqual(BrandDisplay.shown(engine, vehicle: unknown, allModels: false, category: nil, search: "charge AIR").isEmpty, false)
        XCTAssertEqual(BrandDisplay.shown(engine, vehicle: unknown, allModels: false, category: nil, search: "zzzz no such row").count, 0)
        XCTAssertEqual(BrandDisplay.categoryName("cruise_control"),
                       AppLanguage.pick("Cruise control", "Hız sabitleyici"))
        XCTAssertEqual(BrandDisplay.categoryName("something_new"), "Something New")
        XCTAssertNotNil(specific.compactMap(BrandDisplay.scope).first)
        XCTAssertNil(general.first.flatMap(BrandDisplay.scope))
    }

    // MARK: - Runs

    private let two = #"""
    {"schema":1,"kind":"brand","brand":"test","status":"community","license":"CC-BY-SA-4.0","makes":[],"wmi":[],
     "ecus":[{"key":"engine","name":"Engine","tx":"7E0","rx":"7E8","bus":"obd_can"},
             {"key":"absent","name":"Not fitted","tx":"7E3","rx":"7EB","bus":"obd_can"},
             {"key":"lost","name":"No response id","tx":"7E5","bus":"obd_can"}],
     "parameters":[
      {"key":"e1","name":"e1","ecu":"engine","service":"22","request":"22F101","fields":[{"key":"v","name":"v","formula":"A"}],"models":["Audi A3"],"years":"2019-","category":"engine"},
      {"key":"e2","name":"e2","ecu":"engine","service":"22","request":"22F102","fields":[{"key":"v","name":"v","formula":"A"}]},
      {"key":"e3","name":"e3","ecu":"engine","service":"22","request":"22F103","fields":[{"key":"v","name":"v","formula":"A"}]},
      {"key":"e4","name":"e4","ecu":"engine","service":"22","request":"22F104","fields":[{"key":"v","name":"v","formula":"A"}]},
      {"key":"x1","name":"x1","ecu":"engine","service":"22","request":"22F105","session":"extended","fields":[{"key":"v","name":"v","formula":"A"}]},
      {"key":"a1","name":"a1","ecu":"absent","service":"22","request":"22F101","fields":[]},
      {"key":"a2","name":"a2","ecu":"absent","service":"22","request":"22F102","fields":[]},
      {"key":"a3","name":"a3","ecu":"absent","service":"22","request":"22F103","fields":[]},
      {"key":"a4","name":"a4","ecu":"absent","service":"22","request":"22F104","fields":[]},
      {"key":"a5","name":"a5","ecu":"absent","service":"22","request":"22F105","fields":[]},
      {"key":"l1","name":"l1","ecu":"lost","service":"22","request":"22F101","fields":[]},
      {"key":"w1","name":"w1","ecu":"engine","service":"2E","request":"2EF10100","fields":[]}
     ]}
    """#

    /// `only` limits a plan to the rows asked for, and never lets through what the whole plan refuses.
    func testAPlanForChosenRows() throws {
        let module = try module(two)
        XCTAssertEqual(module.file.license, "CC-BY-SA-4.0")
        XCTAssertEqual(module.parameter("e1")?.models, ["Audi A3"])
        XCTAssertEqual(module.parameter("e1")?.years, "2019-")
        let whole = BrandRead.plan(module, headerLen: 3, extendedSessionPermitted: true)
        XCTAssertEqual(whole.ecus.map(\.ecu), ["engine", "absent"])
        XCTAssertEqual(whole.skipped["l1"], .noResponseID)
        guard case .invalidRequest? = whole.skipped["w1"] else { return XCTFail("a write row in a file is never planned") }
        let some = BrandRead.plan(module, headerLen: 3, extendedSessionPermitted: true, only: ["e2", "x1", "l1", "w1", "nope"])
        XCTAssertEqual(some.ecus.count, 1)
        XCTAssertEqual(some.ecus[0].steps, [.init(parameter: "e2", request: [0x22, 0xF1, 0x02])])
        XCTAssertEqual(some.ecus[0].extendedSteps, [.init(parameter: "x1", request: [0x22, 0xF1, 0x05])])
        XCTAssertEqual(Set(some.skipped.keys), ["l1", "w1"])
        XCTAssertEqual(BrandRead.plan(module, headerLen: 3, extendedSessionPermitted: true, only: []), BrandRead.Plan())
        // The session rule is the same for a chosen row as for all of them.
        XCTAssertEqual(BrandRead.plan(module, headerLen: 3, extendedSessionPermitted: false, only: ["x1"]).skipped["x1"], .sessionNotPermitted)
    }

    /// A run is at most the cap; the rest comes back as "later", in order, and nothing is lost or doubled.
    func testARunIsCapped() throws {
        let engine = try XCTUnwrap(TestData.brandModules.first { $0.id == "vag/obdb_vag_other" })
        let full = BrandRead.plan(engine, headerLen: 3, extendedSessionPermitted: true)
        let all = full.ecus.flatMap { $0.steps + $0.extendedSteps }.map(\.parameter)
        XCTAssertGreaterThan(all.count, 5 * BrandRun.cap)
        XCTAssertEqual(BrandRun.cap, 40)
        var wanted = all
        var seen: [String] = []
        var runs = 0
        while !wanted.isEmpty {
            let plan = BrandRead.plan(engine, headerLen: 3, extendedSessionPermitted: true, only: Set(wanted))
            let (now, later) = BrandRun.take(plan, module: engine.id, memory: .init())
            let asked = now.ecus.flatMap { $0.steps + $0.extendedSteps }.map(\.parameter)
            XCTAssertLessThanOrEqual(asked.count, BrandRun.cap)
            XCTAssertFalse(asked.isEmpty)
            XCTAssertTrue(now.ecus.allSatisfy { !$0.steps.isEmpty || !$0.extendedSteps.isEmpty })
            XCTAssertEqual(asked.count + later.count, wanted.count)
            for ecu in now.ecus {
                // Still the file's bytes, still only reads.
                for step in ecu.steps + ecu.extendedSteps {
                    XCTAssertEqual(Bytes.hex(step.request), engine.parameter(step.parameter)?.request)
                    XCTAssertTrue(BrandRead.isPermitted(step.request))
                }
                // A row that needs the session stays in the session list.
                XCTAssertTrue(ecu.extendedSteps.allSatisfy { engine.parameter($0.parameter)?.needsExtendedSession == true })
                XCTAssertTrue(ecu.steps.allSatisfy { engine.parameter($0.parameter)?.needsExtendedSession == false })
            }
            seen += asked
            wanted = later
            runs += 1
        }
        XCTAssertEqual(seen.sorted(), all.sorted())
        XCTAssertEqual(Set(seen).count, seen.count)
        XCTAssertEqual(runs, (all.count + BrandRun.cap - 1) / BrandRun.cap)
        let small = BrandRun.take(full, module: engine.id, memory: .init(), cap: 3)
        XCTAssertEqual(small.now.ecus.flatMap { $0.steps + $0.extendedSteps }.count, 3)
        XCTAssertEqual(small.now.skipped, full.skipped)
    }

    /// What a run learns: a unit that answers nothing is left alone after three rows, a row the vehicle
    /// refuses with `7F 22 31` (or gives no data for, while its unit answers) is not asked again, and a
    /// run that was stopped gives back the rows it did not reach.
    func testWhatARunRemembers() throws {
        let module = try module(two)
        let plan = BrandRead.plan(module, headerLen: 3, extendedSessionPermitted: true)
        let engine = try XCTUnwrap(plan.ecus.first { $0.ecu == "engine" })
        let absent = try XCTUnwrap(plan.ecus.first { $0.ecu == "absent" })
        var memory = BrandRun.Memory()
        var result = BrandRun.Result()
        /// Asked, and nothing came back.
        let none: [UInt8]? = nil

        // The engine: a value, 7F 22 31, no data, 7F 22 33; the session row answered.
        var left = BrandRun.fold(engine, answers: ["e1": [0x62, 0xF1, 0x01, 0x2A], "e2": [0x7F, 0x22, 0x31], "e3": none,
                                                   "e4": [0x7F, 0x22, 0x33], "x1": [0x62, 0xF1, 0x05, 0x01]],
                                 sessionRefused: false, blocked: nil, cancelled: false, module: module, result: &result, memory: &memory)
        XCTAssertEqual(left, [])
        XCTAssertEqual(result.outcomes["e2"], .refused(0x31))
        XCTAssertEqual(result.outcomes["e3"], .silent)
        XCTAssertEqual(result.outcomes["e4"], .refused(0x33))
        XCTAssertEqual(memory.notOnVehicle[module.id], ["e2", "e3"], "security access denied is not 'not there'")
        XCTAssertTrue(memory.heard.contains("7E0/7E8"))
        XCTAssertFalse(memory.isSilent(engine))
        XCTAssertEqual(BrandDisplay.lines(try XCTUnwrap(module.parameter("e1")), outcome: result.outcomes["e1"]).map(\.value), ["42"])
        XCTAssertEqual(BrandDisplay.remark(outcome: result.outcomes["e2"], skip: nil), OBD.nrcLabel(0x31))
        XCTAssertNil(BrandDisplay.remark(outcome: result.outcomes["e1"], skip: nil))
        XCTAssertNil(BrandDisplay.remark(outcome: nil, skip: nil))

        // The unit that is not fitted: the adapter gave up after three silent rows; the other two were not asked.
        left = BrandRun.fold(absent, answers: ["a1": none, "a2": none, "a3": none], sessionRefused: false, blocked: nil,
                             cancelled: false, module: module, result: &result, memory: &memory)
        XCTAssertEqual(left, [])
        XCTAssertTrue(memory.isSilent(absent))
        XCTAssertEqual(result.outcomes["a1"], .silent)
        XCTAssertEqual(result.skipped["a4"], .ecuSilent)
        XCTAssertEqual(result.skipped["a5"], .ecuSilent)
        XCTAssertFalse(memory.notOnVehicle[module.id]?.contains("a1") ?? false, "silence from a unit that never answered says nothing about the row")

        // The next run asks neither the silent unit nor the rows that are not there.
        let next = BrandRun.take(plan, module: module.id, memory: memory)
        XCTAssertEqual(next.now.ecus.map(\.ecu), ["engine"])
        XCTAssertEqual(next.now.ecus[0].steps.map(\.parameter), ["e1", "e4"])
        XCTAssertEqual(next.now.skipped["e2"], .notOnThisVehicle)
        XCTAssertEqual(next.now.skipped["e3"], .notOnThisVehicle)
        XCTAssertEqual(next.now.skipped["a1"], .ecuSilent)
        XCTAssertEqual(next.now.skipped["l1"], .noResponseID)
        XCTAssertEqual(next.later, [])
        for skip in [BrandRead.Skip.ecuSilent, .notOnThisVehicle] { XCTAssertTrue(skip.stringKey.hasPrefix("BRAND_SKIP_")) }

        // Forgotten on request: everything is asked again.
        memory.forget(module: module.id)
        XCTAssertFalse(memory.isSilent(absent))
        XCTAssertEqual(BrandRun.take(plan, module: module.id, memory: memory).now.ecus.map { $0.steps.count + $0.extendedSteps.count }, [5, 5])

        // Stopped by hand after two rows: the rest is given back, not recorded as silent.
        var stopped = BrandRun.Result()
        var blank = BrandRun.Memory()
        left = BrandRun.fold(engine, answers: ["e1": [0x62, 0xF1, 0x01, 0x2A], "e2": [0x62, 0xF1, 0x02, 0x01]], sessionRefused: false,
                             blocked: nil, cancelled: true, module: module, result: &stopped, memory: &blank)
        XCTAssertEqual(left, ["e3", "e4", "x1"])
        XCTAssertEqual(Set(stopped.outcomes.keys), ["e1", "e2"])
        XCTAssertEqual(stopped.skipped, [:])

        // Moving: the session row is "not asked, the vehicle was moving", whether or not the run was stopped.
        var moving = BrandRun.Result()
        left = BrandRun.fold(engine, answers: ["e1": [0x62, 0xF1, 0x01, 0x2A], "e2": none, "e3": none, "e4": none],
                             sessionRefused: false, blocked: .moving(12), cancelled: false, module: module, result: &moving, memory: &blank)
        XCTAssertEqual(left, [])
        XCTAssertEqual(moving.skipped["x1"], .vehicleMoving)
        var unknown = BrandRun.Result()
        _ = BrandRun.fold(engine, answers: ["e1": [0x62, 0xF1, 0x01, 0x2A]], sessionRefused: false, blocked: .unknown, cancelled: true,
                          module: module, result: &unknown, memory: &blank)
        XCTAssertEqual(unknown.skipped["x1"], .speedUnknown)

        // A unit that answered earlier and is silent now (ignition off) does not turn its rows into "not there".
        var later = BrandRun.Memory()
        later.heard = ["7E0/7E8"]
        var quiet = BrandRun.Result()
        _ = BrandRun.fold(engine, answers: ["e1": none, "e2": none, "e3": none], sessionRefused: false, blocked: nil,
                          cancelled: false, module: module, result: &quiet, memory: &later)
        XCTAssertNil(later.notOnVehicle[module.id])
        XCTAssertFalse(later.isSilent(engine))

        // The session was refused: the unit is named, and its session row is not "not there".
        var refusing = BrandRun.Result()
        var fresh = BrandRun.Memory()
        _ = BrandRun.fold(engine, answers: ["e1": [0x62, 0xF1, 0x01, 0x2A], "e2": [0x62, 0xF1, 0x02, 0x01], "e3": [0x62, 0xF1, 0x03, 0x01],
                                            "e4": [0x62, 0xF1, 0x04, 0x01]],
                          sessionRefused: true, blocked: nil, cancelled: false, module: module, result: &refusing, memory: &fresh)
        XCTAssertEqual(refusing.sessionRefused, ["engine"])
        XCTAssertNil(fresh.notOnVehicle[module.id])
    }
}
