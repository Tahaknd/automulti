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
    /// Lines the traffic log had to drop (between its kept head and tail); non-zero marks the payload truncated.
    var linesDropped: Int = 0
    let marks: [Date]
    let identity: [String: String]
    let vin: String?
    let calibrationID: String?
    let calibrationVerification: String?
    /// Every ECU's calibration IDs and CVNs, as "<header> <value>".
    var calibrationIDsAll: [String] = []
    var cvnsAll: [String] = []
    /// Every reply header that answered during discovery, named or not.
    let respondingECUs: [String]
    let supportedPids: Set<UInt8>
    let supportedMids: Set<UInt8>
    /// The VAG module-scan results. Empty either when no scan ran or when one ran and no module answered;
    /// `moduleScanRan` tells the two apart. The raw scan traffic is already in `lines`, redacted with the rest.
    let modules: [VAGModuleResult]
    /// Whether a VAG module scan was run in this session at all. Drives whether the payload carries a
    /// `modules` key (present, possibly empty, when a scan ran; absent when none did).
    let moduleScanRan: Bool
    let startedAt: Date
    /// Why it ended ("user", "background", or the error). Addresses are taken out before it is sent.
    var endReason: String? = nil
    /// The Wi-Fi adapter's address, known even when the connection never got as far as `identity`.
    var host: String? = nil
    /// Set when there is no stored session: what kind of contact this was. `sessionID` is then a fresh UUID.
    var attempt: String? = nil
    var transport: String? = nil
    var writes: [WriteJournal.Entry] = []
}

enum ShareBuilder {
    /// The VIN the bundled fake adapter (`tools/fake-elm`) reports. A session against it is a developer
    /// exercising the app, not a car, and the contract says those are never sent.
    static let developerVINs: Set<String> = ["VF1TESTVAN1234567"]

    /// The contract's `modules` caps: at most 200 modules, 2000 DTCs per module, 4 KiB of coding text.
    static let moduleLimit = 200
    static let moduleDTCLimit = 2000
    static let codingLimit = 4096

    /// Nil when the session must not be sent at all: simulated, a developer's fake adapter, or not found.
    static func build(_ capture: ShareCapture, installID: String,
                      client: SharePayload.Client) throws -> SharePayload? {
        if let event = capture.attempt { return attempt(capture, event: event, installID: installID, client: client) }
        let db = Database.shared
        guard let head = try db.first(
            "SELECT * FROM diagnostic_sessions WHERE id = ?", [.text(capture.sessionID)]),
            let vehicleID = head["vehicle_id"]?.stringValue,
            let car = try db.first("SELECT * FROM vehicles WHERE id = ?", [.text(vehicleID)])
        else { return nil }

        let dataSource = head["data_source"]?.stringValue ?? ""
        if dataSource == "simulator" || car["is_simulated"]?.boolValue == true { return nil }
        if isLoopback(capture.host ?? capture.identity["host"]) { return nil }
        let vin = car["vin"]?.stringValue ?? capture.vin
        if let vin, developerVINs.contains(vin.uppercased()) { return nil }

        let transportText = head["transport"]?.stringValue ?? capture.identity["transport"]
        let session = SharePayload.Session(
            startedAt: SharePayload.iso(epoch: head["started_at"]?.doubleValue ?? 0),
            endedAt: head["ended_at"]?.doubleValue.map { SharePayload.iso(epoch: $0) },
            dataSource: dataSource,
            transport: SharePayload.transportKind(transportText),
            proto: head["protocol"]?.stringValue ?? capture.identity["protocol"],
            endReason: cleanReason(capture))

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
            calibrationIDs: allValues(capture.calibrationIDsAll, fallback: capture.calibrationID),
            cvns: allValues(capture.cvnsAll, fallback: capture.calibrationVerification))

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

        let traffic = sanitizedTraffic(capture, vin: vin)
        let dtcReads = try db.query(
            "SELECT read_at, kinds, errors FROM dtc_snapshots WHERE session_id = ? ORDER BY read_at",
            [.text(capture.sessionID)]).map {
            SharePayload.DTCRead(readAt: SharePayload.iso(epoch: $0["read_at"]?.doubleValue ?? 0),
                                 kinds: strings($0["kinds"]?.stringValue),
                                 errors: strings($0["errors"]?.stringValue).map { scrub($0, capture) })
        }

        // VAG module-scan results, when a scan ran. The VIN as the car reported it in this session too,
        // in case the stored one differs — same as the traffic above.
        let modules = modulePayload(
            capture.modules, scanRan: capture.moduleScanRan, vin: vin, otherVIN: capture.vin)

