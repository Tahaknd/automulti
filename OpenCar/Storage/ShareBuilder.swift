/// Turns one finished session into the payload the person agreed to share.
///
/// Most of a session is in the database by the time it ends. Some of it never is: the traffic log and the
/// MARK presses live only in memory, and the calibration identifiers are read into the live session but not
/// stored. So the session hands over a `ShareCapture` the moment it ends — before the next connection
/// clears the log — and this reads the rest from the database.
///
/// What is deliberately not read: the vehicle's nickname and notes, its mileage, the Wi-Fi adapter's host,
/// and the identifier iOS gave the Bluetooth peripheral. None of those describe the car or the adapter;
/// they describe the person.
import Foundation

/// The parts of a session that exist only in memory, taken when it ends.
struct ShareCapture {
    struct Line {
        let at: Date
        let dir: String
        let text: String
    }

    let sessionID: String
    let lines: [Line]
    let marks: [Date]
    let identity: [String: String]
    let vin: String?
    let calibrationID: String?
    let calibrationVerification: String?
    /// Every reply header that answered during discovery, named or not.
    let respondingECUs: [String]
    let supportedPids: Set<UInt8>
    let supportedMids: Set<UInt8>
}

enum ShareBuilder {
    /// The VIN the bundled fake adapter (`tools/fake-elm`) reports. A session against it is a developer
    /// exercising the app, not a car, and the contract says those are never sent.
    static let developerVINs: Set<String> = ["VF1TESTVAN1234567"]

