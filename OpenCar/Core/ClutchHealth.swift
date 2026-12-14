/// The dry double clutch of a VW-group DQ200 (0AM / 0CW, 7-speed DSG): what its gearbox control unit
/// says about the clutches, read in one go, kept per car and set against the reading before.
///
/// There is no "wear %" in a DQ200. Wear shows as the clutch adaptations moving: the end position the
/// actuator has to reach to close each clutch, the friction correction, and the counters of adaptations
/// and of heat protection. A single reading cannot say how much lining is left, because the values a new
/// clutch had are not known; the same values read again later show which way they move. So this shows the
/// values, the change since the last reading, and plain notes only where the value speaks for itself
/// (a failed adaptation, an overheat protection that fired). It does not invent limits.
///
/// The rows are the data package's own (`brands/vag/obdb_vag_transmission`, CC-BY-SA, from OBDb): each one
/// was confirmed there on an Audi A3 of 2022-2024, the 8Y with this gearbox. Read-only, service 22, through
/// the same brand read as every other row (`BrandRead`), so the same checks apply.
import Foundation

enum ClutchHealth {
    static let moduleID = "vag/obdb_vag_transmission"
    static let ecu = "transmission_7e1"

    enum Kind: Equatable {
        /// A position or a factor: shown with its change since the last reading.
        case value
        /// A count that only goes up: a rise since the last reading is said.
        case counter
        /// A temperature at the moment of reading: shown, never compared.
        case now
    }

    struct Row: Equatable {
        /// The whole request, service byte first: `2238FF` is `22 38FF`.
        let did: String
        let kind: Kind
        /// 1 or 2; nil for a row about the gearbox as a whole.
        let clutch: Int?
        var key: String { "\(ClutchHealth.ecu)_\(did.lowercased())" }
        /// `CLUTCH_ROW_2238FF` in Localizable.strings.
        var titleKey: String { "CLUTCH_ROW_\(did)" }
    }

    struct Group: Equatable {
        /// `CLUTCH_GROUP_…` in Localizable.strings.
        let titleKey: String
        let rows: [Row]
    }

    static let groups: [Group] = [
        Group(titleKey: "CLUTCH_GROUP_POSITION", rows: [
            Row(did: "2238FF", kind: .value, clutch: 1),
            Row(did: "2238AB", kind: .value, clutch: 2),
            Row(did: "2238FE", kind: .value, clutch: 1),
            Row(did: "2238AA", kind: .value, clutch: 2),
            Row(did: "221075", kind: .value, clutch: 2),
            Row(did: "221074", kind: .value, clutch: 2),
        ]),
        Group(titleKey: "CLUTCH_GROUP_FRICTION", rows: [
            Row(did: "221062", kind: .value, clutch: 1),
            Row(did: "221077", kind: .value, clutch: 2),
            Row(did: "221063", kind: .value, clutch: 1),
            Row(did: "221078", kind: .value, clutch: 2),
        ]),
        Group(titleKey: "CLUTCH_GROUP_ADAPTATION", rows: [
            Row(did: "2210C9", kind: .counter, clutch: 1),
            Row(did: "2210CC", kind: .counter, clutch: 1),
            Row(did: "2210EA", kind: .counter, clutch: 2),
            Row(did: "2210ED", kind: .counter, clutch: 2),
            Row(did: "2210EB", kind: .value, clutch: 2),
            Row(did: "221711", kind: .value, clutch: nil),
        ]),
        Group(titleKey: "CLUTCH_GROUP_HEAT", rows: [
            Row(did: "22387F", kind: .counter, clutch: 1),
            Row(did: "223880", kind: .counter, clutch: 1),
            Row(did: "223881", kind: .counter, clutch: 1),
            Row(did: "223883", kind: .counter, clutch: 2),
            Row(did: "223884", kind: .counter, clutch: 2),
            Row(did: "223885", kind: .counter, clutch: 2),
            Row(did: "221069", kind: .counter, clutch: 1),
            Row(did: "22107E", kind: .counter, clutch: 2),
            Row(did: "22102B", kind: .now, clutch: 1),
            Row(did: "22102C", kind: .now, clutch: 2),
        ]),
    ]

    static var rows: [Row] { groups.flatMap(\.rows) }
    /// The parameter keys to read, in display order. Under `BrandRun.cap`, so one run reads them all.
    static var keys: [String] { rows.map(\.key) }

    /// Failed adaptations: the control unit tried to learn the clutch and could not.
    static let failedAdaptations: Set<String> = ["2210CC", "2210ED"]
    /// Overheat protection: the clutch got hot enough for the gearbox to protect it.
    static let overheat: Set<String> = ["223881", "223885"]
    /// Heat warnings, below the protection.
    static let heatWarnings: Set<String> = ["22387F", "223880", "223883", "223884"]
    /// Protection function engaged.
    static let protection: Set<String> = ["221069", "22107E"]

    // MARK: - A reading

