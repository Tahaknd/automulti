/// Everything a connection produced, written where it can be read again.
///
/// A session is one connection to one vehicle. Samples are buffered and written in batches because a poll
/// loop produces ten or more a second and a synchronous insert per sample would stutter the interface; the
/// cost is that a crash loses the last couple of seconds rather than nothing.
import Foundation

struct StoredDTC {
    let code: String
    let raw: String
    /// stored | pending | permanent, or a UDS status description.
    let kind: String
    let ecu: String
    let statusByte: UInt8?
    let proto: String
}

final class SessionStore {
    /// The app's database; a test hands in one of its own.
    private let db: Database

    init(database: Database = .shared) { db = database }

    private(set) var sessionID: String?
    private(set) var vehicleID: String?

    private var buffer: [(signal: String, ts: Double, value: Double?, error: String?, ecu: String?)] = []
    private let lock = NSLock()
    private var lastFlush = Date.distantPast
    private let flushEvery: TimeInterval = 2.0
    private let flushAt = 100

    // MARK: - Protocol memory

    /// The most recent sessions, newest first, as `ProtocolMemory.pick` wants them. A read of what is
    /// already recorded.
    func recentIdentities(limit: Int = 30) -> [(vehicleID: String, identity: String?)] {
        let rows = (try? db.query(
            "SELECT vehicle_id, adapter_identity FROM diagnostic_sessions ORDER BY started_at DESC LIMIT ?",
            [.int(Int64(limit))])) ?? []
        return rows.compactMap { row in
            guard let vehicle = row["vehicle_id"]?.stringValue else { return nil }
            return (vehicleID: vehicle, identity: row["adapter_identity"]?.stringValue)
        }
    }

    // MARK: - Session lifecycle

    func begin(vehicleID: String, dataSource: String, transport: String?, proto: String?,
               identity: [String: String]) throws {
        let id = DB.uuid()
        let json = (try? JSONSerialization.data(withJSONObject: identity))
            .flatMap { String(data: $0, encoding: .utf8) }
        try db.run(
            """
            INSERT INTO diagnostic_sessions (id, vehicle_id, started_at, data_source, transport, protocol,
              adapter_identity) VALUES (?,?,?,?,?,?,?)
            """,
            [.text(id), .text(vehicleID), .real(DB.now()), .text(dataSource),
             DB.text(transport), DB.text(proto), DB.text(json)])
        sessionID = id
        self.vehicleID = vehicleID
    }

    func end() {
        flush()
        guard let id = sessionID else { return }
        // Not "AND ended_at IS NULL": a checkpoint may have written a provisional end already.
        try? db.run(
            "UPDATE diagnostic_sessions SET ended_at = ? WHERE id = ?",
            [.real(DB.now()), .text(id)])
        sessionID = nil
    }

    /// Writes what is buffered and a provisional end time, and leaves the session open: called when the
    /// link is lost or the phone locks. If the app never gets to end the session (iOS ended it in the
    /// background), the session still has its samples and a length; if it goes on, `end` moves the time.
    func checkpoint() {
        flush()
        guard let id = sessionID else { return }
        try? db.run("UPDATE diagnostic_sessions SET ended_at = ? WHERE id = ?", [.real(DB.now()), .text(id)])
    }

    // MARK: - Samples

    static let insertSample = "INSERT INTO telemetry_samples (session_id, signal, ts, value, error, ecu) VALUES (?,?,?,?,?,?)"

    /// `ecu`: the reply header of the control unit the value came from (`7E8`), so two ECUs reporting the
    /// same signal can be told apart afterwards (AUD-10). Nil where the source is not known.
    /// `at`: when the value was read (the moment its answer arrived); now when not given. Several values
    /// of one answer carry the same time, and a value is never stamped with the time it was written.
    func record(signal: String, value: Double?, error: String? = nil, ecu: String? = nil, at: Date? = nil) {
        guard sessionID != nil else { return }
        lock.lock()
        buffer.append((signal, at?.timeIntervalSince1970 ?? DB.now(), value, error, ecu))
        let due = buffer.count >= flushAt || Date().timeIntervalSince(lastFlush) >= flushEvery
        lock.unlock()
        if due { flush() }
    }

