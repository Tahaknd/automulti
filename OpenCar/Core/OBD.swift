/// SAE J1979 (OBD-II) request builders and response decoders. Read-only services only.
/// Port of opencar/core/protocols/obd.ts and dtc.ts.
import Foundation

enum ObdError: LocalizedError {
    case negative(service: UInt8, nrc: UInt8)
    case unexpected(String)

    var errorDescription: String? {
        switch self {
        case .negative(let s, let c):
            return "negative response to service 0x\(Bytes.hx(Int(s))): NRC 0x\(Bytes.hx(Int(c))) (\(OBD.nrcText(c)))"
        case .unexpected(let m):
            return m
        }
    }
}

enum DTCKind: String, CaseIterable, Identifiable {
    case stored, pending, permanent
    var id: String { rawValue }
    var mode: UInt8 {
        switch self {
        case .stored: return 0x03
        case .pending: return 0x07
        case .permanent: return 0x0a
        }
    }
    var title: String {
        switch self {
        case .stored: return "Stored"
        case .pending: return "Pending"
        case .permanent: return "Permanent"
        }
    }
}

enum OBD {
    // MARK: - J2012 diagnostic trouble codes

    private static let letters: [Character] = ["P", "C", "B", "U"]

    /// Renders two DTC bytes as e.g. `P0301`. Bits 7-6 of the first byte select the system letter.
    static func j2012Code(_ hi: UInt8, _ lo: UInt8) -> String {
        let letter = letters[Int((hi >> 6) & 0x03)]
        let d1 = (hi >> 4) & 0x03
        let d2 = String(format: "%X", hi & 0x0f)
        return "\(letter)\(d1)\(d2)" + String(format: "%02X", lo)
    }

    /// Inverse of `j2012Code`, used by the loopback simulator and the tests.
    static func j2012Bytes(_ code: String) -> (UInt8, UInt8)? {
        guard code.count == 5, let first = code.first, let idx = letters.firstIndex(of: first),
              let d1 = Int(String(Array(code)[1]), radix: 10),
              let d2 = Int(String(Array(code)[2]), radix: 16),
              let lo = Int(code.suffix(2), radix: 16)
        else { return nil }
        return (UInt8((idx << 6) | (d1 << 4) | d2), UInt8(lo))
    }

    // MARK: - Response validation

    static func check(_ payload: [UInt8], _ service: UInt8) throws {
        if payload.count >= 3, payload[0] == 0x7f, payload[1] == service {
            throw ObdError.negative(service: service, nrc: payload[2])
        }
        guard let first = payload.first, first == service + 0x40 else {
            throw ObdError.unexpected(
                "unexpected response \(Bytes.hex(payload).lowercased()) to service 0x\(Bytes.hx(Int(service)))")
        }
    }

    /// The name of a negative response code, from the data package's `uds/nrc.json` (70 codes, English and
    /// Turkish). The six names below are what this app knew before the package and remain the answer when
    /// the package cannot be read.
    static func nrcText(_ nrc: UInt8) -> String {
        if let entry = DataPackage.bundled.nrc(nrc) { return AppLanguage.pick(entry.name, entry.nameTR) }
        switch nrc {
        case 0x11: return "service not supported"
        case 0x12: return "sub-function not supported"
        case 0x22: return "conditions not correct"
        case 0x31: return "request out of range"
        case 0x33: return "security access denied"
        case 0x78: return "response pending"
        default: return "see ISO 14229 NRC table"
        }
    }

    /// `NRC 33 (Security access denied)`: the code first, because that is what gets looked up, then its name.
    static func nrcLabel(_ nrc: UInt8) -> String {
        guard let entry = DataPackage.bundled.nrc(nrc) else { return String(format: "NRC %02X", Int(nrc)) }
        return String(format: "NRC %02X", Int(nrc)) + " (\(AppLanguage.pick(entry.name, entry.nameTR)))"
    }

    /// Strips the `41 <pid>` header from a Mode 01 response.
    static func pidData(_ payload: [UInt8], pid: UInt8) throws -> [UInt8] {
        try check(payload, 0x01)
        guard payload.count >= 3, payload[1] == pid else {
            throw ObdError.unexpected(
                "response \(Bytes.hex(payload).lowercased()) does not answer PID 0x\(Bytes.hx(Int(pid)))")
        }
        return Array(payload.dropFirst(2))
    }

