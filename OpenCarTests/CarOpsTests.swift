import XCTest
@testable import OpenCar

/// A car for the wire-level tests: control units that hold values by identifier and answer `22` / `2E` /
/// `10` at their own CAN ids, and a road speed. What it was asked is in `bus`, in order, as `<id> <request>`.
final class ScriptedCar {
    struct Unit {
        var resp: String
        var values: [UInt16: [UInt8]]
    }

    private let lock = NSLock()
    private var _units: [String: Unit] = [:]
    private var _bus: [String] = []
    /// nil: nobody gives a speed.
    var speed: UInt8? = 0
    /// `<id>/<DID>` → the NRC the write is refused with.
    var refuse: [String: UInt8] = [:]
    /// `<id>/<DID>`: the write is taken and its answer never arrives.
    var landsSilently: Set<String> = []
    /// `<id>/<DID>`: the write is not taken and nothing is answered.
    var swallows: Set<String> = []
    /// `<id>/<DID>` → how many of the next reads get no answer.
    var deafReads: [String: Int] = [:]
    /// Called with `<id> <request>` before the answer is made.
    var hook: ((String) -> Void)?
    let stream = ScriptedStream()

    init(_ units: [String: Unit]) {
        _units = units
        stream.responder = { request in self.answer(request) }   // a cycle on purpose: the adapter may outlive the test's variable
    }

    var bus: [String] { lock.lock(); defer { lock.unlock() }; return _bus }
    func value(_ id: String, _ did: UInt16) -> [UInt8]? { lock.lock(); defer { lock.unlock() }; return _units[id]?.values[did] }
    func set(_ id: String, _ did: UInt16, _ value: [UInt8]?) { lock.lock(); defer { lock.unlock() }; _units[id]?.values[did] = value }
    /// The write requests that reached a module, as `<id> <request>`.
    var writes: [String] { bus.filter { $0.dropFirst(4).hasPrefix("2E") } }
    func asked(_ what: String) -> Int { bus.filter { $0 == what }.count }

    private func answer(_ request: String) -> String? {
        let header = stream.sent.last { $0.hasPrefix("ATSH") }.map { String($0.dropFirst(4)) } ?? "7DF"
        let line = "\(header) \(request)"
        lock.lock()
        _bus.append(line)
        lock.unlock()
        hook?(line)
        lock.lock(); defer { lock.unlock() }
        if header == "7DF" {
            guard request == "010D", let speed else { return nil }
            return String(format: "7E8 03 41 0D %02X", Int(speed))
        }
        guard let unit = _units[header], let bytes = Bytes.fromHex(request), let service = bytes.first else { return nil }
        let key = bytes.count >= 3 ? String(format: "%@/%02X%02X", header, Int(bytes[1]), Int(bytes[2])) : header
        func negative(_ nrc: UInt8) -> String { String(format: "%@ 03 7F %02X %02X", unit.resp, Int(service), Int(nrc)) }
        switch service {
        case 0x10: return String(format: "%@ 02 50 %02X", unit.resp, Int(bytes.count > 1 ? bytes[1] : 1))
        case 0x22 where bytes.count == 3:
            if let left = deafReads[key], left > 0 { deafReads[key] = left - 1; return nil }
            let did = UInt16(bytes[1]) << 8 | UInt16(bytes[2])
            guard let value = unit.values[did] else { return negative(0x31) }
            return SessionTests.isotp(unit.resp, [0x62, bytes[1], bytes[2]] + value)
        case 0x2E where bytes.count > 3:
            if let nrc = refuse[key] { return negative(nrc) }
            if swallows.contains(key) { return nil }
            _units[header]?.values[UInt16(bytes[1]) << 8 | UInt16(bytes[2])] = Array(bytes.dropFirst(3))
            if landsSilently.contains(key) { return nil }
            return String(format: "%@ 03 6E %02X %02X", unit.resp, Int(bytes[1]), Int(bytes[2]))
        default: return negative(0x11)
        }
    }
}

/// Backup mode and the writes, on the wire: the real `Elm327Adapter` and `CarOps` over a scripted car, and
/// what was sent to it. The desktop's bus-log tests (`test_backup_features.py`,
/// `test_backup_features_review.py`), on this app's write path.
final class CarOpsTests: XCTestCase {
    static let vin = "WVWZZZAUZHW000001"
    static let bcm = "70E", cluster = "714", camera = "74F"

    private var folder: URL!
    private var db: Database!
    private var journalURL: URL!
    private var clock = Date()
    private var context = CarOps.Context()

