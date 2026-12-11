import Foundation

/// Turns data-package definitions plus response bytes into values.
///
/// A port of `obd-data/tools/obd_decode.py`, the reference decoder the desktop engine vendors unchanged.
/// The two must give the same answer for the same bytes, which the golden vectors in
/// `OpenCarTests/Fixtures/obd-vectors` hold them to. Pure functions: nothing here reads the package or the
/// bundle, the definitions are passed in.
enum DataDecode {
    // MARK: - Fields

    /// One decoded field. A number for a scaled value (with `label` for an enumeration, `flags` for a bit
    /// set), `text` for a text field.
    struct Value: Equatable {
        let key: String
        let number: Double?
        let text: String?
        let unit: String?
        /// The enumeration label for this value. Nil when the field is not an enumeration or the package
        /// has no label for the value.
        let label: String?
        /// Keys of the flags that are set. Nil when the field is not a bit set.
        let flags: [String]?
        /// The same flags by name, in the app's language, for display.
        var flagNames: [String]? = nil
    }

    private static let cacheLock = NSLock()
    private static var parsed: [String: Formula] = [:]

    /// A parsed formula, parsed once. The poll loop evaluates the same few dozen texts for hours.
    static func formula(_ text: String) throws -> Formula {
        cacheLock.lock()
        if let hit = parsed[text] {
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()
        let made = try Formula(text)
        cacheLock.lock()
        parsed[text] = made
        cacheLock.unlock()
        return made
    }

    /// One field of a PID. Nil when the response does not carry it: too short, its support bit clear, or
    /// marked not-used. Absent is not zero, so callers record nothing. Throws only for a formula that
    /// cannot be evaluated at all (a broken definition, a division by zero).
    static func decodeField(_ field: FieldDef, _ data: [UInt8]) throws -> Value? {
        do {
            if let condition = field.validIf, try formula(condition)(data) == 0 { return nil }
            if let kind = field.text {
                // A definition is data: a negative offset or length must not trap, it reads nothing.
                let start = min(max(field.offset, 0), data.count)
                let end = field.length.map { start + min(max($0, 0), data.count - start) } ?? data.count
                let chunk = Array(data[start..<end])
                if chunk.isEmpty { return nil }
                let text: String
                if kind == "hex" {
                    text = Bytes.hex(chunk).uppercased()
                } else {
                    text = String(chunk.filter { $0 >= 0x20 && $0 < 0x7F }.map { Character(UnicodeScalar($0)) })
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    // Bytes that hold no printable character (zeros, FF padding) are "no text", not "".
                    if text.isEmpty { return nil }
                }
                return Value(key: field.key, number: nil, text: text, unit: nil, label: nil, flags: nil)
            }
            guard let text = field.formula else { return nil }
            let value = try formula(text)(data)
            // An enumeration or a bit set is read off a whole number only: 2.5 has no label and no bits
            // (the reference decoder does not truncate it to 2), and a bit set is never negative.
            var whole: Int64?
            if value.isFinite, abs(value) < 9_007_199_254_740_992, value == value.rounded(.towardZero) { whole = Int64(value) }
            var label: String?
            if let whole { label = field.label(String(whole)) }
            var flags: [String]?
            var flagNames: [String]?
            if let defined = field.flags {
                let bits = whole.map { $0 >= 0 ? $0 : 0 } ?? 0
                let set = defined.filter { $0.bit >= 0 && $0.bit < 63 && bits & (Int64(1) << Int64($0.bit)) != 0 }
                flags = set.map(\.key)
                flagNames = set.map { AppLanguage.pick($0.name, $0.nameTR) }
            }
            return Value(key: field.key, number: value, text: nil, unit: field.unit, label: label, flags: flags, flagNames: flagNames)
        } catch Formula.Failure.insufficientData {
            return nil
        }
    }

    /// Every field the response carries, in definition order.
    static func decodeFields(_ entry: PIDDef, _ data: [UInt8]) throws -> [Value] {
        try decodeFields(entry.fields, data)
    }

    /// The same for any list of fields (a brand parameter's).
    static func decodeFields(_ fields: [FieldDef], _ data: [UInt8]) throws -> [Value] {
        try fields.compactMap { try decodeField($0, data) }
    }

    // MARK: - Support bitmaps

    /// The identifiers a support bitmap announces. The most significant bit of the first byte is `base + 1`;
    /// the last bit (`base + 0x20`) says the next bitmap exists. Fewer than four bytes decode what is there.
    static func supportedBitmap(_ data: [UInt8], base: Int) -> [Int] {
        var out: [Int] = []
        for (i, byte) in data.prefix(4).enumerated() {
            // An identifier is one byte: a bitmap at base E0 has no id past FF to announce.
            for bit in 0..<8 where byte & (0x80 >> UInt8(bit)) != 0 && base + i * 8 + bit + 1 <= 0xFF {
                out.append(base + i * 8 + bit + 1)
            }
        }
        return out
    }

    // MARK: - Monitor status (PID 01 / 41)

    struct MonitorReport: Equatable {
        struct Monitor: Equatable {
            let key: String
            /// PID 01: the vehicle has this monitor. PID 41: the monitor is enabled for this drive cycle.
            let available: Bool
            /// Available and finished. Never true for a monitor that is not available.
            let complete: Bool
        }

        let mil: Bool
        let dtcCount: Int
        /// `spark` or `compression`.
        let ignition: String
        /// Every monitor of the ignition type, available or not, without the reserved bit positions.
        let monitors: [Monitor]
    }

    static let continuousMonitors = ["misfire", "fuel_system", "components"]
    static let sparkMonitors = [
        "catalyst", "heated_catalyst", "evap_system", "secondary_air", "gasoline_particulate_filter",
        "oxygen_sensor", "oxygen_sensor_heater", "egr_vvt",
    ]
    static let compressionMonitors = [
        "nmhc_catalyst", "nox_aftertreatment", "reserved_2", "boost_pressure", "reserved_4",
        "exhaust_gas_sensor", "pm_filter", "egr_vvt",
    ]

    /// PID 01 (since codes were cleared) or PID 41 (this drive cycle; byte A is then zero). Byte B carries
    /// the three continuous monitors — available in the low nibble, *incomplete* in the high one — and bit 3
    /// selects which set bytes C (available) and D (incomplete) describe.
    static func monitorStatus(_ data: [UInt8]) throws -> MonitorReport {
        guard data.count >= 4 else { throw Formula.Failure.insufficientData(needed: 4, got: data.count) }
        let a = data[0], b = data[1], c = data[2], d = data[3]
        let compression = b & 0x08 != 0
        var monitors: [MonitorReport.Monitor] = []
        for (i, key) in continuousMonitors.enumerated() {
            let available = b & (1 << UInt8(i)) != 0
            monitors.append(.init(key: key, available: available, complete: available && b & (1 << UInt8(i + 4)) == 0))
        }
        for (i, key) in (compression ? compressionMonitors : sparkMonitors).enumerated() where !key.hasPrefix("reserved") {
            let bit = UInt8(1) << UInt8(i)
            let available = c & bit != 0
            monitors.append(.init(key: key, available: available, complete: available && d & bit == 0))
        }
        return MonitorReport(
            mil: a & 0x80 != 0, dtcCount: Int(a & 0x7F),
            ignition: compression ? "compression" : "spark", monitors: monitors)
    }

    // MARK: - Fault codes

    private static let letters: [Character] = ["P", "C", "B", "U"]

    /// Two DTC bytes as SAE J2012 text: `01 43` → `P0143`.
    static func dtcCode(_ hi: UInt8, _ lo: UInt8) -> String {
        "\(letters[Int(hi >> 6) & 3])\((hi >> 4) & 3)" + String(format: "%X%02X", hi & 0x0F, lo)
    }

    enum DTCOwner: String {
        /// ISO/SAE controlled: the meaning is the same on every make.
        case generic
        /// The meaning depends on the make; a generic list must never be applied.
        case manufacturer
        case reserved
        /// Not a J2012-shaped code.
        case unknown
    }

    /// Who controls a code, from the `ranges` of `dtc/dtc_rules.json`. Codes compare as a letter plus four
    /// hexadecimal digits.
    static func dtcOwner(_ code: String, ranges: [DTCRange]) -> DTCOwner {
        let chars = Array(code.uppercased())
        guard chars.count == 5, letters.contains(chars[0]), "0123".contains(chars[1]),
              chars.allSatisfy(\.isASCII), let value = Int(String(chars[1...]), radix: 16)
        else { return .unknown }
        for range in ranges {
            guard range.first.first == chars[0],
                  let first = Int(range.first.dropFirst(), radix: 16),
                  let last = Int(range.last.dropFirst(), radix: 16)
            else { continue }
            if first <= value && value <= last { return DTCOwner(rawValue: range.owner) ?? .unknown }
        }
        return .unknown
    }

    // MARK: - Mode 06

    /// Scales a Mode 06 test value or limit with its Unit-and-Scaling entry. `raw` is the unsigned 16-bit word.
    static func mode06Value(_ raw: Int, unit: Mode06Unit) -> Double {
        let value = unit.signed && raw & 0x8000 != 0 ? raw - 0x10000 : raw
        return Double(value) * unit.scale + unit.offset
    }

    // MARK: - Negative responses

    struct Negative: Equatable {
        let service: UInt8
        let nrc: UInt8
        /// The ISO name from the package; nil for a code it has no entry for.
        let key: String?
        /// wait, retry, retry_later, unsupported, refused, conditions, security or fail.
        let action: String
    }

    /// Reads `7F <SID> <NRC>`. Nil for anything else: a positive response, or a reply too short to be a
    /// negative one. A code without an entry is classified by the range rules in the notes of
    /// `uds/nrc.json`: the two "conditions not correct" ranges, and everything else as a plain failure.
    static func negative(_ payload: [UInt8], nrcs: [UInt8: NRCDef]) -> Negative? {
        guard payload.count >= 3, payload[0] == 0x7F else { return nil }
        let code = payload[2]
        if let entry = nrcs[code] {
            return Negative(service: payload[1], nrc: code, key: entry.key, action: entry.action)
        }
        let action = (0x95...0xEF).contains(code) || (0xF0...0xFE).contains(code) ? "conditions" : "fail"
        return Negative(service: payload[1], nrc: code, key: nil, action: action)
    }

    // MARK: - Mode 09 records

    /// A `record` InfoType: the fields of each item (`itemBytes` set: the data is a run of items of that
    /// size; otherwise the whole data is one record). `data` follows `49 <InfoType> <count>` or `62 F8 <id>`.
    static func infoTypeRecords(_ fields: [FieldDef], itemBytes: Int?, _ data: [UInt8]) throws -> [[Value]] {
        guard let size = itemBytes, size > 0 else { return [try decodeFields(fields, data)] }
        return try stride(from: 0, to: data.count - data.count % size, by: size).map {
            try decodeFields(fields, Array(data[$0..<($0 + size)]))
        }
    }

    // MARK: - OBDonUDS (SAE J1979-2) and ZEVonUDS (SAE J1979-3) response layouts
    //
    // Each takes a complete positive response (service byte first) as `obd_decode.py`'s `uds_*` functions do.
    // A response cut short throws `insufficientData`; one that is not the expected service or ends in a
    // partial record throws `invalid`.

    enum LayoutError: Error, Equatable {
        case insufficientData(String)
        case invalid(String)
    }

    /// DTC format of an OBDonUDS ECU (the format byte of `59 42`): 04 = J2012 code + failure type.
    static let dtcFormatJ2012: UInt8 = 0x04
    /// 02 = SAE J1939-73: SPN (19 bits) + FMI (5 bits).
    static let dtcFormatJ1939: UInt8 = 0x02

    private static func need(_ data: [UInt8], _ n: Int, _ what: String) throws {
        if data.count < n { throw LayoutError.insufficientData("\(what) needs \(n) bytes, response has \(data.count)") }
    }

    /// A three-byte UDS DTC as text: format 04 `01 42 11` → `P014211`; format 02 → `SPN <n> FMI <m>`;
    /// any other format the six hex digits.
    static func dtcText(_ raw: [UInt8], format: UInt8 = dtcFormatJ2012) throws -> String {
        try need(raw, 3, "a DTC")
        switch format {
        case dtcFormatJ2012:
            return dtcCode(raw[0], raw[1]) + String(format: "%02X", raw[2])
        case dtcFormatJ1939:
            let spn = Int(raw[0]) | Int(raw[1]) << 8 | Int(raw[2] >> 5) << 16
            return "SPN \(spn) FMI \(raw[2] & 0x1F)"
        default:
            return Bytes.hex(Array(raw.prefix(3))).uppercased()
        }
    }

    struct UDSDTC: Equatable {
        let code: String
        /// The three bytes as sent, hex.
        let raw: String
        let bytes: [UInt8]
        let status: UInt8
        let severity: UInt8?
    }

    private static func dtc(_ raw: [UInt8], _ format: UInt8, _ status: UInt8, _ severity: UInt8? = nil) throws -> UDSDTC {
        UDSDTC(code: try dtcText(raw, format: format), raw: Bytes.hex(Array(raw.prefix(3))).uppercased(),
               bytes: Array(raw.prefix(3)), status: status, severity: severity)
    }

    struct DTCList: Equatable {
        let subfunction: UInt8
        var functionalGroup: UInt8?
        var statusAvailability: UInt8
        var severityAvailability: UInt8?
        var format: UInt8?
        var readinessGroup: UInt8?
        var record: UInt8?
        var dtcs: [UDSDTC]
    }

    /// `59 42` / `59 55` / `59 56` / `59 1A` lists. All-zero records are padding and dropped.
    static func udsDTCList(_ r: [UInt8]) throws -> DTCList {
        try need(r, 2, "a DTC list")
        guard r[0] == 0x59 else { throw LayoutError.invalid("not a ReadDTCInformation response") }
        var out = DTCList(subfunction: r[1], statusAvailability: 0, dtcs: [])
        let body: [UInt8], size: Int
        switch r[1] {
        case 0x42:
            try need(r, 6, "59 42 header")
            out.functionalGroup = r[2]; out.statusAvailability = r[3]; out.severityAvailability = r[4]; out.format = r[5]
            body = Array(r[6...]); size = 5
        case 0x55:
            try need(r, 5, "59 55 header")
            out.functionalGroup = r[2]; out.statusAvailability = r[3]; out.format = r[4]
            body = Array(r[5...]); size = 4
        case 0x56:
            try need(r, 6, "59 56 header")
            out.functionalGroup = r[2]; out.statusAvailability = r[3]; out.format = r[4]; out.readinessGroup = r[5]
            body = Array(r[6...]); size = 4
        case 0x1A:
            try need(r, 4, "59 1A header")
            out.statusAvailability = r[2]; out.record = r[3]
            body = Array(r[4...]); size = 4
        default:
            throw LayoutError.invalid(String(format: "DTC list sub-function %02X is not used by OBDonUDS", r[1]))
        }
        guard body.count % size == 0 else { throw LayoutError.invalid("a partial record") }
        let format = out.format ?? dtcFormatJ2012
        for i in stride(from: 0, to: body.count, by: size) {
            let rec = Array(body[i..<(i + size)])
            let (severity, raw, status): (UInt8?, [UInt8], UInt8) = size == 5
                ? (rec[0], Array(rec[1...3]), rec[4]) : (nil, Array(rec[0...2]), rec[3])
            if raw == [0, 0, 0] && status == 0 { continue }
            out.dtcs.append(try dtc(raw, format, status, severity))
        }
        return out
    }

    struct DIDData: Equatable {
        let did: UInt16
        let data: [UInt8]
    }

    struct SnapshotRecord: Equatable {
        let record: UInt8
        let dids: [DIDData]
    }

    struct Snapshots: Equatable {
        let dtc: UDSDTC
        let records: [SnapshotRecord]
    }

    /// Freeze frame of one DTC: `59 04 DTC(3) status {record count {DID(2) data}*}*`. `didLengths` gives
    /// each DID's data length (the PID's byte count for F4xx/F5xx); an unknown DID makes the rest unreadable.
    static func udsSnapshots(_ r: [UInt8], didLengths: [UInt16: Int], format: UInt8 = dtcFormatJ2012) throws -> Snapshots {
        try need(r, 6, "59 04 header")
        guard r[0] == 0x59, r[1] == 0x04 else { throw LayoutError.invalid("not a 59 04 response") }
        let head = try dtc(Array(r[2...4]), format, r[5])
        var records: [SnapshotRecord] = []
        var pos = 6
        while pos < r.count {
            try need(r, pos + 2, "snapshot record header")
            let number = r[pos], count = Int(r[pos + 1])
            pos += 2
            var dids: [DIDData] = []
            for _ in 0..<count {
                try need(r, pos + 2, "snapshot DID")
                let did = UInt16(r[pos]) << 8 | UInt16(r[pos + 1])
                guard let length = didLengths[did] else {
                    throw LayoutError.invalid(String(format: "snapshot DID %04X: data length unknown", did))
                }
                try need(r, pos + 2 + length, String(format: "snapshot DID %04X", did))
                dids.append(DIDData(did: did, data: Array(r[(pos + 2)..<(pos + 2 + length)])))
                pos += 2 + length
            }
            records.append(SnapshotRecord(record: number, dids: dids))
        }
        return Snapshots(dtc: head, records: records)
    }

    /// Splits `62 {DID(2) data}*` (several DIDs, any order, a DID may repeat). Supported-DID bitmaps (low
    /// byte 00, 20 … E0) are four bytes and need no entry in `didLengths`.
    static func udsReadDIDs(_ r: [UInt8], didLengths: [UInt16: Int] = [:]) throws -> [DIDData] {
        try need(r, 3, "62 response")
        guard r[0] == 0x62 else { throw LayoutError.invalid("not a ReadDataByIdentifier response") }
        var out: [DIDData] = []
        var pos = 1
        while pos < r.count {
            try need(r, pos + 2, "DID")
            let did = UInt16(r[pos]) << 8 | UInt16(r[pos + 1])
            guard let length = didLengths[did] ?? (did & 0x1F == 0 ? 4 : nil) else {
                throw LayoutError.invalid(String(format: "DID %04X: data length unknown", did))
            }
            try need(r, pos + 2 + length, String(format: "DID %04X", did))
            out.append(DIDData(did: did, data: Array(r[(pos + 2)..<(pos + 2 + length)])))
            pos += 2 + length
        }
        return out
    }

    /// The four-byte bitmap of a supported-DID DID (F400, F420 … F800): the most significant bit of the
    /// first byte is `did + 1`. The last bit of F4E0 is F500 and the last bit of F5E0 is F700 (F6xx holds
    /// test results); elsewhere a bit past xxFF is dropped.
    static func udsSupportedDIDs(_ data: [UInt8], did: UInt16) -> [UInt16] {
        var out: [UInt16] = []
        for (i, byte) in data.prefix(4).enumerated() {
            for bit in 0..<8 where byte & (0x80 >> UInt8(bit)) != 0 {
                var n = Int(did) + i * 8 + bit + 1
                if n == 0xF600 && did == 0xF5E0 {
                    n = 0xF700
                } else if n & 0xFF00 != Int(did) & 0xFF00 && !(did == 0xF4E0 && n == 0xF500) {
                    continue
                }
                out.append(UInt16(n))
            }
        }
        return out
    }

    struct TestResult: Equatable {
        let tid: UInt8
        let uasid: UInt8
        let signed: Bool
        let value: Int
        let min: Int
        let max: Int
        /// Value and limits all zero: the test has not completed.
        let completed: Bool
        /// `min <= value <= max`; nil when not completed.
        let passed: Bool?
    }

    struct TestResults: Equatable {
        let mid: UInt8
        let tests: [TestResult]
    }

    /// Monitor test results (service 06 on UDS): `62 F6 MID {TID UASID value(2) min(2) max(2)}*`. UASIDs
    /// 80–FE are signed. Values stay raw; scale them with the Mode 06 unit table.
    static func udsTestResults(_ r: [UInt8]) throws -> TestResults {
        try need(r, 3, "62 F6 header")
        guard r[0] == 0x62, r[1] == 0xF6 else { throw LayoutError.invalid("not a 62 F6xx response") }
        let body = Array(r[3...])
        guard body.count % 8 == 0 else { throw LayoutError.invalid("a partial test record") }
        var tests: [TestResult] = []
        for i in stride(from: 0, to: body.count, by: 8) {
            let tid = body[i], uasid = body[i + 1]
            let words = [2, 4, 6].map { Int(body[i + $0]) << 8 | Int(body[i + $0 + 1]) }
            let signed = uasid >= 0x80 && uasid <= 0xFE
            let v = words.map { signed && $0 & 0x8000 != 0 ? $0 - 0x10000 : $0 }
            let completed = words.contains { $0 != 0 }
            tests.append(TestResult(tid: tid, uasid: uasid, signed: signed, value: v[0], min: v[1], max: v[2],
                                    completed: completed, passed: completed ? (v[1] <= v[0] && v[0] <= v[2]) : nil))
        }
        return TestResults(mid: r[2], tests: tests)
    }

    struct RecordResult: Equatable {
        let uasid: Int
        let value: Int
        let min: Int
        let max: Int
    }

    struct ExtendedData: Equatable {
        let dtc: UDSDTC
        let record: UInt8
        let data: [UInt8]
        /// Record 92 (DTC-based test results), raw words.
        let results: [RecordResult]?
        /// The record's fields, when its layout was given.
        let fields: [Value]?
    }

    /// One DTC extended data record: `59 06 DTC(3) status EDRN data`. `record` is the record's layout from
    /// `pids/j1979_da_tables.json`; record 92 is variable length and comes back as `results`.
    static func udsExtendedData(_ r: [UInt8], record: [FieldDef]? = nil, format: UInt8 = dtcFormatJ2012) throws -> ExtendedData {
        try need(r, 7, "59 06 header")
        guard r[0] == 0x59, r[1] == 0x06 else { throw LayoutError.invalid("not a 59 06 response") }
        let head = try dtc(Array(r[2...4]), format, r[5])
        let edrn = r[6], data = Array(r[7...])
        if edrn == 0x92 {
            try need(data, 1, "record 92 count")
            let count = Int(data[0])
            try need(data, 1 + 8 * count, "record 92 results")
            let results = (0..<count).map { n -> RecordResult in
                let w = [0, 2, 4, 6].map { Int(data[1 + 8 * n + $0]) << 8 | Int(data[2 + 8 * n + $0]) }
                return RecordResult(uasid: w[0], value: w[1], min: w[2], max: w[3])
            }
            return ExtendedData(dtc: head, record: edrn, data: data, results: results, fields: nil)
        }
        return ExtendedData(dtc: head, record: edrn, data: data, results: nil,
                            fields: try record.map { try decodeFields($0, data) })
    }
}