    func flush() {
        lock.lock()
        guard !buffer.isEmpty, let id = sessionID else { lock.unlock(); return }
        let batch = buffer
        buffer.removeAll(keepingCapacity: true)
        lastFlush = Date()
        lock.unlock()

        try? db.run("BEGIN")
        for s in batch {
            try? db.run(
                SessionStore.insertSample,
                [.text(id), .text(s.signal), .real(s.ts), DB.real(s.value), DB.text(s.error), DB.text(s.ecu)])
        }
        try? db.run("COMMIT")
    }

    // MARK: - Drives for AI Mekanik

    /// The codes of the vehicle's newest stored fault reads: the newest OBD, UDS and module-scan read. Not every
    /// code it ever held: an older read, or the one just before a clear, lists codes that may be gone.
    func lastFaults(vehicleID: String) -> [ReportInput.Fault] {
        ["= '[\"uds\"]'", "= '[\"\(Self.moduleScanKind)\"]'", "NOT IN ('[\"uds\"]', '[\"\(Self.moduleScanKind)\"]')"].flatMap { which in
            (try? db.query(
                """
                SELECT r.code, r.kind, r.ecu, r.status_byte, r.protocol, s.read_at
                FROM dtc_records r JOIN dtc_snapshots s ON s.id = r.snapshot_id
                WHERE s.id = (SELECT id FROM dtc_snapshots WHERE vehicle_id = ? AND data_source = 'vehicle'
                              AND kinds \(which) ORDER BY read_at DESC LIMIT 1)
                ORDER BY r.code
                """, [.text(vehicleID)])) ?? []
        }.map {
            ReportInput.Fault(
                code: $0["code"]?.stringValue ?? "", kind: $0["kind"]?.stringValue ?? "",
                ecu: $0["ecu"]?.stringValue ?? "",
                statusByte: $0["status_byte"]?.intValue.map { UInt8(truncatingIfNeeded: $0) },
                readAt: $0["read_at"]?.doubleValue ?? 0,
                proto: $0["protocol"]?.stringValue ?? "")
        }
    }

    /// The vehicle's last recorded drives, oldest first, thinned out as `AIMechanic.Drive` describes. SQLite does
    /// the averaging, so an hour of samples never comes into memory. Call it off the main thread.
    func recentDrives(vehicleID: String, limit: Int = AIMechanic.Drive.maxDrives) -> [AIMechanic.Drive] {
        typealias Drive = AIMechanic.Drive
        let sessions = (try? db.query(
            """
            SELECT id FROM diagnostic_sessions WHERE vehicle_id = ? AND data_source = 'vehicle'
            ORDER BY started_at DESC LIMIT 30
            """, [.text(vehicleID)])) ?? []
        var out: [Drive] = []
        for id in sessions.compactMap({ $0["id"]?.stringValue }) {
            guard out.count < limit else { break }
            guard let span = try? db.first(
                    "SELECT min(ts) AS a, max(ts) AS b FROM telemetry_samples WHERE session_id = ? AND value IS NOT NULL",
                    [.text(id)]),
                  let from = span["a"]?.doubleValue, let to = span["b"]?.doubleValue,
                  to - from >= Drive.minSeconds else { continue }
            let step = Drive.step(seconds: to - from)
            let slots = Int((to - from) / Double(step)) + 1

            var stats: [String: [Double]] = [:]
            for r in (try? db.query(
                """
                SELECT signal, min(value) AS lo, avg(value) AS mean, max(value) AS hi FROM telemetry_samples
                WHERE session_id = ? AND value IS NOT NULL GROUP BY signal ORDER BY count(*) DESC LIMIT ?
                """, [.text(id), .int(Int64(Drive.maxStats))])) ?? [] {
                let v = ["lo", "mean", "hi"].compactMap { r[$0]?.doubleValue }.filter(\.isFinite)
                if let key = r["signal"]?.stringValue, v.count == 3 { stats[key] = v.map { ($0 * 100).rounded() / 100 } }
            }

            let keys = Drive.seriesKeys
            var series: [String: [Double?]] = [:]
            for r in (try? db.query(
                """
                SELECT signal, CAST((ts - ?) / ? AS INTEGER) AS slot, avg(value) AS mean FROM telemetry_samples
                WHERE session_id = ? AND value IS NOT NULL
                  AND signal IN (\(keys.map { _ in "?" }.joined(separator: ",")))
                GROUP BY signal, slot
                """, [.real(from), .real(Double(step)), .text(id)] + keys.map { .text($0) })) ?? [] {
                guard let key = r["signal"]?.stringValue, let slot = r["slot"]?.intValue.map(Int.init),
                      (0..<slots).contains(slot), let mean = r["mean"]?.doubleValue, mean.isFinite else { continue }
                series[key, default: Array(repeating: nil, count: slots)][slot] = (mean * 10).rounded() / 10
            }
            out.append(Drive(started: Drive.stamp(from), stepS: step, series: series, stats: stats))
        }
        return out.reversed()
    }