    /// Decodes a 4-byte support bitmap (PID 0x00, 0x20, ...). Bit 31 = base+1.
    static func supportedPids(_ data: [UInt8], base: UInt8) throws -> Set<UInt8> {
        guard data.count >= 4 else { throw ObdError.unexpected("support bitmap must be 4 bytes") }
        var out = Set<UInt8>()
        for i in 0..<32 {
            let byte = data[i >> 3]
            if byte & (1 << (7 - UInt8(i & 7))) != 0 {
                let pid = Int(base) + i + 1
                if pid <= 0xff { out.insert(UInt8(pid)) }
            }
        }
        return out
    }

    /// Decodes a Mode 06 MID support bitmap (`46 <base> AA BB CC DD`).
    static func monitorBitmap(_ payload: [UInt8], base: UInt8) throws -> Set<UInt8> {
        try check(payload, 0x06)
        guard payload.count >= 6, payload[1] == base else {
            throw ObdError.unexpected(
                "response \(Bytes.hex(payload).lowercased()) is not the MID 0x\(Bytes.hx(Int(base))) bitmap")
        }
        return try supportedPids(Array(payload[2..<6]), base: base)
    }

    /// Decodes a CAN Mode 06 response: `46 MID` then 9-byte records
    /// `TID UASID value(2) min(2) max(2)` repeated. Returns TID -> (uasid, value, min, max).
    static func monitorTests(_ payload: [UInt8], mid: UInt8) throws -> [UInt8: (UInt8, Int, Int, Int)] {
        try check(payload, 0x06)
        var out: [UInt8: (UInt8, Int, Int, Int)] = [:]
        var i = 1
        while i + 9 <= payload.count {
            guard payload[i] == mid else {
                throw ObdError.unexpected(
                    "Mode 06 record for MID 0x\(Bytes.hx(Int(payload[i]))), expected 0x\(Bytes.hx(Int(mid)))")
            }
            out[payload[i + 1]] = (
                payload[i + 2],
                Bytes.uint(payload, i + 3, 2),
                Bytes.uint(payload, i + 5, 2),
                Bytes.uint(payload, i + 7, 2)
            )
            i += 9
        }
        return out
    }

    /// Decodes Mode 03/07/0A. On CAN (ISO 15765-4) the first data byte is the DTC count.
    static func dtcs(_ payload: [UInt8], kind: DTCKind, can: Bool = true) throws -> [String] {
        try check(payload, kind.mode)
        var data = Array(payload.dropFirst())
        if can, let count = data.first {
            data = Array(data.dropFirst().prefix(Int(count) * 2))
        }
        var out: [String] = []
        var i = 0
        while i + 1 < data.count {
            let hi = data[i], lo = data[i + 1]
            if !(hi == 0 && lo == 0) { out.append(j2012Code(hi, lo)) }  // 0000 is padding
            i += 2
        }
        return out
    }