    /// Nil when the session must not be sent at all: simulated, a developer's fake adapter, or not found.
    static func build(_ capture: ShareCapture, installID: String,
                      client: SharePayload.Client) throws -> SharePayload? {
        let db = Database.shared
        guard let head = try db.first(
            "SELECT * FROM diagnostic_sessions WHERE id = ?", [.text(capture.sessionID)]),
            let vehicleID = head["vehicle_id"]?.stringValue,
            let car = try db.first("SELECT * FROM vehicles WHERE id = ?", [.text(vehicleID)])
        else { return nil }

        let dataSource = head["data_source"]?.stringValue ?? ""
        if dataSource == "simulator" || car["is_simulated"]?.boolValue == true { return nil }
        if isLoopback(capture.identity["host"]) { return nil }
        let vin = car["vin"]?.stringValue ?? capture.vin
        if let vin, developerVINs.contains(vin.uppercased()) { return nil }

        let transportText = head["transport"]?.stringValue ?? capture.identity["transport"]
        let session = SharePayload.Session(
            startedAt: SharePayload.iso(epoch: head["started_at"]?.doubleValue ?? 0),
            endedAt: head["ended_at"]?.doubleValue.map { SharePayload.iso(epoch: $0) },
            dataSource: dataSource,
            transport: SharePayload.transportKind(transportText),
            proto: head["protocol"]?.stringValue ?? capture.identity["protocol"],
            endReason: nil)

        let stn = capture.identity["stn_version"]
        let adapter = SharePayload.Adapter(
            identity: stn ?? capture.identity["elm_version"],
            deviceName: capture.identity["ble_device"],
            chip: stn != nil ? "stn" : (capture.identity["elm_version"] != nil ? "elm327" : nil))

        let vehicle = SharePayload.Vehicle(
            vin: vin,
            vinPrefix: VINRedaction.prefix(of: vin),
            vinSource: SharePayload.vinSourceKind(car["vin_source"]?.stringValue),
            manufacturer: nonEmpty(car["manufacturer"]?.stringValue),
            model: nonEmpty(car["model"]?.stringValue),
            modelYear: car["model_year"]?.intValue.map(Int.init),
            engine: nonEmpty(car["engine"]?.stringValue),
            fuelType: nonEmpty(car["fuel_type"]?.stringValue),
            obdStandard: nonEmpty(car["obd_standard"]?.stringValue),
            calibrationIDs: [capture.calibrationID].compactMap(nonEmpty),
            cvns: [capture.calibrationVerification].compactMap(nonEmpty))

        // Named ECUs come from the database; the ones that answered without giving a name are only known to
        // the live session. Both are real answers, so both are listed. Every address here is in the
        // standard OBD range — this app asks nothing else — hence the scope.
        var names: [String: String?] = [:]
        for a in capture.respondingECUs { names[a] = .some(nil) }
        for row in try db.query(
            "SELECT address, max(name) AS name FROM ecu_snapshots WHERE session_id = ? GROUP BY address",
            [.text(capture.sessionID)]) {
            if let a = row["address"]?.stringValue { names[a] = .some(row["name"]?.stringValue) }
        }
        let ecus = names.keys.sorted().map {
            SharePayload.ECU(address: $0, name: names[$0] ?? nil, scope: "emissions_only")
        }

        // The vehicle's own support bitmaps, against every signal this app knows. Not supported is as much
        // an answer as supported. The bitmaps are merged across ECUs as the session reads them, so which
        // ECU claimed a signal is not known here.
        let capabilities = Signals.pollable.compactMap { s -> SharePayload.Capability? in
            if let pid = s.pid { return .init(signal: s.key, supported: capture.supportedPids.contains(pid), ecu: nil) }
            if let mid = s.mid { return .init(signal: s.key, supported: capture.supportedMids.contains(mid), ecu: nil) }
            return nil
        }

        let dtcs = try db.query(
            """
            SELECT r.code, r.raw, r.kind, r.ecu, r.status_byte, s.read_at
            FROM dtc_records r JOIN dtc_snapshots s ON s.id = r.snapshot_id
            WHERE s.session_id = ? ORDER BY s.read_at, r.code
            """, [.text(capture.sessionID)]).map {
            SharePayload.DTC(
                readAt: SharePayload.iso(epoch: $0["read_at"]?.doubleValue ?? 0),
                code: $0["code"]?.stringValue ?? "",
                raw: $0["raw"]?.stringValue ?? "",
                kind: $0["kind"]?.stringValue ?? "",
                ecu: nonEmpty($0["ecu"]?.stringValue),
                statusByte: $0["status_byte"]?.intValue.map(Int.init))
        }

        // Every sample; `ShareEncoding.fit` cuts to the server's limit afterwards, from the middle.
        let samples = try db.query(
            "SELECT signal, ts, value, latency_ms, error FROM telemetry_samples WHERE session_id = ? ORDER BY ts, id",
            [.text(capture.sessionID)]).map {
            SharePayload.Sample(
                ts: SharePayload.iso(epoch: $0["ts"]?.doubleValue ?? 0),
                signal: $0["signal"]?.stringValue ?? "",
                value: $0["value"]?.doubleValue,
                latencyMs: $0["latency_ms"]?.doubleValue,
                error: $0["error"]?.stringValue)
        }

        let events = capture.marks.map {
            SharePayload.Event(ts: SharePayload.iso($0), kind: "manual_shake", note: nil)
        }

        let raw = capture.lines.map {
            SharePayload.TrafficLine(ts: SharePayload.iso($0.at), dir: $0.dir, text: $0.text)
        }
        // The VIN as the car reported it in this session too, in case the stored one differs.
        var traffic = VINRedaction.sanitize(raw, vin: vin)
        if let other = capture.vin, other.uppercased() != vin?.uppercased() {
            traffic = VINRedaction.sanitize(traffic, vin: other)
        }
        // The app's own lines name the Wi-Fi adapter's address; the address of a box on someone's local
        // network is not something the server needs.
        if let host = capture.identity["host"], !host.isEmpty {
            traffic = traffic.map {
                var l = $0
                l.text = l.text.replacingOccurrences(of: host, with: "[host]")
                return l
            }
        }

        return SharePayload(
            installID: installID, sessionID: capture.sessionID, client: client, session: session,
            adapter: adapter, vehicle: vehicle, ecus: ecus, capabilities: capabilities, dtcs: dtcs,
            samples: samples, events: events, traffic: traffic)
    }

    /// A Wi-Fi adapter on this very device is the fake one a developer runs; no car sits behind it.
    static func isLoopback(_ host: String?) -> Bool {
        guard let h = host?.lowercased() else { return false }
        return h == "localhost" || h.hasPrefix("127.") || h == "::1"
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return s
    }
}
