import Foundation

/// OBD on UDS (SAE J1979-2, WWH-OBD): the classic services 01-0A carried by UDS services 22 and 19.
///
/// A car that speaks this dialect does not answer `01 00` at all, so a reader that knows only the classic
/// services sees an empty vehicle. The mapping is in the data package (`pids/j1979_2_dids.json`); what is
/// compiled in here is held against that file by a test. This app reads through it and nothing else:
///
/// - `01 pp`  → `22 F4 pp`, answer `62 F4 pp <data>`; `<data>` decodes exactly like the classic PID.
/// - `09 ii`  → `22 F8 ii`, answer `62 F8 ii <data>` (no item-count byte).
/// - `03`     → `19 42 33 08 02` (confirmed), `07` → `19 42 33 04 02` (pending), `0A` → `19 55 33`.
///
/// - `06 mm`  → `22 F6 mm`, answer `62 F6 mm {TID UASID value min max}*`, turned into classic records.
///
/// The answers are turned back into the classic shape so every decoder above the adapter stays the one
/// that is already tested. Not translated here, because they have no classic shape or are not reads:
/// freeze frames (`19 04 <DTC> <record>`, read by `FreezeFrame.readUDS`), I/M readiness `F501`
/// (`MonitorStatus(f501:)`), and the clear `14 FF FF 33` (sent by `Elm327Adapter.clearEmissionCodes`
/// behind the same confirmation and speed check as Mode 04). Still open, so still refused: Mode 05
/// (no UDS equivalent), Mode 08 (`31 01 E0xx`, a routine that changes the vehicle's state).
enum ObdOnUds {
    static let readDID: UInt8 = 0x22
    static let readDTC: UInt8 = 0x19
    /// DID = base + classic identifier.
    static let pidBase: UInt16 = 0xF400
    static let infoBase: UInt16 = 0xF800
    /// Functional group identifier of the emissions system.
    static let emissionsGroup: UInt8 = 0x33
    /// Severity mask of `19 42`: class 1 (0x02), as SAE J1979-2 sends it (the package's mapping).
    static let allSeverities: UInt8 = 0x02
    static let confirmedBit: UInt8 = 0x08
    static let pendingBit: UInt8 = 0x04

    static let testResultBase: UInt16 = 0xF600
    /// I/M readiness of J1979-2 (SAE J1979-DA Annex B): MIL, DTC count and 24 monitors.
    static let readinessDID: UInt16 = 0xF501
    /// The OBD requirement the ECU is certified to (PID 1C on UDS): read per responder after detection.
    static let requirementDID: UInt16 = 0xF41C
    /// The emission clear, `14 FF FF 33`: group FFFF33 only touches emission DTCs (J1979-2 7.4).
    static let clear: [UInt8] = [0x14, 0xFF, 0xFF, 0x33]
    /// Freeze-frame records: 00 the first, F0 the latest (J1979-2 7.2).
    static let snapshotRecords: [UInt8] = [0x00, 0xF0]
    /// DIDs one physical `22` may carry (J1979-2 6.3.1.1); a functional one fits three.
    static let maxDIDsPhysical = 6

    /// PID 1C values of a ZEVonUDS ECU (SAE J1979-DA): heavy-duty ZEV, light-duty ZEV (CARB ACC II),
    /// heavy-duty ZEV (CARB ZEP). Held to the package's labels by a test.
    static let zevRequirements: Set<UInt8> = [27, 51, 56]

    /// The only requests J1979-2 / -3 allow functionally (F810, F802, F401 and the clear); everything
    /// else goes to each ECU on its physical id.
    static func isFunctional(_ wire: [UInt8]) -> Bool {
        [[0x22, 0xF8, 0x10], [0x22, 0xF8, 0x02], [0x22, 0xF4, 0x01], clear].contains(wire)
    }