    /// Decodes a Mode 09 text item (VIN = 0x02, CALID = 0x04, ECU name = 0x0A).
    static func vehicleInfoText(_ payload: [UInt8], infoType: UInt8) throws -> String {
        try check(payload, 0x09)
        guard payload.count >= 3, payload[1] == infoType else {
            throw ObdError.unexpected(
                "response \(Bytes.hex(payload).lowercased()) does not answer Mode 09 type 0x\(Bytes.hx(Int(infoType)))")
        }
        // Byte 2 is the item count, which we skip.
        var out = ""
        for b in payload.dropFirst(3) where b >= 0x20 && b < 0x7f {
            out.append(Character(UnicodeScalar(b)))
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// Mode 09 0x04, CALID: `49 04 <count>` then 16 bytes per calibration ID, ASCII padded with zeros.
    /// One ECU may run several calibrations; each is returned on its own.
    static func calibrationIDs(_ payload: [UInt8]) throws -> [String] {
        try check(payload, 0x09)
        guard payload.count >= 3, payload[1] == 0x04 else {
            throw ObdError.unexpected("response \(Bytes.hex(payload).lowercased()) does not answer Mode 09 type 0x04")
        }
        let body = Array(payload.dropFirst(3))
        return stride(from: 0, to: body.count, by: 16).compactMap { i in
            let chunk = body[i..<min(i + 16, body.count)]
            let text = String(chunk.filter { $0 >= 0x20 && $0 < 0x7f }.map { Character(UnicodeScalar($0)) })
                .trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : text
        }
    }

    /// Mode 09 0x06, CVN: `49 06 <count>` then 4 *binary* bytes per calibration verification number — a
    /// checksum, shown as eight hex digits. (Read as text it came out as "@": three of its four bytes are not
    /// printable.)
    static func cvns(_ payload: [UInt8]) throws -> [String] {
        try check(payload, 0x09)
        guard payload.count >= 3, payload[1] == 0x06 else {
            throw ObdError.unexpected("response \(Bytes.hex(payload).lowercased()) does not answer Mode 09 type 0x06")
        }
        let body = Array(payload.dropFirst(3))
        return stride(from: 0, to: body.count - 3, by: 4).map { Bytes.hex(Array(body[$0..<$0 + 4])) }
    }

    /// Mode 09 0x00: the info types an ECU supports, from `49 00 <4 bitmap bytes>` (a legacy ECU puts a
    /// message count before them: `49 00 01 <4 bytes>`). Bit 1 of the first byte is info type 01.
    static func supportedInfoTypes(_ payload: [UInt8], base: UInt8 = 0x00) throws -> Set<UInt8> {
        try check(payload, 0x09)
        guard payload.count >= 6, payload[1] == base else {
            throw ObdError.unexpected("response \(Bytes.hex(payload).lowercased()) does not answer Mode 09 type 0x\(Bytes.hx(Int(base)))")
        }
        return Set(DataDecode.supportedBitmap(Array(payload.suffix(4)), base: Int(base)).compactMap { UInt8(exactly: $0) })
    }

    /// One in-use performance tracking counter (Mode 09 0x08 / 0x0B), named as SAE J1979 names it.
    struct InUseCounter: Equatable {
        let ecu: String
        let name: String
        let value: Int
    }

    /// Mode 09 0x08 (spark ignition) or 0x0B (compression ignition): `49 <type> <count>` then two-byte
    /// counters in the order `names` gives (the data package's `counter_names`). Counters past the list
    /// are named by position, never dropped.
    static func inUseCounters(_ payload: [UInt8], infoType: UInt8, names: [String], ecu: String) throws -> [InUseCounter] {
        try check(payload, 0x09)
        guard payload.count >= 3, payload[1] == infoType else {
            throw ObdError.unexpected("response \(Bytes.hex(payload).lowercased()) does not answer Mode 09 type 0x\(Bytes.hx(Int(infoType)))")
        }
        let body = Array(payload.dropFirst(3))
        return stride(from: 0, to: body.count - 1, by: 2).enumerated().map { n, i in
            InUseCounter(ecu: ecu, name: n < names.count ? names[n] : "COUNTER\(n + 1)", value: Int(body[i]) << 8 | Int(body[i + 1]))
        }
    }

    /// One read `record` InfoType of one ECU (SAE J1979-DA Annex G): each item's fields as text lines.
    struct InfoRecord: Equatable {
        let ecu: String
        let infoType: UInt8
        let name: String
        /// One line per field, "name: value unit"; items of a multi-item record follow one another.
        let lines: [String]
    }

    /// Mode 09 `record` InfoTypes (`49 <type> <count> <data>`, or the OBDonUDS answer in that shape),
    /// decoded with the package's fields. Nil when the answer is not for `def`.
    static func infoRecord(_ payload: [UInt8], def: InfoTypeDef, ecu: String) throws -> InfoRecord? {
        try check(payload, 0x09)
        guard payload.count >= 3, payload[1] == def.id, def.format == "record", !def.fields.isEmpty else { return nil }
        let items = try DataDecode.infoTypeRecords(def.fields, itemBytes: def.itemBytes, Array(payload.dropFirst(3)))
        let names = Dictionary(def.fields.map { ($0.key, AppLanguage.pick($0.name, $0.nameTR)) }, uniquingKeysWith: { a, _ in a })
        let lines = items.flatMap { values in
            values.map { v -> String in
                let shown = v.label ?? v.text ?? v.number.map { n in
                    n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(format: "%.4g", n)
                } ?? "–"
                let unit = v.label == nil && v.text == nil ? (v.unit.map { " \($0)" } ?? "") : ""
                return "\(names[v.key] ?? v.key): \(shown)\(unit)"
            }
        }
        guard !lines.isEmpty else { return nil }
        return InfoRecord(ecu: ecu, infoType: def.id, name: AppLanguage.pick(def.name, def.nameTR), lines: lines)
    }

    /// ISO 3779 shape check: 17 characters, no I/O/Q. The check digit is not mandatory outside North America.
    static func isPlausibleVin(_ vin: String) -> Bool {
        vin.count == 17
            && vin.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
            && !vin.contains(where: { "IOQ".contains($0) })
    }
}
