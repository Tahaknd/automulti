import Foundation

/// Knowledge adapted from Bitwerk VAGKit, vibesODB2 and obd-tools (all MIT; notices in
/// `Resources/THIRD_PARTY_NOTICES.txt`). The same rules and vectors as the desktop engine
/// (`module_scan.parse_environment`, `coding.label_pack_candidates`, `vag_tools.pr_decode`,
/// `protocols/dtc.FAILURE_TYPES`), so both apps show the same thing for the same bytes.

// MARK: - Failure type (SAE J2012 FTB)

/// The third byte of a 3-byte UDS DTC (`P0005-74`): the standard failure-type names.
///
/// The names come from the data package (`dtc/dtc_rules.json`, `failure_types`), which also carries them in
/// Turkish. The table below is the same English list and remains the answer when the package cannot be read.
enum FailureType {
    static func name(_ ftb: UInt8, turkish: Bool = AppLanguage.isTurkish) -> String? {
        if let entry = DataPackage.bundled.failureType(ftb) {
            return turkish ? (entry.nameTR ?? entry.name) : entry.name
        }
        return names[ftb]
    }

    /// The failure-type byte of a code written `Pxxxx-ff`. Nil for a code that is not J2012-shaped: a
    /// manufacturer's own fault number has no failure-type byte, whatever its last two digits are.
    static func name(forCode code: String, turkish: Bool = AppLanguage.isTurkish) -> String? {
        // A manufacturer's three-byte number (`0x16A500`, `UDS.render`): ISO 14229-1 makes its last byte
        // the failure type as well.
        if code.hasPrefix("0x"), code.count == 8, let value = UInt32(code.dropFirst(2), radix: 16) {
            return name(UInt8(value & 0xFF), turkish: turkish)
        }
        let parts = code.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 5, let letter = parts[0].first, "PCBU".contains(letter),
              parts[1].count == 2, let b = UInt8(parts[1], radix: 16)
        else { return nil }
        return name(b, turkish: turkish)
    }