    /// The physical request id of an OBD responder (ISO 15765-4): 11-bit reply − 8 (7E8 → 7E0), 29-bit
    /// 18DAF1xx → 18DAxxF1. Nil for anything else.
    static func requestID(forReply reply: String) -> String? {
        let id = reply.uppercased()
        if id.count == 3, let v = Int(id, radix: 16), (0x7E8...0x7EF).contains(v) { return String(format: "%03X", v - 8) }
        if id.count == 8, id.hasPrefix("18DAF1"), let ecu = UInt8(id.suffix(2), radix: 16), ecu != 0xF1 {
            return String(format: "18DA%02XF1", ecu)
        }
        return nil
    }

    /// A multi-DID request (`22 DID DID …`) refused as a whole is asked again one DID at a time, whatever the reason but
    /// busy: 13 (wrong length: this ECU takes fewer DIDs per request), 14 (the answer would be too long),
    /// 31 (out of range: by ISO 14229-1 when none of the DIDs is supported, on some ECUs already when one
    /// is not), 22 (conditions not correct for one of them). One DID's trouble must not cost the others
    /// their answers; asked alone, each DID gets its own.
    ///
    /// The one refusal that says "this ECU does not have that DID": request out of range (ISO 14229-1,
    /// service 22). Every other NRC is about the moment — conditions not correct (22) with the engine off,
    /// a general reject, a session — and says nothing about whether the DID exists.
    static let absentNRCs: Set<UInt8> = [0x31]
    /// Busy / still pending: the ECU is there, the answer is not. Not "unsupported".
    static let busyNRCs: Set<UInt8> = [0x21, 0x78]

    /// The requests for `dids`: value DIDs of known length (F4xx, F5xx, F7xx) in groups of up to `size`,
    /// in the order given; anything else (support bitmaps, F6xx, F8xx, unknown length) alone
    /// (J1979-2 6.3.1.1 and its one-MID / one-InfoType rule).
    static func batches(_ dids: [UInt16], lengths: [UInt16: Int], size: Int = maxDIDsPhysical) -> [[UInt16]] {
        func grouped(_ did: UInt16) -> Bool {
            lengths[did] != nil && [0xF4, 0xF5, 0xF7].contains(Int(did >> 8)) && did & 0x1F != 0
        }
        let group = dids.filter(grouped)
        let per = max(1, size)
        return stride(from: 0, to: group.count, by: per).map { Array(group[$0..<min($0 + per, group.count)]) }
            + dids.filter { !grouped($0) }.map { [$0] }
    }

    /// `22 DID DID …`: several DIDs in one physical request.
    static func readRequest(_ dids: [UInt16]) -> [UInt8] {
        [readDID] + dids.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    }

    /// `19 04 <DTC> <record>` for one DTC's snapshot record.
    static func snapshotRequest(_ dtc: [UInt8], record: UInt8) -> [UInt8] {
        [readDTC, 0x04] + dtc.prefix(3) + [record]
    }

    /// `19 42 33 0C 02`: confirmed and pending emission DTCs with their three bytes, for freeze frames.
    static let storedRequest: [UInt8] = [readDTC, 0x42, emissionsGroup, confirmedBit | pendingBit, allSeverities]

    /// What to send to find out whether a vehicle speaks this dialect, in order. All three are reads of a
    /// data identifier; the first is the package's detection step, the others its stated fallbacks.
    static let probes: [[UInt8]] = [[0x22, 0xF8, 0x10], [0x22, 0xF4, 0x00], [0x22, 0xF8, 0x00]]

    /// True for a positive answer to one of the probes.
    static func confirms(_ payload: [UInt8], probe: [UInt8]) -> Bool {
        payload.count >= 3 && payload[0] == 0x62 && payload[1] == probe[1] && payload[2] == probe[2]
    }