    override func setUp() {
        super.setUp()
        _ = TestData.package
        CodingFeaturesTests.installChassisTable()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("opencar-ops-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        db = Database(path: folder.appendingPathComponent("t.db").path)
        try? db.open()
        for id in ["v1", "v2"] {
            try? db.run("INSERT INTO vehicles (id, created_at, updated_at, manufacturer, model, model_year) VALUES (?,?,?,?,?,?)",
                        [.text(id), .real(1), .real(1), .text("Volkswagen"), .text("Golf"), .int(2017)])
        }
        journalURL = folder.appendingPathComponent("journal.json")
        clock = Date()
        context = CarOps.Context(vin: Self.vin, modelYear: 2017, vehicleID: "v1", sessionID: nil, adapterName: "ELM327 v1.5",
                                 proMode: true, isVAG: true, scan: Self.scan())
    }

    override func tearDown() {
        db.close()
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    // MARK: - The fixture

    static func unit(_ req: String, _ resp: String, _ address: String, _ name: String, coding: String?, part: String = "5Q0937084") -> VAGModuleResult {
        VAGModuleResult(req: req, resp: resp, vagAddress: address, friendlyName: name, friendlyNameTR: name, systemName: name.uppercased(),
                        partNumber: part, software: "0812", hardware: "H05", vin: vin,
                        coding: coding.map { .bytes($0) } ?? .unsupported, faults: [], faultsRead: true)
    }

    static func scan() -> [VAGModuleResult] {
        [unit(bcm, "778", "09", "Central electrics", coding: "FE 00"),
         unit(cluster, "77E", "17", "Instrument cluster", coding: "FF A4 5A 5A", part: "5G1920741B"),
         unit(camera, "7B9", "A5", "Front camera", coding: "01 02", part: "3Q0980654")]
    }

    @MainActor
    private func car() -> ScriptedCar {
        func ident(_ part: String, _ name: String) -> [UInt16: [UInt8]] {
            [0xF187: Array(part.utf8), 0xF197: Array(name.utf8), 0xF189: Array("0812".utf8), 0xF191: Array("H05".utf8)]
        }
        return ScriptedCar([
            Self.bcm: .init(resp: "778", values: ident("5Q0937084", "CENTRAL ELECTRICS").merging([0x0600: [0xFE, 0x00], 0x0A3C: [0x00, 0x00], 0x0A3D: [0x00, 0x10]]) { $1 }),
            Self.cluster: .init(resp: "77E", values: ident("5G1920741B", "INSTRUMENT CLUSTER").merging([0x0600: [0xFF, 0xA4, 0x5A, 0x5A]]) { $1 }),
            Self.camera: .init(resp: "7B9", values: ident("3Q0980654", "FRONT CAMERA").merging([0x0600: [0x01, 0x02], 0x0B10: [0x00]]) { $1 }),
        ])
    }

    /// The test catalogue: short values, so a plain ELM327 can send them.
    static func catalog() -> FeatureEngine.Catalog {
        let h = CodingFeaturesTests.self
        func module(_ a: String, _ n: String) -> (String, JSONValue?) { ("module", .obj(["vag_address": .string(a), "name": .string(n), "name_tr": .string(n)])) }
        let light = h.step()                                                                              // 09 / 0A3C
        let second = h.step([("did", .string("0A3D")), ("states", .obj(["on": .string("0011"), "off": .string("0010")]))])   // 09 / 0A3D
        let sweep: JSONValue = .obj(["module": .obj(["vag_address": .string("17"), "name": .string("Instrument cluster"), "name_tr": .string("Gösterge paneli")]),
                                     "kind": .string("coding_bits"), "did": .string("0600"), "byte": .int(1), "mask": .string("0x01"),
                                     "states": .obj(["on": .string("0x01"), "off": .string("0x00")])])
        let cam = h.step([module("A5", "Front camera"), ("did", .string("0B10")), ("length", .int(1)), ("states", .obj(["on": .string("01"), "off": .string("00")]))])
        var protected = h.feature(id: "vag.t_sfd", steps: [light]).object!
        var variant = protected["variants"]!.array![0].object!
        variant["sfd"] = .string("required")
        protected["variants"] = .array([.object(variant)])
        return FeatureEngine.Catalog(brand: "vag", features: [
            h.feature(id: "vag.t_light", steps: [light]),
            h.feature(id: "vag.t_pair", steps: [light, second]),
            h.feature(id: "vag.t_sweep", steps: [sweep]),
            h.feature(id: "vag.t_cross", steps: [sweep, light]),
            h.feature(id: "vag.t_camera", steps: [cam]),
            h.feature(id: "vag.t_bad", steps: [h.step([("did", .string("F190"))])]),
            .object(protected),
        ], sources: nil)
    }

    @MainActor
    private func ops(_ car: ScriptedCar, journal: WriteJournal? = nil) -> CarOps {
        let ops = CarOps(store: BackupStore(database: db, clock: { [unowned self] in self.clock.timeIntervalSince1970 }),
                         journal: journal ?? WriteJournal(url: journalURL),
                         approvals: WriteApprovals(now: { [unowned self] in self.clock }), package: TestData.package)
        ops.catalogOverride = Self.catalog()
        ops.context = { [unowned self] in self.context }
        ops.attach(Elm327Adapter(stream: car.stream, log: TrafficLog()))
        return ops
    }

    @MainActor
    private func failure<T>(_ what: String, _ body: () async throws -> T) async -> Error? {
        do { _ = try await body(); XCTFail("\(what): nothing was refused"); return nil } catch { return error }
    }

    @MainActor
    private func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined() }

    // MARK: - Backup: capture, export, import, diff

    @MainActor
    func testBackUpThisCarReadsEveryModuleAndWritesNothing() async throws {
        let car = car()
        context.proMode = false     // reads only: no Pro mode
        let ops = ops(car)
        let summary = try await ops.captureBackup()
        XCTAssertEqual(summary.status, "complete")
        XCTAssertEqual(summary.modules, 3)
        XCTAssertEqual(ops.capture?.state, "complete")
        XCTAssertEqual(ops.capture?.done, 3)
        XCTAssertTrue(car.bus.allSatisfy { $0.dropFirst(4).hasPrefix("22") }, "only 22 was sent: \(car.bus.filter { !$0.dropFirst(4).hasPrefix("22") })")
        let doc = try XCTUnwrap(ops.store.document(summary.id))
        XCTAssertEqual(doc.vin, Self.vin)
        XCTAssertEqual(doc.adapter, "ELM327 v1.5")
        XCTAssertEqual(doc.packageVersion, TestData.package.version)
        XCTAssertEqual(doc.source, "capture")
        XCTAssertEqual(doc.module(Self.bcm)?.value("0600")?.hex, "FE 00")
        XCTAssertEqual(doc.module(Self.bcm)?.value("0A3C")?.hex, "00 00", "the adaptation values the catalogue uses there")
        XCTAssertEqual(doc.module(Self.cluster)?.ident("part_number"), "5G1920741B")
        XCTAssertEqual(doc.module(Self.camera)?.value("0B10")?.hex, "00")
        XCTAssertTrue(ops.connectionBackups.contains(summary.id))
        XCTAssertEqual(ops.store.list(vehicleID: "v1").map(\.id), [summary.id])
        XCTAssertEqual(ops.store.list(vehicleID: "v2"), [])
    }

    /// Hole 7: a capture that is cut short — the link dies, the user cancels — is never marked complete.
    @MainActor
    func testACaptureCutShortIsNotMarkedComplete() async throws {
        let car = car()
        let ops = ops(car)
        car.hook = { line in if line.hasPrefix(Self.cluster) { car.stream.lost = true } }
        let error = await failure("capture") { try await ops.captureBackup() }
        XCTAssertNotNil(error)
        let cut = try XCTUnwrap(ops.store.list(vehicleID: "v1").first)
        XCTAssertEqual(cut.status, "partial")
        XCTAssertEqual(cut.modules, 1)
        XCTAssertEqual(ops.capture?.state, "partial")

        // The same, cancelled by the user after the first module: "cancelled", resumable, and resuming it
        // reads only what is missing.
        let second = self.car()
        let again = self.ops(second)
        var cancelled = false
        second.hook = { line in
            guard line.hasPrefix(Self.cluster), !cancelled else { return }
            cancelled = true
            DispatchQueue.main.sync { MainActor.assumeIsolated { again.cancelCapture() } }
        }
        let partial = try await again.captureBackup()
        XCTAssertEqual(partial.status, "cancelled")
        XCTAssertEqual(partial.modules, 2, "the module in flight is finished, the next is not begun")
        let before = second.bus.count
        let whole = try await again.captureBackup(resume: partial.id)
        XCTAssertEqual(whole.status, "complete")
        XCTAssertEqual(whole.modules, 3)
        XCTAssertTrue(second.bus.dropFirst(before).allSatisfy { $0.hasPrefix(Self.camera) }, "only the missing module is read")
    }

    @MainActor
    func testExportImportRoundTripAndTheDesktopsChecksum() async throws {
        // A file as the desktop writes it (its checksum computed by Python's json.dumps / hashlib).
        let desktop = #"{"format": "automulti.backup", "version": 1, "created_at": 1765480000.5, "source": "capture", "vehicle": {"vin": "WVWZZZAUZHW000001", "manufacturer": "Volkswagen", "model": "Golf", "model_year": 2017}, "adapter": "ELM327 v1.5", "data_source": "vehicle", "package_version": "2026.12.5", "modules": [{"module": "70E", "reply_from": "778", "vag_address": "09", "name": "Central electrics", "read_at": 1765480001.25, "identification": {"hardware": null, "part_number": "5Q0937084", "software": "0812", "system_name": "BCM MQB"}, "values": [{"kind": "coding", "did": "0600", "hex": "FE 00", "unreadable": null}, {"kind": "adaptation", "did": "0A3C", "hex": "00 00", "unreadable": null}, {"kind": "adaptation", "did": "0A3D", "hex": null, "unreadable": "refused: NRC 31 (requestOutOfRange)"}]}, {"module": "714", "reply_from": "77E", "vag_address": "17", "name": "Gösterge paneli", "read_at": 1765480002.0, "identification": {"hardware": "H10", "part_number": "5G1920741B", "software": "2040", "system_name": "KOMBI"}, "values": [{"kind": "coding", "did": "0600", "hex": "FF A5 5A 5A", "unreadable": null}]}], "sha256": "35d734e9d93669d73796aa06c2fd62044611fddcc705ba76d001f79f272a755c"}"#
        let sha = "35d734e9d93669d73796aa06c2fd62044611fddcc705ba76d001f79f272a755c"
        clock = Date(timeIntervalSince1970: 1_765_490_000)
        let ops = ops(car())
        let id = try ops.importBackup(Data(desktop.utf8))
        let stored = try XCTUnwrap(ops.store.document(id))
        XCTAssertEqual(stored.source, "import")
        XCTAssertEqual(stored.sha256, sha, "the same bytes hash the same after the database")
        XCTAssertEqual(stored.module("714")?.name, "Gösterge paneli")
        XCTAssertEqual(stored.module("70E")?.value("0A3D")?.unreadable, "refused: NRC 31 (requestOutOfRange)")
        // Exported again, it is a file the importer (and the desktop) accepts, with the same checksum.
        let file = try XCTUnwrap(ops.exportBackup(id))
        let parsed = try JSONValue.parse(file)
        XCTAssertEqual(parsed["sha256"]?.string, sha)
        XCTAssertEqual(parsed["format"]?.string, "automulti.backup")
        XCTAssertEqual(try CarBackup.importFile(file, profileVIN: Self.vin, now: clock.timeIntervalSince1970).modules, stored.modules)
        // A backup this app captured exports and imports the same way.
        clock = Date()
        let own = try await ops.captureBackup()
        let exported = try XCTUnwrap(ops.exportBackup(own.id))
        let back = try CarBackup.importFile(exported, profileVIN: Self.vin)
        XCTAssertEqual(back.sha256, ops.store.document(own.id)?.sha256)
        XCTAssertEqual(back.modules.count, 3)
    }

    @MainActor
    private func file(_ change: (inout JSONValue.JSONObject) -> Void, seal: Bool = true) -> Data {
        var doc = CarBackup.Document(createdAt: 1_765_480_000, source: "capture", vin: Self.vin, manufacturer: "Volkswagen", model: "Golf", modelYear: 2017,
                                     adapter: "ELM327", dataSource: "vehicle", packageVersion: "2026.12.5")
        doc.modules = [CarBackup.Module(module: "70E", replyFrom: "778", vagAddress: "09", name: "Central electrics", readAt: 1_765_480_001,
                                        identification: ["part_number": "5Q0937084"],
                                        values: [.init(kind: "adaptation", did: "0A3C", hex: "00 01", unreadable: nil, readAt: nil)])]
        var o = doc.json.object!
        change(&o)
        if seal { o["sha256"] = .string(CarBackup.contentHash(.object(o))) }
        return Data(JSONValue.object(o).canonical.utf8)
    }

    @MainActor
    private func module(_ o: inout JSONValue.JSONObject, _ change: (inout JSONValue.JSONObject) -> Void) {
        var m = o["modules"]!.array![0].object!
        change(&m)
        o["modules"] = .array([.object(m)])
    }

    @MainActor
    private func value(_ o: inout JSONValue.JSONObject, _ change: (inout JSONValue.JSONObject) -> Void) {
        module(&o) { m in
            var v = m["values"]!.array![0].object!
            change(&v)
            m["values"] = .array([.object(v)])
        }
    }

    /// Hole 8: a file is text somebody hands to the app. The checksum only says it is whole; every field is
    /// checked as what it is — ids, identifiers, dates, sizes.
    @MainActor
    func testAnImportedFileIsCheckedFieldByField() throws {
        let now = 1_765_490_000.0
        func refused(_ what: String, _ data: Data, _ expect: CarBackup.ImportError? = nil, line: UInt = #line) {
            do { _ = try CarBackup.importFile(data, profileVIN: Self.vin, now: now); XCTFail("accepted: \(what)", line: line) } catch {
                if let expect { XCTAssertEqual(error as? CarBackup.ImportError, expect, what, line: line) }
                else if case .malformed = error as? CarBackup.ImportError {} else { XCTFail("\(what): \(error)", line: line) }
            }
        }
        XCTAssertEqual(try CarBackup.importFile(file { _ in }, profileVIN: Self.vin, now: now).modules.count, 1)
        refused("not JSON", Data("hello".utf8), .notABackup)
        refused("another format", file { $0["format"] = .string("something.else") }, .notABackup)
        refused("a later version", file { $0["version"] = .int(2) }, .version("2"))
        refused("an edited file", file({ o in self.value(&o) { $0["hex"] = .string("FF FF") } }, seal: false).replacingSha(with: file { _ in }), .checksum)
        refused("no checksum", file({ _ in }, seal: false), .checksum)
        refused("too large", Data(count: CarBackup.maxImportBytes + 1), .tooLarge)
        refused("another car", file { $0["vehicle"] = .obj(["vin": .string("WAUZZZ8V0JA000002")]) }, .otherCar)
        // Dates.
        refused("created_at as text", file { $0["created_at"] = .string("yesterday") })
        refused("created_at in the future", file { $0["created_at"] = .double(now + 10 * 86400) })
        refused("created_at zero", file { $0["created_at"] = .int(0) })
        refused("created_at true", file { $0["created_at"] = .bool(true) })
        refused("read_at negative", file { o in self.module(&o) { $0["read_at"] = .double(-5) } })
        // Module ids.
        for id in ["7DF", "ZZZ", "8AB", "70E; DROP", "", "18DB33F1", "70E:1"] {
            refused("module \(id)", file { o in self.module(&o) { $0["module"] = .string(id) } })
        }
        refused("reply id", file { o in self.module(&o) { $0["reply_from"] = .string("7DF") } })
        refused("vag address", file { o in self.module(&o) { $0["vag_address"] = .string("109") } })
        refused("a long name", file { o in self.module(&o) { $0["name"] = .string(String(repeating: "x", count: 121)) } })
        refused("a module twice", file { o in o["modules"] = .array([o["modules"]!.array![0], o["modules"]!.array![0]]) })
        refused("too many modules", file { o in o["modules"] = .array(Array(repeating: o["modules"]!.array![0], count: CarBackup.maxImportModules + 1)) })
        // Identifiers and values.
        for did in ["A3C", "0A3CC", "0A3G", "", "0x3C"] { refused("did \(did)", file { o in self.value(&o) { $0["did"] = .string(did) } }) }
        refused("kind does not match the identifier", file { o in self.value(&o) { $0["kind"] = .string("coding") } })
        refused("coding under another identifier", file { o in self.value(&o) { $0["did"] = .string("0600") } })
        for hex in ["0", "0G", "00  01", "00,01", "0 0 0 1", " "] { refused("hex '\(hex)'", file { o in self.value(&o) { $0["hex"] = .string(hex) } }) }
        refused("a value longer than a message", file { o in self.value(&o) { $0["hex"] = .string(Array(repeating: "AA", count: CarBackup.maxImportValueBytes + 1).joined(separator: " ")) } })
        refused("hex as a number", file { o in self.value(&o) { $0["hex"] = .int(1) } })
        refused("an identifier twice", file { o in self.module(&o) { m in m["values"] = .array([m["values"]!.array![0], m["values"]!.array![0]]) } })
        refused("too many values", file { o in self.module(&o) { m in
            m["values"] = .array((0...CarBackup.maxImportValues).map { .obj(["kind": .string("adaptation"), "did": .string(String(format: "%04X", 0x1000 + $0)), "hex": .string("00"), "unreadable": .null]) })
        } })
        refused("a model year that is not one", file { $0["vehicle"] = .obj(["vin": .string(Self.vin), "model_year": .int(12)]) })
        // Accepted spellings: lower-case hex, no spaces, BMW and 29-bit ids.
        let ok = try CarBackup.importFile(file { o in
            self.module(&o) { $0["module"] = .string("6f1:12"); $0["reply_from"] = .string("18DAF110") }
            self.value(&o) { $0["hex"] = .string("0a0b") }
        }, profileVIN: Self.vin, now: now)
        XCTAssertEqual(ok.modules[0].module, "6F1:12")
        XCTAssertEqual(ok.modules[0].values[0].hex, "0A 0B")
        XCTAssertEqual(ok.source, "import")
    }

    @MainActor
    func testTheDiffInBytesAndInNamedFeatures() async throws {
        let car = car()
        let ops = ops(car)
        let first = try await ops.captureBackup()
        let untouched = try await ops.diffWithCar(first.id)
        XCTAssertTrue(untouched.identical)
        car.set(Self.cluster, 0x0600, [0xFF, 0xA5, 0x5A, 0x5B])
        car.set(Self.bcm, 0x0A3C, [0x00, 0x01])
        car.set(Self.bcm, 0xF189, Array("0900".utf8))
        let d = try await ops.diffWithCar(first.id)
        XCTAssertEqual(d.changed, 2)
        let cluster = try XCTUnwrap(d.modules.first { $0.module == Self.cluster }?.items.first)
        XCTAssertEqual(cluster.status, .changed)
        XCTAssertEqual(cluster.bytes, [.init(byte: 1, from: 0xA4, to: 0xA5), .init(byte: 3, from: 0x5A, to: 0x5B)])
        XCTAssertEqual(d.modules.first { $0.module == Self.bcm }?.identityChanges, [.init(key: "software", a: "0812", b: "0900")])
        XCTAssertEqual(Set(d.features.map(\.id)), ["vag.t_light", "vag.t_sweep", "vag.t_pair", "vag.t_cross"])
        XCTAssertEqual(d.features.first { $0.id == "vag.t_sweep" }.map { [$0.a, $0.b] }, ["off", "on"])
        // Backup against backup.
        let second = try await ops.captureBackup()
        XCTAssertEqual(try ops.diff(first.id, second.id).changed, 2)
        XCTAssertTrue(try ops.diff(second.id, second.id).identical)
        // Another length is said as that, never as bytes.
        car.set(Self.camera, 0x0600, [0x01, 0x02, 0x03])
        let longer = try await ops.diffWithCar(second.id)
        XCTAssertEqual(longer.modules.first { $0.module == Self.camera }?.items.first?.status, .lengthDiffers)
    }

    // MARK: - The backup gate

    /// No `2E` without a backup read of that very value before it: on a fresh connection, preparing takes
    /// the backup (reads), and the write names it in the journal.
    @MainActor
    func testNoWriteGoesOutWithoutABackupReadOfThatValue() async throws {
        let car = car()
        let ops = ops(car)
        XCTAssertEqual(ops.store.list(vehicleID: "v1"), [])
        let prepared = try await ops.prepareFeature("vag.t_light", state: "on")
        XCTAssertEqual(car.writes, [], "preparing writes nothing")
        XCTAssertFalse(car.bus.contains { $0.dropFirst(4).hasPrefix("10") }, "and opens no session")
        let backup = try XCTUnwrap(prepared.backup)
        XCTAssertEqual(ops.store.document(backup.id)?.source, "auto")
        XCTAssertEqual(ops.store.document(backup.id)?.module(Self.bcm)?.value("0A3C")?.hex, "00 00")
        XCTAssertEqual(prepared.changes.map(\.item.new), [[0x00, 0x01]])
        let result = try await ops.run(prepared.token)
        XCTAssertEqual(result.outcome, .applied)
        XCTAssertEqual(car.writes, ["70E 2E0A3C0001"])
        let write = try XCTUnwrap(car.bus.firstIndex(of: "70E 2E0A3C0001"))
        XCTAssertTrue(car.bus[..<write].contains("70E 220A3C"), "the value was read before it was replaced")
        let entry = try XCTUnwrap(ops.journal.entries.first)
        XCTAssertEqual(entry.backupID, backup.id)
        XCTAssertEqual(entry.oldHex, "00 00")
        XCTAssertEqual(entry.outcome, .verified)
        XCTAssertFalse(car.bus.contains { $0.dropFirst(4).hasPrefix("27") }, "a feature takes no login")
        XCTAssertEqual(result.feature?.state, "on")
        // The same on the raw path (Advanced): the value typed in is gated the same way.
        let raw = try await ops.prepareRaw(req: Self.camera, resp: "7B9", did: 0x0B10, value: [0x01], expectOld: [0x00], acknowledgeSafety: true)
        XCTAssertEqual(ops.store.document(try XCTUnwrap(raw.backup).id)?.module(Self.camera)?.value("0B10")?.hex, "00")
        let rawResult = try await ops.run(raw.token)
        XCTAssertEqual(rawResult.outcome, .applied)
        XCTAssertEqual(car.value(Self.camera, 0x0B10), [0x01])
    }

    /// The gate itself: with the backup deleted between the confirmation and the write, the write is not sent.
    @MainActor
    func testTheGateStopsAWriteWhoseBackupIsGone() async throws {
        let car = car()
        let ops = ops(car)
        let prepared = try await ops.prepareFeature("vag.t_light", state: "on")
        for b in ops.store.list(vehicleID: "v1") { ops.deleteBackup(b.id) }
        let result = try await ops.run(prepared.token)
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(car.writes, [])
        XCTAssertEqual(car.value(Self.bcm, 0x0A3C), [0x00, 0x00])
        XCTAssertTrue(ops.journal.entries.isEmpty, "nothing was begun")
    }

    /// Hole 3: an imported file never opens the gate and never says what the car is made of.
    @MainActor
    func testAnImportedBackupNeitherOpensTheGateNorWidensWhatApplies() async throws {
        let car = car()
        let ops = ops(car)
        let own = try await ops.captureBackup()
        let exported = try XCTUnwrap(ops.exportBackup(own.id))
        ops.deleteBackup(own.id)
        let imported = try ops.importBackup(exported)
        // A new connection with no scan: the import lists the modules, and still nothing applies.
        context.scan = []
        let fresh = self.ops(car)
        XCTAssertEqual(fresh.inventory().modules, [])
        XCTAssertTrue(fresh.featureRows().allSatisfy { $0.availability != .available })
        XCTAssertNil(fresh.store.covering(vehicleID: "v1", module: Self.bcm, connectionBackups: [imported]))
        // With the scan back, a write takes its own backup although the import holds the same module.
        context.scan = Self.scan()
        let before = car.bus.count
        let prepared = try await fresh.prepareFeature("vag.t_light", state: "on")
        XCTAssertNotEqual(prepared.backup?.id, imported)
        XCTAssertEqual(fresh.store.document(try XCTUnwrap(prepared.backup).id)?.source, "auto")
        XCTAssertTrue(car.bus.dropFirst(before).contains("70E 220A3C"))
    }

    /// Hole 6: resuming a backup begun days ago does not make it "taken on this connection".
    @MainActor
    func testAResumedOldBackupDoesNotCountAsFresh() async throws {
        let car = car()
        let ops = ops(car)
        let old = Date().timeIntervalSince1970 - 5 * 86400
        let id = try ops.store.create(vehicleID: "v1", sessionID: nil, source: "capture", adapter: "x", dataSource: "vehicle", vin: Self.vin,
                                      packageVersion: "2026.12.4", status: "cancelled", createdAt: old)
        try ops.store.putModule(id, CarBackup.Module(module: Self.bcm, replyFrom: "778", vagAddress: "09", name: "Central electrics", readAt: old,
                                                     values: [.init(kind: "adaptation", did: "0A3C", hex: "12 34", unreadable: nil, readAt: old)]))
        let resumed = try await ops.captureBackup(resume: id)
        XCTAssertEqual(resumed.status, "complete")
        XCTAssertFalse(ops.connectionBackups.contains(id))
        XCTAssertNil(ops.store.covering(vehicleID: "v1", module: Self.bcm, connectionBackups: ops.connectionBackups), "five days old: the gate stays shut")
        XCTAssertEqual(ops.store.document(id)?.module(Self.bcm)?.value("0A3C")?.hex, "12 34", "what it held of that module is not read again")
        let prepared = try await ops.prepareFeature("vag.t_light", state: "on")
        XCTAssertNotEqual(prepared.backup?.id, id)
        XCTAssertEqual(ops.store.document(try XCTUnwrap(prepared.backup).id)?.module(Self.bcm)?.value("0A3C")?.hex, "00 00", "today's bytes")
        // A backup of yesterday does open it (the 24-hour rule), one of another vehicle never.
        let yesterday = try ops.store.create(vehicleID: "v2", sessionID: nil, source: "capture", adapter: nil, dataSource: nil, vin: nil,
                                             packageVersion: nil, status: "complete", createdAt: Date().timeIntervalSince1970 - 3600)
        try ops.store.putModule(yesterday, CarBackup.Module(module: Self.cluster, replyFrom: "77E", readAt: 0))
        XCTAssertNil(ops.store.covering(vehicleID: "v1", module: Self.cluster, connectionBackups: []))
        XCTAssertEqual(ops.store.covering(vehicleID: "v2", module: Self.cluster, connectionBackups: []), yesterday)
    }

    // MARK: - Speed

    @MainActor
    func testNothingIsSentWhileMovingOrWithUnknownSpeed() async throws {
        for (speed, expect) in [(UInt8(30), CarOps.Problem.moving), (nil, CarOps.Problem.speedUnknown)] as [(UInt8?, CarOps.Problem)] {
            let car = car()
            car.speed = speed
            let ops = ops(car)
            let error = await failure("prepare") { try await ops.prepareRaw(req: Self.camera, resp: "7B9", did: 0x0B10, value: [1], expectOld: nil, acknowledgeSafety: true) }
            XCTAssertEqual(error as? CarOps.Problem, expect)
            let raw = await failure("raw") { try await ops.prepareRaw(req: Self.camera, resp: "7B9", did: 0x0600, value: [1, 3], expectOld: nil, acknowledgeSafety: true) }
            XCTAssertEqual(raw as? CarOps.Problem, expect)
            XCTAssertTrue(car.bus.allSatisfy { $0 == "7DF 010D" || $0.dropFirst(4).hasPrefix("22") }, "\(car.bus)")
            XCTAssertEqual(ops.approvals.pending, 0)
        }
        // The speed is lost between the confirmation and the write: the write's own speed read stops it.
        let car = car()
        let ops = ops(car)
        let prepared = try await ops.prepareFeature("vag.t_pair", state: "on")
        car.speed = nil
        let result = try await ops.run(prepared.token)
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(car.writes, [])
        XCTAssertFalse(car.bus.contains { $0.dropFirst(4).hasPrefix("10") })
        // And between two writes of one batch: the second is not sent, the first is put back only when the
        // speed is known again — here it is not, so the result says the car is half changed.
        let rolling = self.car()
        let third = self.ops(rolling)
        let pair = try await third.prepareFeature("vag.t_pair", state: "on")
        rolling.hook = { line in if line == "70E 2E0A3C0001" { rolling.speed = nil } }
        let half = try await third.run(pair.token)
        XCTAssertEqual(rolling.writes, ["70E 2E0A3C0001"])
        XCTAssertEqual(half.outcome, .partial)
        XCTAssertEqual(half.steps[0].holds, .new)
    }

    /// The body unit is one of `WhileDriving`'s: a passenger may change its setting at speed.
    @MainActor
    func testABodySettingIsWrittenWhileDriving() async throws {
        let car = car()
        car.speed = 90
        let ops = ops(car)
        let prepared = try await ops.prepareFeature("vag.t_light", state: "on")
        let result = try await ops.run(prepared.token)
        XCTAssertEqual(result.steps.first?.holds, .new)
        XCTAssertEqual(car.writes, ["70E 2E0A3C0001"])
    }

    // MARK: - Rollback, refusals, lost answers

    @MainActor
    func testRollbackWritesExactlyTheOldBytes() async throws {
        let car = car()
        car.refuse["70E/0A3C"] = 0x22      // conditions not correct: a refusal that does not lock the module
        let ops = ops(car)
        let prepared = try await ops.prepareFeature("vag.t_cross", state: "on")
        XCTAssertEqual(prepared.changes.map(\.item.req), [Self.cluster, Self.bcm])
        XCTAssertTrue(prepared.rollback)
        let result = try await ops.run(prepared.token)
        XCTAssertEqual(result.outcome, .rolledBack)
        XCTAssertEqual(car.writes, ["714 2E0600FFA55A5A", "70E 2E0A3C0001", "714 2E0600FFA45A5A"])
        XCTAssertEqual(car.value(Self.cluster, 0x0600), [0xFF, 0xA4, 0x5A, 0x5A])
        XCTAssertEqual(result.steps[0].rolledBack, true)
        XCTAssertEqual(result.steps[0].holds, .old)
        XCTAssertEqual(result.steps[1].refusal?.nrc, 0x22)
        XCTAssertEqual(result.steps[1].holds, .old)
        // The journal has all three: the write, the refused one, the put-back as its undo.
        let batch = ops.journal.batch(result.batchID)
        XCTAssertEqual(batch.count, 3)
        XCTAssertEqual(batch.first?.undoOf, batch.last?.id)
        XCTAssertEqual(batch.map(\.outcome), [.verified, .refused, .verified])
        XCTAssertTrue(ops.locked.ids.isEmpty)
    }

    /// NRC 33 / 31: the module is locked for the connection and is not asked again — except to put back
    /// another identifier it took moments ago (hole 4), which leaves the car whole.
    @MainActor
    func testARefusedModuleIsNotRetriedAndItsOtherValueIsStillPutBack() async throws {
        let car = car()
        car.refuse["70E/0A3D"] = 0x31
        let ops = ops(car)
        let prepared = try await ops.prepareFeature("vag.t_pair", state: "on")
        let result = try await ops.run(prepared.token)
        XCTAssertEqual(car.writes, ["70E 2E0A3C0001", "70E 2E0A3D0011", "70E 2E0A3C0000"])
        XCTAssertEqual(result.outcome, .rolledBack)
        XCTAssertEqual(car.value(Self.bcm, 0x0A3C), [0x00, 0x00])
        XCTAssertEqual(ops.locked[Self.bcm]?.did, "0A3D")
        XCTAssertEqual(ops.locked[Self.bcm]?.cls, .outOfRange)
        // From here on nothing is written to that module on this connection: not the feature, not a raw value.
        let sent = car.bus.count
        for attempt in ["vag.t_pair", "vag.t_light"] {
            let error = await failure(attempt) { try await ops.prepareFeature(attempt, state: "on") }
            XCTAssertNotNil(error)
        }
        let raw = await failure("raw") { try await ops.prepareRaw(req: Self.bcm, resp: "778", did: 0x0A3D, value: [0, 0x11], expectOld: nil) }
        if case .locked(let req, let refusal)? = raw as? CarOps.Problem { XCTAssertEqual(req, Self.bcm); XCTAssertEqual(refusal.nrc, 0x31) } else { XCTFail("\(String(describing: raw))") }
        XCTAssertFalse(car.bus.dropFirst(sent).contains { $0.dropFirst(4).hasPrefix("2E") || $0.dropFirst(4).hasPrefix("10") })
        XCTAssertEqual(ops.featureRows().first { $0.id == "vag.t_light" }?.availability, .locked)
        // The refused identifier itself is never the subject of a put-back.
        XCTAssertNotNil(ops.locked.blocks(Self.bcm, loginCodeGiven: false, rollbackOf: "0A3D"))
        XCTAssertNil(ops.locked.blocks(Self.bcm, loginCodeGiven: false, rollbackOf: "0A3C"))
        // Another module is not affected, and a new connection starts clean.
        let sweep = try await ops.prepareFeature("vag.t_sweep", state: "on")
        let swept = try await ops.run(sweep.token)
        XCTAssertEqual(swept.outcome, .applied)
        XCTAssertTrue(self.ops(car).locked.ids.isEmpty)
    }

    @MainActor
    func testSecurityAccessDeniedLocksTheModuleAndSFDIsNeverTried() async throws {
        let car = car()
        car.refuse["70E/0A3C"] = 0x33
        let ops = ops(car)
        let result = try await ops.run(try await ops.prepareFeature("vag.t_light", state: "on").token)
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(result.steps[0].refusal?.cls, .security)
        XCTAssertEqual(car.writes, ["70E 2E0A3C0001"], "once")
        XCTAssertFalse(car.bus.contains { $0.dropFirst(4).hasPrefix("27") }, "no login is tried on the app's own initiative")
        XCTAssertNotNil(ops.locked[Self.bcm])
        // A variant the catalogue marks as SFD-protected is shown as locked and nothing is sent for it.
        let fresh = self.car()
        let other = self.ops(fresh)
        XCTAssertEqual(other.featureRows().first { $0.id == "vag.t_sfd" }?.availability, .locked)
        let error = await failure("sfd") { try await other.prepareFeature("vag.t_sfd", state: "on") }
        XCTAssertNotNil(error)
        XCTAssertEqual(fresh.writes, [])
        XCTAssertFalse(fresh.bus.contains { $0.dropFirst(4).hasPrefix("27") || $0.dropFirst(4).hasPrefix("10") })
    }

    /// Hole 1: after a lost answer nothing is claimed that was not read. The write is never sent again; the
    /// value is read, and what the read shows decides.
    @MainActor
    func testALostAnswerIsSettledByReadBackNeverByResending() async throws {
        // (a) It landed, and the read-back shows it: applied.
        var car = car()
        car.landsSilently = ["70E/0A3C"]
        var ops = ops(car)
        var result = try await ops.run(try await ops.prepareFeature("vag.t_light", state: "on").token)
        XCTAssertEqual(result.outcome, .applied)
        XCTAssertEqual(car.writes, ["70E 2E0A3C0001"])

        // (b) It did not land, and the read-back shows the old bytes: not changed — said because it was read.
        car = self.car()
        car.swallows = ["70E/0A3C"]
        ops = self.ops(car)
        result = try await ops.run(try await ops.prepareFeature("vag.t_light", state: "on").token)
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(result.steps[0].holds, .old)
        XCTAssertEqual(result.steps[0].readback, [0x00, 0x00])
        XCTAssertEqual(car.writes, ["70E 2E0A3C0001"], "not sent again")

        // (c) It landed in the second module of a feature, the read-back got no answer either; the read after
        // that shows the new bytes: both writes are put back, the unverified one first.
        car = self.car()
        car.landsSilently = ["70E/0A3C"]
        ops = self.ops(car)
        var prepared = try await ops.prepareFeature("vag.t_cross", state: "on")
        car.hook = { [car] line in if line == "70E 2E0A3C0001" { car.deafReads["70E/0A3C"] = 1 } }
        result = try await ops.run(prepared.token)
        XCTAssertEqual(car.writes, ["714 2E0600FFA55A5A", "70E 2E0A3C0001", "70E 2E0A3C0000", "714 2E0600FFA45A5A"])
        XCTAssertEqual(result.outcome, .rolledBack)
        XCTAssertEqual(car.value(Self.bcm, 0x0A3C), [0x00, 0x00])
        XCTAssertEqual(car.value(Self.cluster, 0x0600), [0xFF, 0xA4, 0x5A, 0x5A])

        // (d) Nobody can read the value afterwards: the outcome is unknown and says so. Never "not changed",
        // the journal does not say "refused", and the earlier write is still put back.
        car = self.car()
        car.landsSilently = ["70E/0A3C"]
        ops = self.ops(car)
        prepared = try await ops.prepareFeature("vag.t_cross", state: "on")
        car.hook = { [car] line in if line == "70E 2E0A3C0001" { car.deafReads["70E/0A3C"] = 99 } }
        result = try await ops.run(prepared.token)
        XCTAssertEqual(result.outcome, .unknown)
        XCTAssertEqual(result.steps[1].holds, .unknown)
        XCTAssertFalse(result.message.contains(String(localized: "BATCH_HOLDS_OLD")))
        XCTAssertEqual(car.writes, ["714 2E0600FFA55A5A", "70E 2E0A3C0001", "714 2E0600FFA45A5A"], "the lost write is not repeated; the verified one is put back")
        XCTAssertEqual(ops.journal.batch(result.batchID).first { $0.did == "0A3C" }?.outcome, .unknown)
        XCTAssertEqual(car.asked("70E 2E0A3C0001"), 1)
    }

    // MARK: - The approval

    @MainActor
    func testADoubleConfirmationCannotWriteTwice() async throws {
        let car = car()
        let ops = ops(car)
        let prepared = try await ops.prepareFeature("vag.t_light", state: "on")
        // Two taps at once, then a third after the result.
        async let first: CarOps.Result? = try? await ops.run(prepared.token)
        async let second: CarOps.Result? = try? await ops.run(prepared.token)
        let results = await [first, second].compactMap { $0 }
        XCTAssertEqual(results.count, 1, "one of the two taps ran")
        let third = await failure("third tap") { try await ops.run(prepared.token) }
        XCTAssertEqual(third as? WriteApprovals.Refused, .unknownOrUsed)
        XCTAssertEqual(car.writes, ["70E 2E0A3C0001"])
        XCTAssertEqual(ops.journal.entries.count, 1)
        let none = await failure("no token") { try await ops.run(nil) }
        XCTAssertEqual(none as? WriteApprovals.Refused, .missing)
        let invented = await failure("an invented token") { try await ops.run(UUID().uuidString) }
        XCTAssertEqual(invented as? WriteApprovals.Refused, .unknownOrUsed)
    }

    /// A dialog left open, a view drawn again, another connection, Pro mode switched off: the approval is
    /// for what was shown, then and there.
    @MainActor
    func testAStaleApprovalWritesNothing() async throws {
        let car = car()
        let ops = ops(car)
        var prepared = try await ops.prepareFeature("vag.t_light", state: "on")
        clock = clock.addingTimeInterval(61)
        var error = await failure("expired") { try await ops.run(prepared.token) }
        XCTAssertEqual(error as? WriteApprovals.Refused, .expired)

        prepared = try await ops.prepareFeature("vag.t_light", state: "on")
        ops.attach(Elm327Adapter(stream: car.stream, log: TrafficLog()))      // the link dropped and came back
        error = await failure("another connection") { try await ops.run(prepared.token) }
        XCTAssertEqual(error as? WriteApprovals.Refused, .unknownOrUsed)

        prepared = try await ops.prepareFeature("vag.t_light", state: "on")
        context.proMode = false
        error = await failure("pro off") { try await ops.run(prepared.token) }
        XCTAssertEqual(error as? CarOps.Problem, .proOff)
        context.proMode = true
        error = await failure("pro back on") { try await ops.run(prepared.token) }
        XCTAssertEqual(error as? WriteApprovals.Refused, .unknownOrUsed, "switching it back on does not revive the approval")

        // The value changed after the dialog was shown (another tool, the car itself): the chain reads it,
        // finds something else than what was shown, and writes nothing.
        prepared = try await ops.prepareFeature("vag.t_light", state: "on")
        car.set(Self.bcm, 0x0A3C, [0x00, 0x02])
        let result = try await ops.run(prepared.token)
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(car.writes, [])
        XCTAssertEqual(car.value(Self.bcm, 0x0A3C), [0x00, 0x02])
    }

    @MainActor
    func testAGrantCoversOnlyTheListedWritesInOrderOnce() throws {
        let approvals = WriteApprovals(now: { [unowned self] in self.clock })
        func item(_ did: UInt16, _ old: [UInt8], _ new: [UInt8], login: UInt32? = nil) -> WriteApprovals.Item {
            WriteApprovals.Item(req: "70e", resp: "778", did: did, new: new, expectOld: old, loginCode: login)
        }
        let batch = try approvals.issue(.feature, items: [item(0x0A3C, [0], [1]), item(0x0A3D, [2], [3])], connection: 4, title: "t", rollback: true)
        XCTAssertThrowsError(try approvals.consume(batch.token, connection: 5))
        XCTAssertThrowsError(try approvals.consume(batch.token, connection: 4), "spent by the attempt on another connection")
        let again = try approvals.issue(.feature, items: [item(0x0A3C, [0], [1]), item(0x0A3D, [2], [3])], connection: 4, title: "t", rollback: true)
        let grant = try approvals.consume(again.token, connection: 4)
        XCTAssertThrowsError(try grant.take(1, req: "70E", resp: "778", did: 0x0A3D, new: [3], expectOld: [2], connection: 4), "not skipped")
        XCTAssertThrowsError(try grant.takeRollback(0, connection: 4), "nothing to put back yet")
        XCTAssertThrowsError(try grant.take(0, req: "70E", resp: "778", did: 0x0A3C, new: [9], expectOld: [0], connection: 4), "other bytes")
        XCTAssertThrowsError(try grant.take(0, req: "714", resp: "77E", did: 0x0A3C, new: [1], expectOld: [0], connection: 4), "another module")
        XCTAssertNoThrow(try grant.take(0, req: "70E", resp: "778", did: 0x0A3C, new: [1], expectOld: [0], connection: 4))
        XCTAssertThrowsError(try grant.take(0, req: "70E", resp: "778", did: 0x0A3C, new: [1], expectOld: [0], connection: 4), "not twice")
        let back = try grant.takeRollback(0, connection: 4)
        XCTAssertEqual([back.new, back.expectOld], [[0], [1]])
        XCTAssertThrowsError(try grant.takeRollback(0, connection: 4), "once")
        clock = clock.addingTimeInterval(91)
        XCTAssertThrowsError(try grant.take(1, req: "70E", resp: "778", did: 0x0A3D, new: [3], expectOld: [2], connection: 4), "out of time")
        // What a list may hold.
        XCTAssertThrowsError(try approvals.issue(.feature, items: [], connection: 1, title: "", rollback: true))
        XCTAssertThrowsError(try approvals.issue(.feature, items: [item(1, [0], [0])], connection: 1, title: "", rollback: true), "changes nothing")
        XCTAssertThrowsError(try approvals.issue(.feature, items: [item(1, [0], [1, 2])], connection: 1, title: "", rollback: true), "another length")
        XCTAssertThrowsError(try approvals.issue(.feature, items: [item(1, [0], [1], login: 12345)], connection: 1, title: "", rollback: true), "a feature takes no login")
        XCTAssertThrowsError(try approvals.issue(.restore, items: [item(1, [0], [1], login: 12345)], connection: 1, title: "", rollback: false))
        XCTAssertNoThrow(try approvals.issue(.raw, items: [item(1, [0], [1], login: 12345)], connection: 1, title: "", rollback: false))
        XCTAssertThrowsError(try approvals.issue(.raw, items: Array(repeating: item(1, [0], [1]), count: 61), connection: 1, title: "", rollback: false))
        let open = try approvals.issue(.raw, items: [item(1, [0], [1])], connection: 1, title: "", rollback: false)
        approvals.revokeAll()
        XCTAssertThrowsError(try approvals.consume(open.token, connection: 1))
    }

    @MainActor
    func testRefusalsByClass() {
        XCTAssertTrue(WriteRefusal.classify(service: 0x2E, nrc: 0x33).locks)
        XCTAssertTrue(WriteRefusal.classify(service: 0x2E, nrc: 0x31).locks)
        XCTAssertEqual(WriteRefusal.classify(service: 0x27, nrc: 0x35).cls, .securityKey)
        for nrc in [0x22, 0x7F, 0x7E, 0x11, 0x12, 0x13, 0x72, 0x10] as [UInt8] { XCTAssertFalse(WriteRefusal.classify(service: 0x2E, nrc: nrc).locks) }
        var locked = LockedModules()
        locked.note("70e", service: 0x2E, nrc: 0x33, did: "0600")
        XCTAssertNotNil(locked.blocks("70E", loginCodeGiven: false))
        XCTAssertNil(locked.blocks("70E", loginCodeGiven: true), "the user's own login code may be tried")
        locked.note("714", service: 0x27, nrc: 0x36, did: "0600")
        XCTAssertNotNil(locked.blocks("714", loginCodeGiven: true), "not after a rejected login")
        XCTAssertNotNil(locked.blocks("714", loginCodeGiven: false, rollbackOf: "0A3C"))
        locked.note("70E", service: 0x2E, nrc: 0x22, did: "0600")
        XCTAssertNotNil(locked["70E"], "a later soft refusal does not unlock")
    }

    // MARK: - What a feature may be

    /// Hole 9 on the wire: an entry outside the format reaches no module. A setting on a safety module needs
    /// the acknowledgement whatever risk the entry claims.
    @MainActor
    func testACatalogueEntryOutsideTheFormatSendsNothing() async throws {
        let car = car()
        car.set(Self.bcm, 0xF190, Array(Self.vin.utf8))
        let ops = ops(car)
        XCTAssertNotEqual(ops.featureRows().first { $0.id == "vag.t_bad" }?.availability, .available)
        let error = await failure("bad entry") { try await ops.prepareFeature("vag.t_bad", state: "on") }
        XCTAssertNotNil(error)
        XCTAssertFalse(car.bus.contains { $0.contains("F190") }, "not even read: \(car.bus)")
        XCTAssertEqual(car.writes, [])

        let ack = await failure("camera without acknowledgement") { try await ops.prepareFeature("vag.t_camera", state: "on") }
        if case .safetyAck? = ack as? CarOps.Problem {} else { XCTFail("\(String(describing: ack))") }
        XCTAssertEqual(car.writes, [])
        let prepared = try await ops.prepareFeature("vag.t_camera", state: "on", acknowledgeSafety: true)
        XCTAssertEqual(prepared.risk, "high")
        XCTAssertEqual(prepared.feature?.risk, "high")
        XCTAssertNotNil(prepared.changes.first?.safety)
        let ran1 = try await ops.run(prepared.token)
        XCTAssertEqual(ran1.outcome, .applied)
    }

    /// Hole 11: a write a plain ELM327 cannot send is refused when it is prepared, in plain words — not after
    /// the confirmation, and not by sending a part of it.
    @MainActor
    func testAPlainELM327IsRefusedAtPrepareWhenTheWriteDoesNotFit() async throws {
        let car = car()
        let long: [UInt8] = [0x0C, 0xA4, 0x00, 0xCA, 0x76, 0x08, 0x00, 0x00, 0x00, 0x1A, 0x6A, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        car.set(Self.cluster, 0x0600, long)
        context.scan[1] = Self.unit(Self.cluster, "77E", "17", "Instrument cluster", coding: CarBackup.spaced(long), part: "5G1920741B")
        let ops = ops(car)
        ops.catalogOverride = nil       // the package's own needle sweep: a 20-byte coding
        XCTAssertEqual(ops.featureRows().first { $0.id == "vag.needle_sweep" }?.availability, .available)
        let error = await failure("needle sweep") { try await ops.prepareFeature("vag.needle_sweep", state: "on") }
        XCTAssertEqual(error as? CarOps.Problem, .adapterCannotSend(length: 23, limit: 7))
        XCTAssertTrue((error as? LocalizedError)?.errorDescription?.isEmpty == false)
        XCTAssertEqual(ops.approvals.pending, 0)
        XCTAssertEqual(car.writes, [])
        XCTAssertFalse(car.bus.contains { $0.dropFirst(4).hasPrefix("10") })
        XCTAssertEqual(ops.store.list(vehicleID: "v1"), [], "not even a backup is begun for a write that cannot be made")
        // The same for a value typed in.
        var other = long
        other[1] = 0xA5
        let raw = await failure("raw") { try await ops.prepareRaw(req: Self.cluster, resp: "77E", did: 0x0600, value: other, expectOld: long) }
        XCTAssertEqual(raw as? CarOps.Problem, .adapterCannotSend(length: 23, limit: 7))
    }

    // MARK: - Restore

    @MainActor
    func testRestorePutsBackExactlyTheBackupsBytes() async throws {
        let car = car()
        let ops = ops(car)
        let backup = try await ops.captureBackup()
        car.set(Self.cluster, 0x0600, [0xFF, 0xA5, 0x5A, 0x5B])
        car.set(Self.bcm, 0x0A3C, [0x00, 0x01])
        car.set(Self.bcm, 0x0A3D, [0x00, 0x11])
        car.set(Self.camera, 0x0600, [0x01, 0x02, 0x03])          // another length: never restored
        car.set(Self.camera, 0x0B10, [0x01])
        // One item.
        var prepared = try await ops.prepareRestore(backup.id, items: [.init(Self.bcm, "0A3D")])
        XCTAssertEqual(prepared.changes.map(\.id), ["70E/0A3D"])
        XCTAssertFalse(prepared.rollback)
        let ran2 = try await ops.run(prepared.token)
        XCTAssertEqual(ran2.outcome, .applied)
        XCTAssertEqual(car.writes, ["70E 2E0A3D0010"])
        // Only one feature's bits of a value.
        prepared = try await ops.prepareRestore(backup.id, featureID: "vag.t_sweep")
        XCTAssertEqual(prepared.changes.map(\.item.new), [[0xFF, 0xA4, 0x5A, 0x5B]], "the feature's bit goes back, the other change stays")
        let ran3 = try await ops.run(prepared.token)
        XCTAssertEqual(ran3.outcome, .applied)
        // Everything that differs. The camera needs the acknowledgement; its coding of another length is
        // listed as skipped and not written.
        let unacknowledged = await failure("camera") { try await ops.prepareRestore(backup.id) }
        if case .safetyAck? = unacknowledged as? CarOps.Problem {} else { XCTFail("\(String(describing: unacknowledged))") }
        prepared = try await ops.prepareRestore(backup.id, acknowledgeSafety: true)
        XCTAssertEqual(Set(prepared.changes.map(\.id)), ["70E/0A3C", "714/0600", "74F/0B10"])
        XCTAssertTrue(prepared.skipped.contains(.init(module: Self.camera, did: "0600", why: .lengthDiffers(backup: 2, car: 3))))
        let result = try await ops.run(prepared.token)
        XCTAssertEqual(result.outcome, .applied)
        XCTAssertEqual(car.value(Self.bcm, 0x0A3C), [0x00, 0x00])
        XCTAssertEqual(car.value(Self.cluster, 0x0600), [0xFF, 0xA4, 0x5A, 0x5A])
        XCTAssertEqual(car.value(Self.camera, 0x0600), [0x01, 0x02, 0x03])
        XCTAssertFalse(car.bus.contains { $0.dropFirst(4).hasPrefix("27") })
        XCTAssertEqual(car.value(Self.camera, 0x0B10), [0x00])
        XCTAssertEqual(ops.journal.entries.filter { $0.outcome == .verified }.count, 5)
        XCTAssertTrue(ops.journal.entries.allSatisfy { $0.backupID != nil }, "each restore write was gated on a backup of what it replaced")
        // Nothing differs any more.
        let nothing = try await ops.prepareRestore(backup.id, acknowledgeSafety: true)
        XCTAssertTrue(nothing.changes.isEmpty)
        XCTAssertTrue(nothing.unchanged)
    }

    /// Hole 2: a backup of another car is never restored; a file that does not say which car it is from, or
    /// a unit that is no longer the one the backup was read from, needs an explicit acknowledgement.
    @MainActor
    func testABackupOfAnotherCarOrOfUnknownIdentityIsNotRestoredSilently() async throws {
        let car = car()
        let ops = ops(car)
        // Imported while the profile had no VIN, so the import itself could not refuse it.
        let foreign = try CarBackup.importFile(file { $0["vehicle"] = .obj(["vin": .string("WAUZZZ8V0JA000002")]) }, profileVIN: nil, now: clock.timeIntervalSince1970)
        let foreignID = try ops.store.add(imported: foreign, vehicleID: "v1", note: nil)
        var error = await failure("another VIN") { try await ops.prepareRestore(foreignID, acknowledgeMismatch: true) }
        XCTAssertEqual(error as? CarOps.Problem, .backupVINDiffers)
        // With the profile's VIN known the import itself refuses.
        XCTAssertThrowsError(try ops.importBackup(file { $0["vehicle"] = .obj(["vin": .string("WAUZZZ8V0JA000002")]) })) {
            XCTAssertEqual($0 as? CarBackup.ImportError, .otherCar)
        }
        // A backup filed under another vehicle of the garage.
        let elsewhere = try ops.store.create(vehicleID: "v2", sessionID: nil, source: "capture", adapter: nil, dataSource: nil, vin: Self.vin, packageVersion: nil, status: "complete")
        error = await failure("another vehicle") { try await ops.prepareRestore(elsewhere) }
        XCTAssertEqual(error as? CarOps.Problem, .otherCarBackup)
        // A file with no VIN at all: only with the acknowledgement, and then with the warnings shown.
        let anonymous = try ops.importBackup(file { $0["vehicle"] = .obj(["vin": .null]) })
        error = await failure("unknown identity") { try await ops.prepareRestore(anonymous) }
        if case .mismatch(let warnings)? = error as? CarOps.Problem { XCTAssertFalse(warnings.isEmpty) } else { XCTFail("\(String(describing: error))") }
        XCTAssertEqual(car.writes, [])
        XCTAssertEqual(ops.approvals.pending, 0)
        let prepared = try await ops.prepareRestore(anonymous, acknowledgeMismatch: true)
        XCTAssertTrue(prepared.imported)
        XCTAssertGreaterThanOrEqual(prepared.warnings.count, 2)
        XCTAssertEqual(prepared.changes.map(\.item.new), [[0x00, 0x01]])
        // The write of an import is gated on the app's own read of the car, not on the file.
        XCTAssertEqual(ops.store.document(try XCTUnwrap(prepared.backup).id)?.source, "auto")
        // An own backup whose unit has been replaced since (another part number): the same question.
        let own = try await ops.captureBackup()
        car.set(Self.bcm, 0xF187, Array("5Q0937084CT".utf8))
        car.set(Self.bcm, 0x0A3C, [0x00, 0x01])
        error = await failure("another unit") { try await ops.prepareRestore(own.id) }
        if case .mismatch? = error as? CarOps.Problem {} else { XCTFail("\(String(describing: error))") }
        XCTAssertEqual(car.writes, [])
    }

    // MARK: - Undo and the journal

    /// Hole 5: an undo is for the car the write was made on.
    @MainActor
    func testUndoChecksTheVehicleAndPutsBackOnlyWhatIsStillThere() async throws {
        let car = car()
        let ops = ops(car)
        let result = try await ops.run(try await ops.prepareFeature("vag.t_cross", state: "on").token)
        XCTAssertEqual(result.outcome, .applied)
        let entries = ops.journal.batch(result.batchID)
        XCTAssertEqual(entries.count, 2)
        // Another car is connected (same module ids — they are the same on every car of the platform).
        context.vin = "WVWZZZAUZHW999999"
        var error = await failure("another car") { try await ops.prepareUndo(entries) }
        XCTAssertEqual(error as? CarOps.Problem, .otherCarWrite)
        XCTAssertEqual(car.writes.count, 2)
        context.vin = Self.vin
        // The cluster's coding was changed again since: that entry is left alone and said so.
        car.set(Self.cluster, 0x0600, [0xFF, 0xA5, 0x00, 0x5A])
        let prepared = try await ops.prepareUndo(entries)
        XCTAssertEqual(prepared.changes.map(\.id), ["70E/0A3C"])
        XCTAssertEqual(prepared.skipped, [.init(module: Self.cluster, did: "0600", why: .changedSince)])
        let ran4 = try await ops.run(prepared.token)
        XCTAssertEqual(ran4.outcome, .applied)
        XCTAssertEqual(car.writes.last, "70E 2E0A3C0000")
        XCTAssertEqual(ops.journal.entries.first { $0.id == entries.first { $0.did == "0A3C" }?.id }?.undone, true)
        // Undone once: there is nothing to undo a second time.
        error = await failure("again") { try await ops.prepareUndo(ops.journal.batch(result.batchID).filter { $0.did == "0A3C" && $0.undoOf == nil }) }
        XCTAssertEqual(error as? CarOps.Problem, .nothingToUndo)
    }

    /// Hole 10: a write an earlier run began and never closed is said at the start of the next connection.
    @MainActor
    func testPendingJournalEntriesAreSurfacedAtStart() async throws {
        var earlier = WriteJournal(url: journalURL)
        try earlier.begin(.init(id: UUID(), vin: Self.vin, req: Self.bcm, resp: "778", module: "Central electrics", did: "0A3C", oldHex: "00 00", newHex: "00 01"))
        try earlier.begin(.init(id: UUID(), vin: "WAUZZZ8V0JA000002", req: Self.bcm, resp: "778", module: "x", did: "0A3D", oldHex: "00", newHex: "01"))
        let closed = UUID()
        try earlier.begin(.init(id: closed, vin: Self.vin, req: Self.cluster, resp: "77E", module: "y", did: "0600", oldHex: "00", newHex: "01"))
        earlier.finish(closed, verified: true, outcome: .verified)
        XCTAssertEqual(earlier.interrupted(vin: Self.vin), [], "the run that began them does not call its own writes interrupted")
        // The app is started again.
        let car = car()
        let ops = ops(car, journal: WriteJournal(url: journalURL))
        let found = ops.surfaceInterruptedWrites()
        XCTAssertEqual(found.map(\.did), ["0A3C"], "this car's open write; not the other car's, not the closed one")
        XCTAssertEqual(ops.interrupted.map(\.oldHex), ["00 00"])
        // A write of this run that is in flight is not one of them.
        let result = try await ops.run(try await ops.prepareFeature("vag.t_light", state: "on").token)
        XCTAssertEqual(result.outcome, .applied)
        XCTAssertEqual(ops.surfaceInterruptedWrites().count, 1)
        // An old journal file (before batch ids) still loads.
        let old = #"[{"id":"\#(UUID().uuidString)","date":700000000,"vin":null,"req":"70E","resp":"778","module":"m","did":"0600","oldHex":"00","newHex":"01","verified":true,"undone":false}]"#
        try Data(old.utf8).write(to: journalURL)
        XCTAssertEqual(WriteJournal(url: journalURL).entries.count, 1)
    }

    // MARK: - The database

    @MainActor
    func testTheBackupTablesAreAddedToAnExistingDatabase() throws {
        let tables = try db.query("SELECT name FROM sqlite_master WHERE type = 'table'").compactMap { $0["name"]?.stringValue }
        for t in ["vehicle_backups", "backup_modules", "backup_values"] { XCTAssertTrue(tables.contains(t), t) }
        let store = BackupStore(database: db)
        let id = try store.create(vehicleID: "v1", sessionID: nil, source: "capture", adapter: "a", dataSource: "vehicle", vin: "x", packageVersion: "p")
        try store.addValue(id, req: "70e", resp: "778", vagAddress: "09", name: "n", did: "0a3c", hex: "0001")
        try store.addValue(id, req: "70E", resp: "778", vagAddress: "09", name: "n", did: "0A3C", hex: "FFFF")
        XCTAssertEqual(store.document(id)?.module("70E")?.value("0A3C")?.hex, "00 01", "a backup keeps what was there first")
        try store.addValue(id, req: "70E", resp: "778", vagAddress: nil, name: nil, did: "0A3D", hex: nil, unreadable: "no answer")
        try store.addValue(id, req: "70E", resp: "778", vagAddress: nil, name: nil, did: "0A3D", hex: "07")
        XCTAssertEqual(store.document(id)?.module("70E")?.value("0A3D")?.hex, "07", "an unreadable value is filled in when it can be read")
        XCTAssertNil(store.covering(vehicleID: "v1", module: "70E", connectionBackups: [], did: "0B00"))
        XCTAssertEqual(store.covering(vehicleID: "v1", module: "70E", connectionBackups: [], did: "0a3c"), id)
        XCTAssertEqual(store.list(vehicleID: "v1").first?.values, 2)
        try store.delete(id)
        XCTAssertEqual(try db.query("SELECT id FROM backup_values").count, 0)
        XCTAssertEqual(try db.query("SELECT id FROM backup_modules").count, 0)
        XCTAssertNil(store.document(id))
    }
}

private extension Data {
    /// This file's content with the checksum of `other`: an edited file that kept its old checksum.
    @MainActor
    func replacingSha(with other: Data) -> Data {
        guard var mine = (try? JSONValue.parse(self))?.object, let sha = (try? JSONValue.parse(other))?["sha256"] else { return self }
        mine["sha256"] = sha
        return Data(JSONValue.object(mine).canonical.utf8)
    }
}