    static let names: [UInt8: String] = [
        0x00: "No sub type information", 0x01: "General electrical failure", 0x02: "General signal failure",
        0x03: "FM/PWM failure", 0x04: "System internal failure", 0x05: "System programming failure",
        0x06: "Algorithm based failure", 0x07: "Mechanical failure", 0x08: "Bus signal / message failure",
        0x09: "Component failure", 0x0A: "Electrical failure, second electrical group (not further specified)",
        0x11: "Circuit short to ground", 0x12: "Circuit short to battery", 0x13: "Circuit open",
        0x14: "Circuit short to ground or open", 0x15: "Circuit short to battery or open",
        0x16: "Circuit voltage below threshold", 0x17: "Circuit voltage above threshold",
        0x18: "Circuit current below threshold", 0x19: "Circuit current above threshold",
        0x1A: "Circuit resistance below threshold", 0x1B: "Circuit resistance above threshold",
        0x1C: "Circuit voltage out of range", 0x1D: "Circuit current out of range",
        0x1E: "Circuit resistance out of range", 0x1F: "Circuit intermittent",
        0x21: "Signal amplitude below minimum", 0x22: "Signal amplitude above maximum", 0x23: "Signal stuck low",
        0x24: "Signal stuck high", 0x25: "Signal shape / waveform failure",
        0x26: "Signal rate of change below threshold", 0x27: "Signal rate of change above threshold",
        0x28: "Signal bias level out of range / zero adjustment failure", 0x29: "Signal invalid",
        0x2A: "Signal stuck in range", 0x2B: "Signal cross-coupled with another signal", 0x2F: "Signal erratic",
        0x31: "No signal", 0x32: "Signal low time below minimum", 0x33: "Signal low time above maximum",
        0x34: "Signal high time below minimum", 0x35: "Signal high time above maximum",
        0x36: "Signal frequency too low", 0x37: "Signal frequency too high", 0x38: "Signal frequency incorrect",
        0x39: "Too few pulses", 0x3A: "Too many pulses", 0x41: "General checksum failure",
        0x42: "General memory failure", 0x43: "Special memory failure", 0x44: "Data memory failure",
        0x45: "Program memory failure", 0x46: "Calibration / parameter memory failure",
        0x47: "Watchdog / safety controller failure", 0x48: "Supervision software failure",
        0x49: "Internal electronic failure", 0x4A: "Incorrect component installed", 0x4B: "Over temperature",
        0x51: "Not programmed", 0x52: "Not activated", 0x53: "Deactivated", 0x54: "Missing calibration",
        0x55: "Not configured", 0x56: "Invalid / incompatible configuration",
        0x57: "Invalid / incompatible software component", 0x61: "Signal calculation failure",
        0x62: "Signal compare failure", 0x63: "Circuit / component protection time-out",
        0x64: "Signal plausibility failure", 0x65: "Too few transitions / events",
        0x66: "Too many transitions / events", 0x67: "Signal incorrect after event", 0x68: "Event information",
        0x71: "Actuator stuck", 0x72: "Actuator stuck open", 0x73: "Actuator stuck closed",
        0x74: "Actuator slipping", 0x75: "Emergency position not reachable", 0x76: "Wrong mounting position",
        0x77: "Commanded position not reachable", 0x78: "Alignment or adjustment incorrect",
        0x79: "Mechanical linkage failure", 0x7A: "Fluid leak or seal failure", 0x7B: "Low fluid level",
        0x7C: "Response too slow", 0x7E: "Actuator stuck on (applied)", 0x7F: "Actuator stuck off (released)",
        0x81: "Invalid serial data received", 0x82: "Alive / sequence counter incorrect or not updated",
        0x83: "Signal protection calculation incorrect", 0x84: "Signal below allowable range",
        0x85: "Signal above allowable range", 0x86: "Signal invalid", 0x87: "Missing message", 0x88: "Bus off",
        0x89: "Data transfer started but did not complete", 0x8F: "Erratic", 0x91: "Parametric",
        0x92: "Performance or incorrect operation", 0x93: "No operation", 0x94: "Unexpected operation",
        0x95: "Incorrect assembly", 0x96: "Component internal failure",
        0x97: "Component or system operation obstructed or blocked", 0x98: "Component or system over temperature",
        0x99: "Learning limit exceeded", 0x9A: "Operating conditions outside design limits", 0x9B: "Flow too high",
        0x9C: "Flow too low", 0x9D: "Component or system too cold", 0x9E: "Circuit or switch stuck on",
        0x9F: "Circuit or switch stuck off", 0xA1: "System voltage out of range", 0xA2: "System voltage too low",
        0xA3: "System voltage too high"
    ]
}

// MARK: - Fault environment (19 06)

/// What a VW control unit stored with one fault: priority, how often, at what mileage, when. Read with the
/// read-only `19 06 <dtc> FF`; record 01 = priority, occurrences; record 02 = aging, km (u24), time
/// indication (2 bytes), packed timestamp (u32). Layout from Bitwerk (one source): the raw bytes are kept.
struct FaultEnvironment: Equatable {
    var priority: Int?
    var occurrences: Int?
    var aging: Int?
    var mileageKm: Int?
    /// ISO 8601 UTC; nil when the module's clock was unset. The module stores the car's wall-clock time
    /// with no zone, so it is turned into UTC with the zone the car was read in (`VWTimestamp.decode`).
    var date: String?
    var raw: [UInt8]

    static func request(dtc: [UInt8]) -> [UInt8] { [0x19, 0x06] + dtc + [0xFF] }

    static func parse(_ records: [UInt8], timeZone: TimeZone = .current) -> FaultEnvironment {
        var env = FaultEnvironment(raw: records)
        var i = 0
        while i < records.count {
            if records[i] == 0x01, i + 2 < records.count {
                env.priority = Int(records[i + 1])
                env.occurrences = Int(records[i + 2])
                i += 3
            } else if records[i] == 0x02, i + 10 < records.count {
                env.aging = Int(records[i + 1])
                env.mileageKm = Int(records[i + 2]) << 16 | Int(records[i + 3]) << 8 | Int(records[i + 4])
                let t = UInt32(records[i + 7]) << 24 | UInt32(records[i + 8]) << 16
                    | UInt32(records[i + 9]) << 8 | UInt32(records[i + 10])
                env.date = VWTimestamp.decode(t, timeZone: timeZone)
                i += 11
            } else {
                break  // unknown record: its layout is not known
            }
        }
        return env
    }