    struct Reading: Codable, Equatable {
        let at: Date
        /// DID → value, for every row that answered with a number.
        var values: [String: Double]
        var units: [String: String] = [:]
        /// Rows asked that gave nothing usable (refused, silent, not a number).
        var missing: [String] = []
    }

    /// A reading out of one brand run. Nil when not a single row answered: the gearbox is not a DQ200, or
    /// its control unit did not answer at all.
    static func reading(from outcomes: [String: BrandRead.Outcome], at: Date) -> Reading? {
        var values: [String: Double] = [:]
        var units: [String: String] = [:]
        var missing: [String] = []
        for row in rows {
            if case .values(let list)? = outcomes[row.key], let first = list.first(where: { $0.number != nil }),
               let number = first.number, number.isFinite {
                values[row.did] = number
                if let unit = first.unit, !unit.isEmpty { units[row.did] = unit }
            } else {
                missing.append(row.did)
            }
        }
        guard !values.isEmpty else { return nil }
        return Reading(at: at, values: values, units: units, missing: missing)
    }

    // MARK: - What it says

    enum Tone: Equatable { case attention, info, good }

    struct Note: Equatable {
        let tone: Tone
        /// Localizable key; `args` fill its `%@`s.
        let key: String
        var args: [String] = []
    }

    /// Plain statements about one reading, and about how it moved since `previous`. Only what the values
    /// themselves say: nothing here compares against a limit this app does not know.
    static func notes(_ r: Reading, previous: Reading?) -> [Note] {
        var out: [Note] = []
        func total(_ dids: Set<String>) -> Int { dids.compactMap { r.values[$0] }.map { Int($0.rounded()) }.reduce(0, +) }
        func rise(_ dids: Set<String>) -> Int? {
            guard let previous else { return nil }
            let before = dids.compactMap { previous.values[$0] }.map { Int($0.rounded()) }.reduce(0, +)
            let now = total(dids)
            return now > before ? now - before : nil
        }
        let failed = total(failedAdaptations)
        if failed > 0 { out.append(Note(tone: .attention, key: "CLUTCH_NOTE_FAILED", args: ["\(failed)"])) }
        let hot = total(overheat)
        if hot > 0 { out.append(Note(tone: .attention, key: "CLUTCH_NOTE_OVERHEAT", args: ["\(hot)"])) }
        let warned = total(heatWarnings)
        if warned > 0 { out.append(Note(tone: .info, key: "CLUTCH_NOTE_HEAT_WARNINGS", args: ["\(warned)"])) }
        let protected = total(protection)
        if protected > 0 { out.append(Note(tone: .info, key: "CLUTCH_NOTE_PROTECTION", args: ["\(protected)"])) }
        if let n = rise(failedAdaptations.union(overheat).union(heatWarnings)) {
            out.append(Note(tone: .attention, key: "CLUTCH_NOTE_ROSE", args: ["\(n)"]))
        }
        let anyCounter = failedAdaptations.union(overheat).union(heatWarnings).contains { r.values[$0] != nil }
        if anyCounter && failed == 0 && hot == 0 && warned == 0 {
            out.append(Note(tone: .good, key: "CLUTCH_NOTE_CLEAN"))
        }
        out.append(Note(tone: .info, key: previous == nil ? "CLUTCH_NOTE_FIRST" : "CLUTCH_NOTE_COMPARE"))
        return out
    }

    /// Change of one row since `previous`, nil when either side has no value or for a `.now` row.
    static func change(_ row: Row, _ r: Reading, previous: Reading?) -> Double? {
        guard row.kind != .now, let now = r.values[row.did], let before = previous?.values[row.did] else { return nil }
        let d = now - before
        return abs(d) < 1e-9 ? 0 : d
    }

    /// A number as shown: no trailing zeros, at most two decimals.
    static func format(_ v: Double) -> String {
        if v == v.rounded() && abs(v) < 1e12 { return String(Int(v)) }
        return String(format: "%.2f", v).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }
}

/// Readings kept per car on this phone, newest last. A file in Application Support, out of backup.
final class ClutchHealthStore {
    static let keep = 60
    let directory: URL
    private let lock = NSLock()

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.directory = base.appendingPathComponent("ClutchHealth", isDirectory: true)
        }
    }

    func readings(vin: String?) -> [ClutchHealth.Reading] {
        lock.lock()
        defer { lock.unlock() }
        return load(vin)
    }

    func add(_ r: ClutchHealth.Reading, vin: String?) {
        lock.lock()
        defer { lock.unlock() }
        var all = load(vin)
        all.append(r)
        if all.count > Self.keep { all.removeFirst(all.count - Self.keep) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var dir = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(all) { try? data.write(to: url(vin), options: [.atomic]) }
    }

    private func load(_ vin: String?) -> [ClutchHealth.Reading] {
        guard let data = try? Data(contentsOf: url(vin)) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ClutchHealth.Reading].self, from: data)) ?? []
    }

    private func url(_ vin: String?) -> URL {
        let name = (vin ?? "no-vin").uppercased().unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }.map(Character.init)
        return directory.appendingPathComponent("\(String(name)).json")
    }
}