    // MARK: - Fault codes

    @discardableResult
    func recordDTCs(_ codes: [StoredDTC], kinds: [String], errors: [String],
                    dataSource: String) throws -> String? {
        guard let vehicleID else { return nil }
        let snapshot = DB.uuid()
        let json: ([String]) -> String = { list in
            (try? JSONSerialization.data(withJSONObject: list))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        }
        try db.run(
            """
            INSERT INTO dtc_snapshots (id, vehicle_id, session_id, read_at, data_source, kinds, errors)
            VALUES (?,?,?,?,?,?,?)
            """,
            [.text(snapshot), .text(vehicleID), DB.text(sessionID), .real(DB.now()),
             .text(dataSource), .text(json(kinds)), .text(json(errors))])

        for c in codes {
            try db.run(
                """
                INSERT INTO dtc_records (id, snapshot_id, code, raw, kind, ecu, status_byte, protocol)
                VALUES (?,?,?,?,?,?,?,?)
                """,
                [.text(DB.uuid()), .text(snapshot), .text(c.code), .text(c.raw), .text(c.kind),
                 .text(c.ecu), DB.int(c.statusByte.map(Int.init)), .text(c.proto)])
        }
        return snapshot
    }

    /// The `kinds` of a snapshot that holds a module scan's faults. Sharing leaves these out: it sends the same
    /// faults with the modules.
    static let moduleScanKind = "module_scan"

    /// Keeps the faults of the scanned modules, so they are known after the app closes. `vagModules` adds up over a
    /// session, so a new scan replaces the session's last stored one (`replacingLast`); after a clear it does not,
    /// so what was cleared stays on record. An empty list is stored too: it says the codes are gone.
    func recordModuleFaults(_ modules: [VAGModuleResult], turkish: Bool, replacingLast: Bool) throws {
        let read = modules.filter(\.faultsRead)
        guard let id = sessionID, !read.isEmpty else { return }
        let old = replacingLast ? try db.first(
            "SELECT id FROM dtc_snapshots WHERE session_id = ? AND kinds = ? ORDER BY read_at DESC LIMIT 1",
            [.text(id), .text("[\"\(Self.moduleScanKind)\"]")])?["id"]?.stringValue : nil
        try recordDTCs(
            read.flatMap { m in
                m.faults.map {
                    StoredDTC(code: $0.code, raw: $0.raw, kind: $0.status.isActive ? "active" : "archived",
                              ecu: "\(m.req) · \(turkish ? m.friendlyNameTR : m.friendlyName)",
                              statusByte: $0.status.raw, proto: "UDS 0x19")
                }
            }, kinds: [Self.moduleScanKind], errors: [], dataSource: "vehicle")
        // The old one goes only once the new one is in.
        if let old {
            try db.run("DELETE FROM dtc_records WHERE snapshot_id = ?", [.text(old)])
            try db.run("DELETE FROM dtc_snapshots WHERE id = ?", [.text(old)])
        }
    }

    // MARK: - ECUs

    func recordECUs(_ ecus: [(address: String, name: String?, pids: [UInt8], mids: [UInt8])]) {
        guard let vehicleID else { return }
        let hex: ([UInt8]) -> String = { list in
            (try? JSONSerialization.data(withJSONObject: list.map { Int($0) }))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        }
        for e in ecus {
            try? db.run(
                """
                INSERT INTO ecu_snapshots (id, vehicle_id, session_id, read_at, address, name,
                  supported_pids, supported_mids) VALUES (?,?,?,?,?,?,?,?)
                """,
                [.text(DB.uuid()), .text(vehicleID), DB.text(sessionID), .real(DB.now()),
                 .text(e.address), DB.text(e.name), .text(hex(e.pids)), .text(hex(e.mids))])
        }
    }
}