    /// From the module's answers to `19 06 <dtc> FF`; nil when it did not offer it.
    static func from(_ responses: [EcuResponse], dtc: [UInt8], timeZone: TimeZone = .current) -> FaultEnvironment? {
        for r in responses {
            let p = r.payload
            if p.count >= 6, p[0] == 0x59, p[1] == 0x06, Array(p[2..<5]) == dtc {
                return parse(Array(p.dropFirst(6)), timeZone: timeZone)
            }
        }
        return nil
    }

    /// "7× · priority 2 · 123,456 km · 2025-10-09 08:53" — whatever the module stored, the time in the
    /// person's own zone.
    var summary: String { summary(in: .current) }

    func summary(in timeZone: TimeZone) -> String {
        var parts: [String] = []
        if let occurrences { parts.append("\(occurrences)×") }
        if let priority { parts.append("prio \(priority)") }
        if let mileageKm { parts.append("\(mileageKm.formatted()) km") }
        if let date { parts.append(VWTimestamp.local(date, in: timeZone)) }
        return parts.joined(separator: " · ")
    }
}

/// A VW control unit's packed fault time. It is the car's own clock, a wall-clock time with no zone: on an
/// Audi A3 8Y in Turkey a fault set at 18:25 UTC was stored as 21:25. Stored and shared as UTC, converted
/// with the zone the car is read in (the phone's, which is where the car is); shown in the person's zone.
enum VWTimestamp {
    static func decode(_ v: UInt32, timeZone: TimeZone = .current) -> String? {
        let year = 2000 + Int(v >> 26 & 0x3F), month = Int(v >> 22 & 0x0F), day = Int(v >> 17 & 0x1F)
        let hour = Int(v >> 12 & 0x1F), minute = Int(v >> 6 & 0x3F), second = Int(v & 0x3F)
        guard (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 60 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        // A day the month does not have (31 April) is not a time the clock could have stored.
        guard parts.isValidDate(in: calendar), let date = calendar.date(from: parts) else { return nil }
        return utc.string(from: date)
    }

    /// "2025-10-09 11:53" in `timeZone` for a stored UTC time; the stored text when it does not parse.
    static func local(_ iso: String, in timeZone: TimeZone = .current) -> String {
        guard let date = utc.date(from: iso) else {
            return String(iso.prefix(16)).replacingOccurrences(of: "T", with: " ")
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    private static var utc: ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }

    static func encode(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) -> UInt32 {
        UInt32((year - 2000) & 0x3F) << 26 | UInt32(month & 0x0F) << 22 | UInt32(day & 0x1F) << 17
            | UInt32(hour & 0x1F) << 12 | UInt32(minute & 0x3F) << 6 | UInt32(second & 0x3F)
    }
}

// MARK: - Label packs (named coding bits)

/// Community long-coding definitions (vibesODB2 via Bitwerk; unverified, comfort functions only). A pack is
/// chosen by VAG address + coding length + the VIN's chassis code (positions 7–8). When several fit and the
/// VIN does not settle it, nothing is named — a bit map from the wrong platform is worse than none.
struct LabelPack: Decodable, Equatable, Identifiable {
    struct Label: Decodable, Equatable {
        let id: String
        let byte: Int
        let bit: Int
        let name: String
        let detail: String?
        let category: String?
        let prerequisites: String?
    }

    let id: String
    let title: String
    let platform: String?
    let chassisCodes: [String]?
    let address: Int
    let requestID: Int
    let codingLength: Int?
    let labels: [Label]
}

struct NamedBit: Equatable, Identifiable {
    let label: LabelPack.Label
    let on: Bool
    var id: String { label.id }
}

enum LabelPacks {
    private struct File: Decodable { let packs: [LabelPack] }

    static func decode(_ data: Data) throws -> [LabelPack] { try JSONDecoder().decode(File.self, from: data).packs }

    static let bundled: [LabelPack] = {
        guard let url = Bundle.main.url(forResource: "vag-label-packs", withExtension: "json"),
              let data = try? Data(contentsOf: url), let packs = try? decode(data) else { return [] }
        return packs
    }()

    static func candidates(_ packs: [LabelPack], vagAddress: String?, codingLength: Int, vin: String?) -> [LabelPack] {
        guard let a = vagAddress.flatMap({ Int($0, radix: 16) }) else { return [] }
        var out = packs.filter {
            $0.address == a && ($0.codingLength ?? 0) == codingLength
                && VAGTools.safetyCritical(String(format: "%03X", $0.requestID)) == nil
        }
        if let vin, vin.count >= 8 {
            let chassis = String(Array(vin.uppercased())[6...7])
            out = out.filter { ($0.chassisCodes ?? []).contains(chassis) }
        }
        return out
    }

    /// Named bits of a coding, or nil when no single pack fits.
    static func named(_ packs: [LabelPack], vagAddress: String?, coding: [UInt8], vin: String?)
        -> (pack: LabelPack, bits: [NamedBit])? {
        let fits = candidates(packs, vagAddress: vagAddress, codingLength: coding.count, vin: vin)
        guard fits.count == 1, let pack = fits.first else { return nil }
        let bits = pack.labels
            .filter { $0.byte < coding.count && (0...7).contains($0.bit) }
            .sorted { ($0.byte, $0.bit) < ($1.byte, $1.bit) }
            .map { NamedBit(label: $0, on: coding[$0.byte] >> UInt8($0.bit) & 1 == 1) }
        return (pack, bits)
    }
}

// MARK: - PR codes

/// VAG PR (equipment) codes — the three-character codes on the car's data sticker. 14k codes from obd-tools.
struct PRCodes {
    struct Entry: Equatable { let code: String; let family: String; let description: String }
    struct Result: Equatable { let codes: [Entry]; let unknown: [String] }

    let table: [String: (family: String, description: String)]

    init(table: [String: (family: String, description: String)]) { self.table = table }

    init(data: Data) throws {
        struct File: Decodable { let codes: [[String]] }
        var t: [String: (String, String)] = [:]
        for row in try JSONDecoder().decode(File.self, from: data).codes where row.count == 3 {
            t[row[0]] = (row[1], row[2])
        }
        table = t
    }

    static let bundled: PRCodes? = {
        guard let url = Bundle.main.url(forResource: "vag-pr-codes", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? PRCodes(data: data)
    }()

    func decode(_ text: String) throws -> Result {
        var seen: [String] = []
        let tokens = text.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        for t in tokens where t.count == 3 && t.allSatisfy({ $0.isASCII }) {
            let s = String(t)
            if !seen.contains(s) { seen.append(s) }
        }
        guard !seen.isEmpty else { throw VAGTools.ToolError.invalid(String(localized: "TOOLS_PR_EMPTY")) }
        return Result(
            codes: seen.compactMap { c in table[c].map { Entry(code: c, family: $0.family, description: $0.description) } },
            unknown: seen.filter { table[$0] == nil })
    }
}

// MARK: - VIN decode

/// What the VIN itself says: maker (WMI), VW group model code (positions 7–8) and platform, model year
/// (position 10, 30-year cycle resolved to the latest year not after next year), plant, serial, and the
/// ISO 3779 check digit (position 9) where one is used. Tables from Bitwerk VAGKit (MIT, data only) in
/// `Resources/vag-vin.json`, shared with the desktop engine (`vag_tools.vin_decode`).
struct VINInfo: Equatable {
    enum CheckDigit: Equatable { case valid, invalid(expected: Character), notUsed }

    let vin: String
    let wmi: String
    let maker: String?
    let brand: String?
    let modelCode: String
    let model: String?
    /// "pq" or "mqb"; nil when neither the model code nor the year settles it.
    let platform: String?
    let platformInferred: Bool
    let modelYear: Int?
    let plant: String
    let serial: String
    let checkDigit: CheckDigit

    /// "2017 Volkswagen Golf 7".
    var title: String {
        let t = [modelYear.map(String.init), brand, model].compactMap { $0 }.joined(separator: " ")
        return t.isEmpty ? (maker ?? "?") : t
    }
}

struct VINDecoder {
    struct Table: Decodable {
        struct Maker: Decodable { let maker: String; let brand: String }
        struct Model: Decodable { let name: String; let platform: String }
        let wmi: [String: Maker]
        let models: [String: Model]
        let year_letters: [String: Int]
    }

    let table: Table

    init(data: Data) throws { table = try JSONDecoder().decode(Table.self, from: data) }

    static let bundled: VINDecoder? = {
        guard let url = Bundle.main.url(forResource: "vag-vin", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? VINDecoder(data: data)
    }()

    private static let weights = [8, 7, 6, 5, 4, 3, 2, 10, 0, 9, 8, 7, 6, 5, 4, 3, 2]
    private static func value(_ c: Character) -> Int {
        if let d = c.wholeNumberValue { return d }
        let map: [Character: Int] = ["A": 1, "B": 2, "C": 3, "D": 4, "E": 5, "F": 6, "G": 7, "H": 8,
                                     "J": 1, "K": 2, "L": 3, "M": 4, "N": 5, "P": 7, "R": 9,
                                     "S": 2, "T": 3, "U": 4, "V": 5, "W": 6, "X": 7, "Y": 8, "Z": 9]
        return map[c] ?? 0
    }

    /// ISO 3779 / FMVSS 115 check digit for a 17-character VIN.
    static func checkDigit(_ vin: String) -> Character {
        let r = zip(vin, weights).reduce(0) { $0 + value($1.0) * $1.1 } % 11
        return r == 10 ? "X" : Character(String(r))
    }

    func decode(_ raw: String, referenceYear: Int? = nil) throws -> VINInfo {
        let v = raw.trimmingCharacters(in: .whitespaces).uppercased()
        guard VAGTools.isVIN(v) else { throw VAGTools.ToolError.invalid(String(localized: "TOOLS_VIN_INVALID")) }
        let c = Array(v)
        let wmi = String(c[0..<3]), code = String(c[6..<8])
        let maker = table.wmi[wmi], model = table.models[code]
        var year = table.year_letters[String(c[9])]
        let now = referenceYear ?? Calendar(identifier: .gregorian).component(.year, from: Date())
        while let y = year, y + 30 <= now + 1 { year = y + 30 }
        var platform = model?.platform
        if platform == nil, let year { platform = year >= 2015 ? "mqb" : (year <= 2008 ? "pq" : nil) }
        let expected = Self.checkDigit(v)
        let check: VINInfo.CheckDigit = (c[8].isNumber || c[8] == "X")
            ? (c[8] == expected ? .valid : .invalid(expected: expected)) : .notUsed
        return VINInfo(vin: v, wmi: wmi, maker: maker?.maker, brand: maker?.brand, modelCode: code, model: model?.name,
                       platform: platform, platformInferred: model == nil && platform != nil, modelYear: year,
                       plant: String(c[10]), serial: String(c[11...]), checkDigit: check)
    }
}

// MARK: - Which manufacturer scan fits

/// The car's family from its VIN's maker code (WMI), so the VW-group module scan is not run on, say, a Dacia
/// that happens to speak 11-bit CAN. Same sets as the desktop (`module_scan.VAG_WMIS`, `ecu_scan.RENAULT_WMIS`
/// and the WMIs of `vag-vin.json`). nil when there is no VIN to go by.
enum ScanFamily: Equatable {
    case vag, renault, bmw, other

    static let vagWMIs: Set<String> = [
        "WVW", "WVG", "WV1", "WV2", "WV3", "1VW", "3VW", "3VV", "1V2", "9BW", "8AW", "AAV", "LSV", "LFV", "VWV", "WVZ",
        "WAU", "WUA", "WA1", "TRU", "LFA", "VSS", "VSX", "VSZ", "TMB", "TMP", "TML", "WP0", "WP1", "SCB", "ZHW",
    ]
    static let renaultWMIs: Set<String> = ["VF1", "UU1"]

    static func of(vin: String?) -> ScanFamily? {
        guard let vin, vin.count >= 3 else { return nil }
        let wmi = String(vin.uppercased().prefix(3))
        if vagWMIs.contains(wmi) { return .vag }
        if renaultWMIs.contains(wmi) { return .renault }
        if wmi.hasPrefix("WB") || wmi == "WMW" { return .bmw }
        return .other
    }
}
