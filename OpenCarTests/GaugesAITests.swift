import XCTest
@testable import OpenCar

/// Gauges, fault-code severity (the desktop engine's `dtc_severity_rules.json`) and the AI Mekanik request.
final class GaugesAITests: XCTestCase {
    func testSeverityRules() {
        XCTAssertEqual(DTCSeverity.of("P0301").level, .critical)
        XCTAssertEqual(DTCSeverity.of("P0456").level, .info)
        XCTAssertEqual(DTCSeverity.of("B0012").level, .critical)
        XCTAssertEqual(DTCSeverity.of("C1234-11").level, .warning)
        XCTAssertEqual(DTCSeverity.of("P0A1F").system, "hybrid_high_voltage")
        XCTAssertEqual(DTCSeverity.of("P1234").level, .unrated)
        XCTAssertEqual(DTCSeverity.searchURL(code: "P0420-00", make: "Renault")?.absoluteString,
                       "https://www.google.com/search?q=P0420%20Renault")
    }

    func testGaugeLevelsAndBoost() {
        let coolant = Gauges.dials[2]
        XCTAssertEqual(Gauges.level(90, coolant), .normal)
        XCTAssertEqual(Gauges.level(110, coolant), .warning)
        XCTAssertEqual(Gauges.level(50, coolant), .warning)
        XCTAssertEqual(Gauges.level(120, coolant), .critical)
        XCTAssertEqual(Gauges.level(nil, coolant), .unknown)
        XCTAssertEqual(Gauges.boost(map: 200, baro: 100)!, 1, accuracy: 1e-9)
        XCTAssertEqual(Gauges.stats([10, 20, 30], last: 2), Gauges.Stats(min: 20, max: 30, avg: 25, now: 30, last: [20, 30]))
    }

    func testHistoryCountsEachReadingOnce() {
        var h = Gauges.History(capacity: 2)
        let t = Date()
        h.add("rpm", 1, at: t); h.add("rpm", 1, at: t); h.add("rpm", 2, at: t + 1); h.add("rpm", 3, at: t + 2)
        XCTAssertEqual(h.series("rpm"), [2, 3])
    }