    /// The UDS request that stands for a classic one; nil when this app has no mapping for it.
    static func request(_ classic: [UInt8]) -> [UInt8]? {
        guard let service = classic.first else { return nil }
        switch service {
        case 0x01 where classic.count == 2:
            return [readDID, UInt8(pidBase >> 8), classic[1]]
        case 0x09 where classic.count == 2:
            return [readDID, UInt8(infoBase >> 8), classic[1]]
        case 0x06 where classic.count == 2:
            return [readDID, UInt8(testResultBase >> 8), classic[1]]
        case 0x03 where classic.count == 1:
            return [readDTC, 0x42, emissionsGroup, confirmedBit, allSeverities]
        case 0x07 where classic.count == 1:
            return [readDTC, 0x42, emissionsGroup, pendingBit, allSeverities]
        case 0x0A where classic.count == 1:
            return [readDTC, 0x55, emissionsGroup]
        default:
            return nil
        }
    }

    struct DTC: Equatable {
        /// Two J2012 bytes and the failure type byte.
        let bytes: [UInt8]
        let status: UInt8
        let severity: UInt8?

        var code: String { OBD.j2012Code(bytes[0], bytes[1]) }
        /// `P203D-00`: the code with its failure type.
        var fullCode: String { "\(code)-\(Bytes.hx(Int(bytes[2])))" }
    }

    /// The records of `59 42 33 <statusAvail> <severityAvail> <format> {severity DTC(3) status}*`.
    static func dtcsByStatus(_ payload: [UInt8]) -> [DTC]? {
        guard payload.count >= 6, payload[0] == 0x59, payload[1] == 0x42 else { return nil }
        let body = Array(payload.dropFirst(6))
        return stride(from: 0, to: body.count - body.count % 5, by: 5).map {
            DTC(bytes: Array(body[($0 + 1)...($0 + 3)]), status: body[$0 + 4], severity: body[$0])
        }
    }

    /// The records of `59 55 33 <statusAvail> <format> {DTC(3) status}*`: four-byte records (SAE J1979-2).
    static func permanentDTCs(_ payload: [UInt8]) -> [DTC]? {
        guard payload.count >= 5, payload[0] == 0x59, payload[1] == 0x55 else { return nil }
        let body = Array(payload.dropFirst(5))
        return stride(from: 0, to: body.count - body.count % 4, by: 4).map {
            DTC(bytes: Array(body[$0...($0 + 2)]), status: body[$0 + 3], severity: nil)
        }
    }

    /// The fault records an answer carries for a classic request, already filtered by status. The order of
    /// the two masks in `19 42` is an open question in the sources, and an ECU that reads them the other
    /// way round over-reports: so the status byte of every record is checked here, whatever was asked.
    static func dtcs(_ payload: [UInt8], forClassic service: UInt8) -> [DTC]? {
        switch service {
        case 0x03: return dtcsByStatus(payload)?.filter { $0.status & confirmedBit != 0 }
        case 0x07: return dtcsByStatus(payload)?.filter { $0.status & pendingBit != 0 }
        case 0x0A: return permanentDTCs(payload)
        default: return nil
        }
    }

