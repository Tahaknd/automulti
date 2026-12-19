/// Firmware version strings that commaai/opendbc recorded on named vehicles, loaded from the bundled
/// `opendbc-fw.json` (built by `tools/import_opendbc_fw.py`; opendbc is MIT, attributed in
/// `Resources/THIRD_PARTY_NOTICES.txt` with the commit the file was built from).
///
/// This answers one question and no other: has this exact text been written down, by somebody else, as the
/// firmware of a car they named? It is not a model identification and must never be shown as one.
///
///   - A hit says the string was recorded on those vehicles. A part number is shared across a platform and
///     often across makes (one Ford EPS number below covers Bronco Sport, Escape and Kuga), so a hit narrows
///     nothing on its own.
///   - A miss says nothing at all. opendbc only lists cars openpilot supports, so most of the world's cars,
///     and every module openpilot does not talk to, are simply absent.
///
/// Matching is exact on the whole string, case ignored, whitespace collapsed the same way the importer
/// collapsed it. Prefix or fuzzy matching is deliberately not offered: `5Q0959655` is the stem of dozens of
/// different airbag units, and a near-match presented as a sighting would be a claim the data cannot carry.
import Foundation

struct FirmwareSightings: Decodable, Sendable {
    /// Where the table came from, shown on screen so the claim is attributable without leaving the app.
    struct Source: Decodable, Equatable, Sendable {
        let name: String
        let url: String
        let license: String
        let commit: String
    }

    /// One recorded string and everything the table knows about it.
    struct Sighting: Equatable, Sendable {
        /// The text as the table stores it, which is what was recorded — not what the car just said.
        let text: String
        /// Vehicle names opendbc prints for the platforms this string was recorded on, in table order.
        let vehicles: [String]
        /// opendbc's own ECU names (`engine`, `srs`, `fwdRadar`, …), not translated: they are identifiers.
        let ecus: [String]
        /// The diagnostic request addresses those ECUs answer on in opendbc's own ports.
        let addresses: [UInt32]
    }

    private struct Row: Decodable, Sendable {
        let v: [Int]
        let e: [Int]
        let a: [UInt32]
    }

    let source: Source
    private let vehicles: [String]
    private let ecus: [String]
    /// Keyed by `Self.key(_:)` so a lookup needs no scan. Two different strings can normalise to the same
    /// key only by differing in case or spacing, which no real part number does.
    private let byKey: [String: (text: String, row: Row)]

    enum CodingKeys: String, CodingKey { case source, vehicles, ecus, entries }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decode(Source.self, forKey: .source)
        vehicles = try c.decode([String].self, forKey: .vehicles)
        ecus = try c.decode([String].self, forKey: .ecus)
        let entries = try c.decode([String: Row].self, forKey: .entries)
        var map: [String: (String, Row)] = [:]
        map.reserveCapacity(entries.count)
        for (text, row) in entries { map[Self.key(text)] = (text, row) }
        byKey = map
    }

    /// Empty table: what a missing or malformed resource degrades to. Every lookup then misses, which the
    /// callers already have to handle, rather than the app dying on a packaging mistake.
    private init() {
        source = Source(name: "", url: "", license: "", commit: "")
        vehicles = []
        ecus = []
        byKey = [:]
    }

    static let empty = FirmwareSightings()

    /// Normalises a string the way the importer did: whitespace runs collapsed, ends trimmed, case dropped.
    static func key(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// The sighting for exactly this text, or nil. Nil is the ordinary answer and means "not in the table".
    func sighting(for text: String) -> Sighting? {
        guard let (stored, row) = byKey[Self.key(text)] else { return nil }
        return Sighting(text: stored,
                        vehicles: row.v.compactMap { vehicles.indices.contains($0) ? vehicles[$0] : nil },
                        ecus: row.e.compactMap { ecus.indices.contains($0) ? ecus[$0] : nil },
                        addresses: row.a)
    }

    var isEmpty: Bool { byKey.isEmpty }

    /// Every string in the table, as it is stored. For the tests that police the table's own shape.
    var allTexts: [String] { byKey.values.map(\.text) }

    static func decode(_ data: Data) throws -> FirmwareSightings {
        try JSONDecoder().decode(FirmwareSightings.self, from: data)
    }

    /// The table in the app bundle. Loaded once, on first use: the file is around 600 KiB and parsing it is
    /// worth nothing until something is actually looked up, so no launch pays for it. Call it off the main
    /// actor the first time — `ModuleScanView` does, in a `task`.
    static let bundled: FirmwareSightings = load()

    static func load(_ bundle: Bundle = .main) -> FirmwareSightings {
        guard let url = bundle.url(forResource: "opendbc-fw", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            assertionFailure("opendbc-fw.json is not in the app bundle")
            return .empty
        }
        do {
            return try decode(data)
        } catch {
            assertionFailure("opendbc-fw.json did not decode: \(error)")
            return .empty
        }
    }
}