    func testAIRequestTrimsAndNeverCarriesIds() throws {
        let long = String(repeating: "a", count: 5000)
        let req = AIMechanic.request(lang: "xx", messages: (0..<25).map { _ in .init(role: .user, content: long) },
                                     context: .init(vehicle: .init(make: "VW")))
        XCTAssertEqual(req.lang, "tr")
        XCTAssertEqual(req.messages.count, 20)
        XCTAssertEqual(req.messages[0].content.count, 4000)
        let body = String(data: try JSONEncoder().encode(req), encoding: .utf8)!
        XCTAssertFalse(body.contains("\"id\""))
        XCTAssertTrue(body.contains("\"app\":\"ios\""))
        XCTAssertEqual(AIMechanic.decode(status: 200, data: Data(#"{"ok":true,"reply":"Bak"}"#.utf8)), .success("Bak"))
        XCTAssertEqual(AIMechanic.decode(status: 503, data: Data(#"{"ok":false,"error":"cap"}"#.utf8)), .failure(.http(503, "cap")))
    }

    func testRecentDrivesAreThinnedAndOldestFirst() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ai-\(UUID().uuidString).db").path
        let db = Database(path: path)
        try db.open()
        defer { db.close(); try? FileManager.default.removeItem(atPath: path) }
        try db.run("PRAGMA foreign_keys=OFF")
        func session(_ id: String, _ vehicle: String, start: Double, seconds: Int, source: String = "vehicle") throws {
            try db.run("INSERT INTO diagnostic_sessions (id, vehicle_id, started_at, data_source) VALUES (?,?,?,?)",
                       [.text(id), .text(vehicle), .real(start), .text(source)])
            for t in stride(from: 0, through: seconds, by: 1) where !(20..<30).contains(t) {
                try db.run(SessionStore.insertSample, [.text(id), .text("rpm"), .real(start + Double(t)), .real(Double(t)), .null, .null])
            }
            try db.run(SessionStore.insertSample, [.text(id), .text("odometer"), .real(start), .real(5), .null, .null])
            try db.run(SessionStore.insertSample, [.text(id), .text("maf"), .real(start), .null, .text("timeout"), .null])
        }
        for n in 0..<5 { try session("d\(n)", "v1", start: 1_000_000 + Double(n) * 10_000, seconds: 130) }
        try session("short", "v1", start: 2_000_000, seconds: 60)
        try session("other", "v2", start: 2_000_000, seconds: 130)
        try session("sim", "v1", start: 2_000_000, seconds: 130, source: "simulator")

        let drives = SessionStore(database: db).recentDrives(vehicleID: "v1")
        XCTAssertEqual(drives.map(\.started), (1..<5).map { AIMechanic.Drive.stamp(1_000_000 + Double($0) * 10_000) })
        XCTAssertEqual(drives[0].stepS, 5)
        XCTAssertEqual(Set(drives[0].series.keys), ["rpm"])
        XCTAssertEqual(drives[0].series["rpm"]?.count, 27)
        XCTAssertEqual(drives[0].series["rpm"]?.prefix(6), [2, 7, 12, 17, nil, nil])
        XCTAssertEqual(drives[0].stats["odometer"], [5, 5, 5])
        XCTAssertEqual(drives[0].stats["rpm"]?.first, 0)
        XCTAssertEqual(AIMechanic.Drive.step(seconds: 3600), 15)
    }

    /// Only the newest read counts: a code from before a clear must not come back.
    func testStoredFaultsAreTheNewestReadOfEachKind() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ai-\(UUID().uuidString).db").path
        let db = Database(path: path)
        try db.open()
        defer { db.close(); try? FileManager.default.removeItem(atPath: path) }
        try db.run("PRAGMA foreign_keys=OFF")
        func snapshot(_ id: String, _ vehicle: String, at: Double, kinds: String, codes: [String]) throws {
            try db.run("INSERT INTO dtc_snapshots (id, vehicle_id, read_at, data_source, kinds) VALUES (?,?,?,'vehicle',?)",
                       [.text(id), .text(vehicle), .real(at), .text(kinds)])
            for c in codes {
                try db.run("INSERT INTO dtc_records (id, snapshot_id, code, raw, kind, ecu, protocol) VALUES (?,?,?,'','stored','7E8','x')",
                           [.text(id + c), .text(id), .text(c)])
            }
        }
        try snapshot("a", "v1", at: 100, kinds: #"["stored","pending"]"#, codes: ["P0420", "P0301"])
        try snapshot("b", "v1", at: 86_400, kinds: #"["stored","pending"]"#, codes: ["P0420"])
        try snapshot("c", "v1", at: 50, kinds: #"["uds"]"#, codes: ["U0100-00"])
        try snapshot("d", "v2", at: 999_999, kinds: #"["stored"]"#, codes: ["P0999"])
        let store = SessionStore(database: db)
        let faults = store.lastFaults(vehicleID: "v1")
        XCTAssertEqual(faults.map(\.code), ["U0100-00", "P0420"])
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(faults.map { AIMechanic.storedCode($0, title: nil, timeZone: utc).status }, ["stored 1970-01-01", "stored 1970-01-02"])
        try snapshot("e", "v1", at: 200_000, kinds: #"["stored","pending"]"#, codes: [])
        XCTAssertEqual(store.lastFaults(vehicleID: "v1").map(\.code), ["U0100-00"])
    }

    func testModuleScanFaultsAreKept() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ai-\(UUID().uuidString).db").path
        let db = Database(path: path)
        try db.open()
        defer { db.close(); try? FileManager.default.removeItem(atPath: path) }
        try db.run("PRAGMA foreign_keys=OFF")
        func module(_ req: String, _ codes: [String], read: Bool = true) -> VAGModuleResult {
            VAGModuleResult(req: req, resp: "77D", vagAddress: "03", friendlyName: "Brakes", friendlyNameTR: "Frenler", coding: .unsupported,
                            faults: codes.map { UDSFault(code: $0, raw: "00 00 00", status: DTCStatus(raw: 0x08), ecu: "77D") }, faultsRead: read)
        }
        let store = SessionStore(database: db)
        try store.recordModuleFaults([module("713", ["C1000-00"])], turkish: true, replacingLast: true)
        XCTAssertEqual(try db.query("SELECT id FROM dtc_snapshots").count, 0)  // no session open
        try store.begin(vehicleID: "v1", dataSource: "vehicle", transport: nil, proto: nil, identity: [:])
        try store.recordModuleFaults([module("713", [], read: false)], turkish: true, replacingLast: true)
        XCTAssertEqual(try db.query("SELECT id FROM dtc_snapshots").count, 0)  // nothing was read
        try store.recordModuleFaults([module("713", ["C1000-00"])], turkish: true, replacingLast: true)
        try store.recordModuleFaults([module("713", ["C1000-00"]), module("714", ["U0100-00"])], turkish: true, replacingLast: true)
        XCTAssertEqual(try db.query("SELECT id FROM dtc_snapshots").count, 1)
        XCTAssertEqual(try db.query("SELECT id FROM dtc_records").count, 2)
        XCTAssertEqual(store.lastFaults(vehicleID: "v1").map(\.ecu), ["713 · Frenler", "714 · Frenler"])
        XCTAssertEqual(store.lastFaults(vehicleID: "v1").map(\.kind), ["archived", "archived"])
        // Cleared: gone for the next question, kept in the history.
        try store.recordModuleFaults([module("713", []), module("714", [])], turkish: true, replacingLast: false)
        XCTAssertEqual(store.lastFaults(vehicleID: "v1").count, 0)
        XCTAssertEqual(try db.query("SELECT id FROM dtc_records").count, 2)
    }

    /// The screen may be gone when the answer comes; each car keeps its own conversation.
    @MainActor func testConversationsOutliveTheScreen() async throws {
        var asked: [AIMechanic.Request] = []
        var next: Result<String, AIMechanic.Failure> = .success("Bak")
        var during: (() -> Void)?
        let chats = AIChats(ask: { asked.append($0); during?(); return next })
        let drive = AIMechanic.Drive(started: "2027-01-01T10:00", stepS: 5, series: [:], stats: [:])
        during = { chats["a"].input = "yarım" }
        await chats.send("  Ses var ", key: "a", lang: "tr", context: .init(), drives: { [drive] })
        XCTAssertEqual(chats["a"].messages.map(\.content), ["Ses var", "Bak"])
        XCTAssertEqual(chats["a"].input, "yarım")
        XCTAssertFalse(chats["a"].busy)
        XCTAssertEqual(asked[0].context?.drives.count, 1)
        XCTAssertEqual(chats["b"], AIChats.Chat())

        during = nil
        next = .failure(.unreachable)
        chats.withContext = false
        chats["a"].input = ""
        await chats.send("Peki?", key: "a", lang: "tr", context: .init(), drives: { [drive] })
        XCTAssertTrue(asked[1].context == nil)
        XCTAssertEqual(asked[1].messages.map(\.content), ["Ses var", "Bak", "Peki?"])
        XCTAssertEqual(chats["a"].messages.count, 2)
        XCTAssertEqual(chats["a"].input, "Peki?")
        XCTAssertTrue(chats["a"].failure == .unreachable)
        chats.clear("a")
        XCTAssertEqual(chats["a"], AIChats.Chat(input: "Peki?"))

        next = .success("geç")
        during = { chats.deleteAll() }
        await chats.send("Sil", key: "a", lang: "tr", context: .init(), drives: { [] })
        XCTAssertEqual(chats["a"], AIChats.Chat())
    }

    func testOldestDrivesAreDroppedFromATooLargeRequest() throws {
        let drives = (0..<4).map {
            AIMechanic.Drive(started: "2027-01-0\($0 + 1)T10:00", stepS: 5, series: ["rpm": Array(repeating: 1000, count: 200) + [nil]], stats: [:])
        }
        let req = AIMechanic.request(lang: "tr", messages: [.init(role: .user, content: "?")], context: .init(dtcsRead: true, drives: drives))
        let whole = try XCTUnwrap(AIMechanic.body(req))
        let text = String(decoding: whole, as: UTF8.self)
        XCTAssertTrue(text.contains("\"step_s\":5"))
        XCTAssertTrue(text.contains("\"dtcs_read\":true"))
        XCTAssertTrue(text.contains("null]"))
        let cut = try JSONDecoder().decode(AIMechanic.Request.self, from: XCTUnwrap(AIMechanic.body(req, limit: whole.count - 1)))
        XCTAssertEqual(cut.context?.drives, Array(drives.dropFirst()))
        XCTAssertEqual(cut.messages.map(\.content), ["?"])
    }
}
