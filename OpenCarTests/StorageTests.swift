import XCTest
import SQLite3
@testable import OpenCar

/// The database file itself, in a temporary folder: what a phone that already has data sees after an update.
final class StorageTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("opencar-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func columns(_ db: Database, _ table: String) throws -> [String] {
        try db.query("PRAGMA table_info(\(table))").compactMap { $0["name"]?.stringValue }
    }

    func testMigrationsAreOnlyForColumnsThatAreMissing() {
        XCTAssertEqual(Schema.migrations(existing: ["telemetry_samples": ["id", "session_id", "signal", "ts", "value", "latency_ms", "error"]]),
                       ["ALTER TABLE telemetry_samples ADD COLUMN ecu TEXT;"])
        XCTAssertEqual(Schema.migrations(existing: ["telemetry_samples": ["id", "ecu"]]), [])
        XCTAssertEqual(Schema.migrations(existing: [:]), [], "a table that is not there is created whole")
        XCTAssertTrue(Schema.addedColumns.allSatisfy { !$0.type.uppercased().contains("NOT NULL") }, "additive and nullable only")
    }

    /// AUD-10: a database written by the build before this one has no `ecu` column on its samples. Opening
    /// it adds the column, keeps the rows (their source stays unknown), and opening it again changes nothing.
    func testAnExistingDatabaseGainsTheSampleSourceColumn() throws {
        let path = folder.appendingPathComponent("old.db").path
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &raw), SQLITE_OK)
        let old = """
        CREATE TABLE telemetry_samples (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT NOT NULL, signal TEXT NOT NULL,
          ts REAL NOT NULL, value REAL, latency_ms REAL, error TEXT);
        INSERT INTO telemetry_samples (session_id, signal, ts, value) VALUES ('s1', 'rpm', 1.0, 812.5);
        """
        XCTAssertEqual(sqlite3_exec(raw, old, nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)

        let db = Database(path: path)
        try db.open()
        XCTAssertTrue(try columns(db, "telemetry_samples").contains("ecu"))
        let before = try db.query("SELECT signal, value, ecu FROM telemetry_samples")
        XCTAssertEqual(before.count, 1)
        XCTAssertEqual(before[0]["value"]?.doubleValue, 812.5)
        XCTAssertNil(before[0]["ecu"]?.stringValue, "an old row's source is unknown, not invented")
        db.close()

        let again = Database(path: path)
        try again.open()
        XCTAssertEqual(try columns(again, "telemetry_samples").filter { $0 == "ecu" }.count, 1)
        again.close()
    }

    /// A database whose schema cannot be brought up to date does not count as open: the failure is
    /// reported every time, not once and then hidden behind a handle that is half set up (after which
    /// every sample insert naming the new column would fail unseen).
    func testAFailedOpenIsNotLeftHalfOpen() throws {
        let path = folder.appendingPathComponent("broken.db").path
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &raw), SQLITE_OK)
        // `telemetry_samples` exists as a view: `CREATE TABLE IF NOT EXISTS` passes, the index cannot be made.
        XCTAssertEqual(sqlite3_exec(raw, "CREATE VIEW telemetry_samples AS SELECT 1 AS session_id, 'x' AS signal, 1.0 AS ts;", nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)

        let db = Database(path: path)
        XCTAssertThrowsError(try db.open())
        XCTAssertThrowsError(try db.open(), "the second open tries again and fails again, it does not pretend")
        XCTAssertThrowsError(try db.query("SELECT 1"), "and the database is not usable in between")

        // Repaired, the same object opens it.
        XCTAssertEqual(sqlite3_open(path, &raw), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(raw, "DROP VIEW telemetry_samples;", nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)
        try db.open()
        XCTAssertTrue(try columns(db, "telemetry_samples").contains("ecu"))
        db.close()
    }

    /// A new database has the column from the start, and the store writes each sample with its ECU.
    func testSamplesAreStoredWithTheECUTheyCameFrom() throws {
        let db = Database(path: folder.appendingPathComponent("new.db").path)
        try db.open()
        defer { db.close() }
        XCTAssertTrue(try columns(db, "telemetry_samples").contains("ecu"))

        try db.run("PRAGMA foreign_keys=OFF")   // the vehicle row is not what this test is about
        let store = SessionStore(database: db)
        try store.begin(vehicleID: "v1", dataSource: "vehicle", transport: "test", proto: "6", identity: [:])
        store.record(signal: "rpm", value: 812.5, ecu: "7E8")
        store.record(signal: "rpm", value: 0, ecu: "7E9")
        store.record(signal: "coolant_temp", value: 90)
        store.flush()

        let rows = try db.query("SELECT signal, value, ecu FROM telemetry_samples ORDER BY id")
        XCTAssertEqual(rows.map { $0["ecu"]?.stringValue }, ["7E8", "7E9", nil])
        XCTAssertEqual(rows.map { $0["signal"]?.stringValue }, ["rpm", "rpm", "coolant_temp"])
        store.end()
    }

    /// The protocol memory reads what sessions already record: no table, no column, no setting of its own.
    func testTheProtocolMemoryIsReadFromRecordedSessions() throws {
        let db = Database(path: folder.appendingPathComponent("memory.db").path)
        try db.open()
        defer { db.close() }
        try db.run("PRAGMA foreign_keys=OFF")
        let store = SessionStore(database: db)
        XCTAssertNil(ProtocolMemory.pick(sessions: store.recentIdentities(), adapter: ["ble_id": "A"]))
        try store.begin(vehicleID: "v1", dataSource: "vehicle", transport: "BLE", proto: "ISO 15765-4 (CAN 11/500)",
                        identity: ["ble_id": "A", "protocol_id": "6"])
        store.end()
        Thread.sleep(forTimeInterval: 0.01)
        try store.begin(vehicleID: "v2", dataSource: "vehicle", transport: "BLE", proto: "ISO 9141-2",
                        identity: ["ble_id": "B", "protocol_id": "3"])
        store.end()
        XCTAssertEqual(ProtocolMemory.pick(sessions: store.recentIdentities(), adapter: ["ble_id": "A"]),
                       ProtocolMemory.Remembered(vehicleID: "v1", protocolID: "6"))
        XCTAssertEqual(ProtocolMemory.pick(sessions: store.recentIdentities(), adapter: ["ble_id": "B"]),
                       ProtocolMemory.Remembered(vehicleID: "v2", protocolID: "3"))
        XCTAssertEqual(try db.query("SELECT name FROM sqlite_master WHERE type = 'table'").count,
                       try Database(path: folder.appendingPathComponent("plain.db").path).tableCount())
    }

    // MARK: - Values that are not measurements (`ReportFilter`)

    private func summary(_ db: Database) throws -> [String: (n: Int64, lo: Double, hi: Double)] {
        let rows = try db.query("""
            SELECT t.signal, count(*) AS n, min(t.value) AS lo, max(t.value) AS hi FROM telemetry_samples t
            WHERE t.value IS NOT NULL AND \(ReportFilter.measured) GROUP BY t.signal
            """)
        return Dictionary(uniqueKeysWithValues: rows.map {
            ($0["signal"]!.stringValue!, ($0["n"]!.intValue!, $0["lo"]!.doubleValue!, $0["hi"]!.doubleValue!))
        })
    }

    private func filled(_ name: String, _ samples: [(String, Double)]) throws -> Database {
        let db = Database(path: folder.appendingPathComponent(name).path)
        try db.open()
        try db.run("PRAGMA foreign_keys=OFF")
        for (i, s) in samples.enumerated() {
            try db.run("INSERT INTO telemetry_samples (session_id, signal, ts, value, ecu) VALUES ('s', ?, ?, ?, '7E8')",
                       [.text(s.0), .real(Double(i)), .real(s.1)])
        }
        return db
    }

    func testPlaceholdersStayOutOfTheReport() throws {
        var samples: [(String, Double)] = [("ambient_temp", -40), ("ambient_temp", 8), ("ambient_temp", 10),
                                           ("max_map", 0), ("max_lambda", 33),
                                           ("egr_commanded", 0), ("egr_error", -100),
                                           ("egr_commanded", 20), ("egr_error", 5)]
        for _ in 0..<40 { samples.append(("catalyst_t_b1s1", 0)); samples.append(("catalyst_t_b1s2", 180)) }
        let db = try filled("placeholders.db", samples)
        defer { db.close() }
        let out = try summary(db)
        XCTAssertEqual(out["ambient_temp"]?.lo, 8)
        XCTAssertNil(out["max_map"])
        XCTAssertEqual(out["max_lambda"]?.hi, 33)
        XCTAssertEqual(out["egr_error"]?.n, 1)
        XCTAssertEqual(out["egr_error"]?.lo, 5)
        XCTAssertNil(out["catalyst_t_b1s1"])
        XCTAssertEqual(out["catalyst_t_b1s2"]?.n, 40)
        XCTAssertEqual(try db.query("SELECT count(*) AS n FROM telemetry_samples").first?["n"]?.intValue, Int64(samples.count))
    }

    /// What could be a fault or a real reading is kept.
    func testRealReadingsAreNotTakenForPlaceholders() throws {
        let db = try filled("real.db", [("coolant_temp", -40), ("coolant_temp", 80), ("ambient_temp", -40),
                                        ("catalyst_t_b1s1", 0), ("catalyst_t_b1s1", 12), ("egr_error", -100), ("rpm", 0)])
        defer { db.close() }
        let out = try summary(db)
        XCTAssertEqual(out["coolant_temp"]?.lo, -40, "a broken sensor circuit reads -40")
        XCTAssertEqual(out["ambient_temp"]?.lo, -40, "nothing warmer in the session to contradict it")
        XCTAssertEqual(out["catalyst_t_b1s1"]?.lo, 0)
        XCTAssertEqual(out["egr_error"]?.lo, -100, "no commanded EGR to compare with")
        XCTAssertEqual(out["rpm"]?.lo, 0)
    }
}

private extension Database {
    func tableCount() throws -> Int {
        try open()
        defer { close() }
        return try query("SELECT name FROM sqlite_master WHERE type = 'table'").count
    }
}