    /// A UDS answer in the shape of the classic answer to `classic`, or nil when it is not an answer to it.
    static func classicResponse(_ payload: [UInt8], for classic: [UInt8]) -> [UInt8]? {
        guard let service = classic.first, let sent = request(classic), let first = payload.first else { return nil }
        // A refusal keeps its reason and names the classic service, so `OBD.check` reads it as one.
        if first == 0x7F {
            guard payload.count >= 3, payload[1] == sent[0] else { return nil }
            return [0x7F, service, payload[2]]
        }
        switch service {
        case 0x01:
            guard payload.count >= 3, first == 0x62, payload[1] == sent[1], payload[2] == sent[2] else { return nil }
            return [0x41, classic[1]] + payload.dropFirst(3)
        case 0x09:
            guard payload.count >= 3, first == 0x62, payload[1] == sent[1], payload[2] == sent[2] else { return nil }
            let data = Array(payload.dropFirst(3))
            // The support bitmaps carry no item count in the classic answer either.
            if Discovery.bases.contains(classic[1]) { return [0x49, classic[1]] + data }
            let count: Int
            switch classic[1] {
            case 0x04: count = max(1, data.count / 16)
            case 0x06: count = max(1, data.count / 4)
            default: count = 1
            }
            return [0x49, classic[1], UInt8(min(count, 255))] + data
        case 0x06:
            guard payload.count >= 3, first == 0x62, payload[1] == sent[1], payload[2] == sent[2] else { return nil }
            // The support bitmaps (F600, F620 …) are four bytes as in the classic answer.
            if Discovery.bases.contains(classic[1]) { return [0x46, classic[1]] + payload.dropFirst(3) }
            // `62 F6 mm {TID UASID v v min min max max}*` → classic CAN records `MID TID UASID …`, one per test.
            guard let results = try? DataDecode.udsTestResults(payload) else { return nil }
            return [0x46] + results.tests.flatMap { t -> [UInt8] in
                func w(_ v: Int) -> [UInt8] { let u = UInt16(truncatingIfNeeded: v); return [UInt8(u >> 8), UInt8(u & 0xFF)] }
                return [results.mid, t.tid, t.uasid] + w(t.value) + w(t.min) + w(t.max)
            }
        case 0x03, 0x07, 0x0A:
            guard let records = dtcs(payload, forClassic: service) else { return nil }
            // The classic answer holds two-byte codes: the failure type is dropped and a code reported
            // with several failure types appears once.
            var seen = Set<[UInt8]>()
            let codes = records.map { Array($0.bytes.prefix(2)) }.filter { $0 != [0, 0] && seen.insert($0).inserted }.prefix(255)
            return [service + 0x40, UInt8(codes.count)] + codes.flatMap { $0 }
        default:
            return nil
        }
    }
}

/// Live data of a ZEVonUDS vehicle (SAE J1979-3): the package's ZEV DIDs (`pids/j1979_3_zev.json`) that
/// have their own fields — battery, charging, motor, energy. DIDs that only point at a classic PID (F40D
/// speed …) are already read by the classic poll through the F4xx mapping, and InfoType DIDs are not live.
enum ZEVLive {
    struct Item: Equatable {
        let key: String
        let name: String
        let value: Double
        let unit: String
        let label: String?
    }

    /// Seconds between reads of a tier; nil = read once (`static`).
    static func interval(_ tier: String?) -> TimeInterval? {
        switch tier {
        case "fast": return 1
        case "medium": return 5
        case "slow": return Signals.packFloor
        default: return nil
        }
    }

    /// The DIDs to poll: F4xx, announced by the vehicle (`supported` = PID numbers from the F4 bitmaps),
    /// with fields of their own, and not already a classic signal (`classicPids`).
    static func plan(supported: Set<UInt8>, classicPids: Set<UInt8>, package: DataPackage = .bundled) -> [UdsDIDDef] {
        (package.zevOnUds?.dids.items ?? []).filter { d in
            d.id >> 8 == 0xF4 && d.decoder == nil && d.pid == nil && d.infotype == nil && !d.fields.isEmpty
                && supported.contains(UInt8(d.id & 0xFF)) && !classicPids.contains(UInt8(d.id & 0xFF))
        }
    }

    /// Reading key of a ZEV field: kept apart from the classic keys.
    static func key(_ field: String) -> String { "zev.\(field)" }

    /// The values of one answer. Support masks (`*_supported`) are not values and are left out; a field the
    /// mask says is absent is left out by its own `valid_if`, as in Mode 01.
    static func items(_ def: UdsDIDDef, _ data: [UInt8]) -> [Item] {
        let fields = Dictionary(def.fields.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        return ((try? DataDecode.decodeFields(def.fields, data)) ?? []).compactMap { v in
            guard !v.key.hasSuffix("_supported"), let number = v.number, let f = fields[v.key] else { return nil }
            return Item(key: key(v.key), name: AppLanguage.pick(f.name, f.nameTR), value: number,
                        unit: f.unit ?? "", label: v.label)
        }
    }
}
