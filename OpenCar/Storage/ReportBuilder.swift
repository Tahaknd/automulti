/// Gathers what was stored about one vehicle and hands it to `Report` to write up.
///
/// The aggregation happens in SQL rather than in Swift: a long session holds tens of thousands of samples
/// and there is no reason to carry them into memory to compute a minimum.
import Foundation

enum ReportBuilder {
    static func build(vehicleID: String) throws -> ReportInput? {
        let db = Database.shared
        guard let vehicle = try Garage.get(vehicleID) else { return nil }

        let sessionRows = try db.query(
            """
            SELECT s.id, s.started_at, s.ended_at, s.transport, s.protocol,
                   (SELECT count(*) FROM telemetry_samples t WHERE t.session_id = s.id) AS samples
            FROM diagnostic_sessions s WHERE s.vehicle_id = ? ORDER BY s.started_at DESC
            """, [.text(vehicleID)])

        let sessions = sessionRows.map {
            ReportInput.Session(
                startedAt: $0["started_at"]?.doubleValue ?? 0,
                endedAt: $0["ended_at"]?.doubleValue,
                transport: $0["transport"]?.stringValue,
                proto: $0["protocol"]?.stringValue,
                sampleCount: Int($0["samples"]?.intValue ?? 0))
        }

        // Aggregated across every session this vehicle has had, which is the point of keeping them together.
        let signalRows = try db.query(
            """
            SELECT t.signal, count(*) AS n, min(t.value) AS lo, max(t.value) AS hi, avg(t.value) AS mean
            FROM telemetry_samples t
            JOIN diagnostic_sessions s ON s.id = t.session_id
            WHERE s.vehicle_id = ? AND t.value IS NOT NULL
            GROUP BY t.signal ORDER BY n DESC
            """, [.text(vehicleID)])

        let signals: [ReportInput.SignalSummary] = signalRows.compactMap { row in
            guard let key = row["signal"]?.stringValue else { return nil }
            let def = Signals.byKey[key]
            return ReportInput.SignalSummary(
                key: key,
                name: def?.name ?? key,
                unit: def?.unit ?? "",
                identifier: def?.identifier,
                count: Int(row["n"]?.intValue ?? 0),
                min: row["lo"]?.doubleValue ?? 0,
                max: row["hi"]?.doubleValue ?? 0,
                mean: row["mean"]?.doubleValue ?? 0)
        }

        let faultRows = try db.query(
            """
            SELECT r.code, r.kind, r.ecu, r.status_byte, r.protocol, s.read_at
            FROM dtc_records r JOIN dtc_snapshots s ON s.id = r.snapshot_id
            WHERE s.vehicle_id = ? ORDER BY s.read_at DESC, r.code
            """, [.text(vehicleID)])

        let faults = faultRows.map {
            ReportInput.Fault(
                code: $0["code"]?.stringValue ?? "",
                kind: $0["kind"]?.stringValue ?? "",
                ecu: $0["ecu"]?.stringValue ?? "",
                statusByte: $0["status_byte"]?.intValue.map { UInt8(truncatingIfNeeded: $0) },
                readAt: $0["read_at"]?.doubleValue ?? 0,
                proto: $0["protocol"]?.stringValue ?? "")
        }

        let ecuRows = try db.query(
            """
            SELECT address, max(name) AS name FROM ecu_snapshots
            WHERE vehicle_id = ? GROUP BY address ORDER BY address
            """, [.text(vehicleID)])
        let ecus = ecuRows.map { (address: $0["address"]?.stringValue ?? "", name: $0["name"]?.stringValue) }

        return ReportInput(
            vehicle: vehicle, facts: nil, sessions: sessions, signals: signals,
            faults: faults, ecus: ecus, generatedAt: DB.now())
    }
}
