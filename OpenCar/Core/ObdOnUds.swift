import Foundation

/// OBD on UDS (SAE J1979-2, WWH-OBD): the classic services 01-0A carried by UDS services 22 and 19.
///
/// A car that speaks this dialect does not answer `01 00` at all, so a reader that knows only the classic
/// services sees an empty vehicle. The mapping is in the data package (`pids/j1979_2_dids.json`); what is
/// compiled in here is held against that file by a test. This app reads through it and nothing else:
///
/// - `01 pp`  → `22 F4 pp`, answer `62 F4 pp <data>`; `<data>` decodes exactly like the classic PID.
/// - `09 ii`  → `22 F8 ii`, answer `62 F8 ii <data>` (no item-count byte).
/// - `03`     → `19 42 33 08 1E` (confirmed), `07` → `19 42 33 04 1E` (pending), `0A` → `19 55 33`.
///
/// The answers are turned back into the classic shape so every decoder above the adapter stays the one
/// that is already tested. Not mapped, and answered as "no data": freeze frames (`19 04` needs the DTC and
/// a record parser), Mode 06 (payload equality with the classic service is unverified in the package) and
/// clearing (`14 FF FF 33` is a write and is not sent by a translation layer).
enum ObdOnUds {
    static let readDID: UInt8 = 0x22
    static let readDTC: UInt8 = 0x19
    /// DID = base + classic identifier.
    static let pidBase: UInt16 = 0xF400
    static let infoBase: UInt16 = 0xF800
    /// Functional group identifier of the emissions system.
    static let emissionsGroup: UInt8 = 0x33
    /// Severity mask: every class.
    static let allSeverities: UInt8 = 0x1E
    static let confirmedBit: UInt8 = 0x08
    static let pendingBit: UInt8 = 0x04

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

    /// The records of `59 55 33 <statusAvail> <format> {DTC(3) status}*`. Four-byte records; when the
    /// length only fits five-byte records (severity first, as one implementation parses them) those.
    static func permanentDTCs(_ payload: [UInt8]) -> [DTC]? {
        guard payload.count >= 5, payload[0] == 0x59, payload[1] == 0x55 else { return nil }
        let body = Array(payload.dropFirst(5))
        if body.count % 4 != 0, body.count % 5 == 0 {
            return stride(from: 0, to: body.count, by: 5).map {
                DTC(bytes: Array(body[($0 + 1)...($0 + 3)]), status: body[$0 + 4], severity: body[$0])
            }
        }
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
