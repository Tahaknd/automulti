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
            if let labels = field.labels, let whole { label = labels[String(whole)] }
            var flags: [String]?
            if let defined = field.flags {
                let bits = whole.map { $0 >= 0 ? $0 : 0 } ?? 0
                flags = defined.filter { $0.bit >= 0 && $0.bit < 63 && bits & (Int64(1) << Int64($0.bit)) != 0 }.map(\.key)
            }
            return Value(key: field.key, number: value, text: nil, unit: field.unit, label: label, flags: flags)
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
}