        var payload = SharePayload(
            installID: installID, sessionID: capture.sessionID, client: client, session: session,
            adapter: adapter, vehicle: vehicle, ecus: ecus, capabilities: capabilities, dtcs: dtcs,
            samples: samples, events: events, traffic: traffic, modules: modules)
        if capture.linesDropped > 0 { payload.truncated = true }
        if !dtcReads.isEmpty { payload.dtcReads = dtcReads }
        let writes = writePayload(capture.writes, vin: vin, otherVIN: capture.vin)
        if !writes.isEmpty { payload.writes = writes }
        return payload
    }

    /// Contact that never became a session. There is no database row, so this is built from memory alone: how far
    /// it got, why it ended, what the adapter said and every line exchanged.
    static func attempt(_ capture: ShareCapture, event: String, installID: String,
                        client: SharePayload.Client) -> SharePayload? {
        if isLoopback(capture.host ?? capture.identity["host"]) { return nil }
        let vin = capture.vin
        if let vin, developerVINs.contains(vin.uppercased()) { return nil }
        let reason = cleanReason(capture)
        let stn = capture.identity["stn_version"]
        var payload = SharePayload(
            installID: installID, sessionID: capture.sessionID, client: client,
            session: .init(startedAt: SharePayload.iso(capture.startedAt), endedAt: SharePayload.iso(Date()),
                           dataSource: "vehicle", transport: capture.transport,
                           proto: capture.identity["protocol"], endReason: reason),
            adapter: .init(identity: stn ?? capture.identity["elm_version"], deviceName: capture.identity["ble_device"],
                           chip: stn != nil ? "stn" : (capture.identity["elm_version"] != nil ? "elm327" : nil)),
            vehicle: .init(vin: vin, vinPrefix: VINRedaction.prefix(of: vin), vinSource: vin == nil ? nil : "electronic",
                           calibrationIDs: allValues(capture.calibrationIDsAll, fallback: capture.calibrationID),
                           cvns: allValues(capture.cvnsAll, fallback: capture.calibrationVerification)),
            ecus: capture.respondingECUs.map { .init(address: $0, name: nil, scope: "emissions_only") },
            capabilities: [], dtcs: [], samples: [], events: [], traffic: sanitizedTraffic(capture, vin: vin),
            modules: modulePayload(capture.modules, scanRan: capture.moduleScanRan, vin: vin, otherVIN: nil))
        payload.record = "attempt"
        payload.attempt = .init(event: event, detail: reason)
        payload.truncated = capture.linesDropped > 0
        let writes = writePayload(capture.writes, vin: vin, otherVIN: nil)
        if !writes.isEmpty { payload.writes = writes }
        return payload
    }

    /// The session's lines with the VIN's serial and the adapter's addresses taken out.
    static func sanitizedTraffic(_ capture: ShareCapture, vin: String?) -> [SharePayload.TrafficLine] {
        let raw = capture.lines.map {
            SharePayload.TrafficLine(ts: SharePayload.iso($0.at), dir: $0.dir, text: $0.text)
        }
        // The VIN as the car reported it in this session too, in case the stored one differs.
        var traffic = VINRedaction.sanitize(raw, vin: vin)
        if let other = capture.vin, other.uppercased() != vin?.uppercased() {
            traffic = VINRedaction.sanitize(traffic, vin: other)
        }
        // The app's own lines and the system's errors can name the adapter's address; the address of a box on
        // someone's local network, or the id iOS gave a peripheral, is not something the server needs.
        return traffic.map {
            guard $0.dir != "tx", $0.dir != "rx" else { return $0 }
            var l = $0
            l.text = scrub(l.text, capture)
            return l
        }
    }

    private static let addresses = try! NSRegularExpression(
        pattern: "[0-9A-F]{8}-(?:[0-9A-F]{4}-){3}[0-9A-F]{12}|(?:[0-9]{1,3}\\.){3}[0-9]{1,3}", options: [.caseInsensitive])

    private static func scrub(_ text: String, _ capture: ShareCapture) -> String {
        var t = text
        for host in [capture.host, capture.identity["host"]] {
            if let host, !host.isEmpty { t = t.replacingOccurrences(of: host, with: "[host]") }
        }
        return addresses.stringByReplacingMatches(
            in: t, range: NSRange(location: 0, length: (t as NSString).length), withTemplate: "[address]")
    }

    private static func cleanReason(_ capture: ShareCapture) -> String? {
        capture.endReason.map { String(VINRedaction.maskSerial(in: scrub($0, capture), vin: capture.vin).prefix(200)) }
    }

    /// The journal entries as shared. A write of the VIN record itself carries no bytes.
    static func writePayload(_ entries: [WriteJournal.Entry], vin: String?, otherVIN: String?) -> [SharePayload.Write] {
        func clean(_ hex: String, _ did: String) -> String {
            if did.uppercased().hasSuffix("F190") { return VINRedaction.redacted }
            return VINRedaction.maskSerial(in: VINRedaction.maskSerial(in: hex, vin: vin), vin: otherVIN)
        }
        return entries.sorted { $0.date < $1.date }.map {
            SharePayload.Write(
                id: $0.id.uuidString.lowercased(), createdAt: SharePayload.iso($0.date), module: $0.req,
                replyFrom: $0.resp, name: $0.module, did: $0.did, oldHex: clean($0.oldHex, $0.did),
                newHex: clean($0.newHex, $0.did),
                state: $0.outcome?.rawValue ?? ($0.verified.map { $0 ? "verified" : "unverified" } ?? "pending"),
                undoOf: $0.undoOf?.uuidString.lowercased())
        }
    }

    private static func strings(_ json: String?) -> [String] {
        (json?.data(using: .utf8)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    /// Maps the VAG module-scan results into the shared `modules` array. Pure — no I/O — so it is tested on
    /// its own against a fixture scan result.
    ///
    /// The whole VIN never travels here: a module's F190 *is* the VIN (`VAGModuleResult.vin`) and it is
    /// dropped, not copied — it goes only in `vehicle.vin`, where the server hashes and drops it. The serial
    /// is masked out of every text field (coding, system name, part/software/hardware numbers), the same
    /// serial already stripped from the raw scan traffic. Capped to the contract's limits: 200 modules,
    /// 2000 DTCs each, 4 KiB of coding text.
    ///
    /// The returned value's presence is the signal that a scan was run: nil (so the key is omitted) only
    /// when `scanRan` is false, and an empty array — not nil — when a scan ran but no module answered.
    static func modulePayload(_ results: [VAGModuleResult], scanRan: Bool, vin: String?,
                              otherVIN: String?) -> [SharePayload.Module]? {
        guard scanRan else { return nil }
        func maskText(_ s: String?) -> String? {
            guard var t = s else { return nil }
            t = VINRedaction.maskSerial(in: t, vin: vin)
            if let other = otherVIN, other.uppercased() != vin?.uppercased() {
                t = VINRedaction.maskSerial(in: t, vin: other)
            }
            return t
        }
        return results.prefix(moduleLimit).map { m -> SharePayload.Module in
            let coding: String?
            let codingLocked: Bool
            switch m.coding {
            case .bytes(let bytes):
                coding = maskText(bytes).map { String($0.prefix(codingLimit)) }
                codingLocked = false
            case .locked:
                coding = nil
                codingLocked = true
            case .unsupported:
                coding = nil
                codingLocked = false
            }
            let dtcs = m.faults.prefix(moduleDTCLimit).map { f -> SharePayload.ModuleDTC in
                let env = m.environments[f.raw].map {
                    SharePayload.ModuleDTC.Environment(priority: $0.priority, occurrences: $0.occurrences,
                                                       aging: $0.aging, mileageKm: $0.mileageKm, date: $0.date)
                }
                let snap = m.snapshots[f.raw].map {
                    SharePayload.ModuleDTC.Snapshot(
                        record: $0.record, identifiers: $0.identifiers, firstDID: $0.firstDID,
                        raw: String(UDSIdent.hex($0.raw, separator: " ").prefix(SharePayload.ModuleDTC.Snapshot.maxChars)))
                }
                return SharePayload.ModuleDTC(
                    code: f.code, raw: f.raw,
                    statusByte: Int(f.status.raw), status: moduleStatus(f.status),
                    warningLamp: f.status.warningIndicator, environment: env, snapshot: snap)
            }
            var out = SharePayload.Module(
                req: m.req, resp: m.resp, vagAddress: m.vagAddress, name: m.friendlyName,
                systemName: maskText(m.systemName), partNumber: maskText(m.partNumber),
                software: maskText(m.software), hardware: maskText(m.hardware),
                coding: coding, codingLocked: codingLocked, dtcs: dtcs)
            out.vinStored = m.vinStored
            if let mv = m.vin, let car = vin { out.vinMatches = mv.uppercased() == car.uppercased() }
            out.dtcMask = m.dtcMask
            out.dtcRecords = m.dtcRecords
            out.supplier = m.supplier
            out.serial = maskText(m.serial)
            if let b = m.bmw {
                out.bmwAddress = String(format: "%02X", b.address)
                out.serial = maskText(b.value(.serial))
                out.supplier = b.value(.supplier)
                out.manufactured = b.value(.manufactured)
                out.session = b.value(.session)
            }
            return out
        }
    }

    /// The contract's short status summary beside each module DTC: a stable English token, not a localized
    /// string. The raw ISO 14229 byte travels alongside it as `status_byte`.
    private static func moduleStatus(_ s: DTCStatus) -> String {
        if s.isActive { return "active" }
        if s.confirmed { return "confirmed" }
        if s.pending { return "pending" }
        return "recorded"
    }

    /// A Wi-Fi adapter on this very device is the fake one a developer runs; no car sits behind it.
    static func isLoopback(_ host: String?) -> Bool {
        guard let h = host?.lowercased() else { return false }
        return h == "localhost" || h.hasPrefix("127.") || h == "::1"
    }

    /// The value half of "<header> <value>" entries, in order and without repeats; the single headline
    /// value when the per-ECU list is empty (an older capture).
    static func allValues(_ entries: [String], fallback: String?) -> [String] {
        var out: [String] = []
        for e in entries {
            let v = e.split(separator: " ", maxSplits: 1).last.map(String.init) ?? e
            if !v.isEmpty, !out.contains(v) { out.append(v) }
        }
        return out.isEmpty ? [fallback].compactMap(nonEmpty) : out
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return s
    }
}
