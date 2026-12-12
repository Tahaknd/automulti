import Foundation

/// Named coding features ("Needle sweep: on / off"): the Swift port of the data package's reference
/// implementation, `obd-data/tools/obd_features.py`, function for function. Pure: nothing here talks to a
/// car and nothing is written. It answers three questions about a variant of a feature and the values read
/// from the car's modules: which variant applies and how available it is, what state it is in, and which
/// bytes a target state needs. The golden vectors `vectors/coding_features.json` run against this
/// (`CodingFeaturesTests`).
///
/// The catalogue is data (`brands/<brand>/features.json`, kind `coding_features`) and stays in the shape it
/// was written in (`JSONValue`): the order of a step's states matters, and `FeatureEngine` checks every
/// key of a step before the app acts on it.
enum FeatureRef {
    static let mixed = "mixed"
    static let unknown = "unknown"
    static let codingDID = "0600"

    /// Availability of a feature for the connected car, in the order the apps report it.
    enum Availability: String, Equatable {
        /// No variant's `applies_to` matches the car.
        case notApplicable = "not_applicable"
        /// A step's module did not answer the scan.
        case moduleMissing = "module_missing"
        /// SFD-protected, or a value the steps need could not be read.
        case locked = "locked"
        /// Another part number / coding length, or the variant has `unresolved` parts.
        case unknownLayout = "unknown_layout"
        case available = "available"
    }

    /// A feature cannot be read or applied. `code`: `length_mismatch`, `unreadable`, `unknown_state`,
    /// `incomplete`, `invalid`.
    struct Failure: Error, Equatable {
        let code: String
        var detail = ""
    }

    /// One scanned module as the reference takes it. `values`: DID → hex as read; a key whose value is nil
    /// was asked for and refused; a missing key was never read.
    struct Module: Equatable {
        var partNumber: String?
        var systemName: String?
        var values: [String: String?] = [:]

        func value(_ did: String) -> String? { values[did] ?? nil }
    }

    /// What the app knows about the vehicle; what it could not derive is nil and then never matches.
    struct Car: Equatable {
        var platform: String?
        var vinChassis: String?
        var modelYear: Int?
    }

    typealias Modules = [String: Module]

    static func address(_ step: JSONValue) -> String { (step["module"]?["vag_address"]?.string ?? "").uppercased() }
    static func did(_ step: JSONValue) -> String { step["did"]?.string ?? "" }
    static func steps(_ variant: JSONValue) -> [JSONValue] { variant["steps"]?.array ?? [] }
    static func hasUnresolved(_ variant: JSONValue) -> Bool { !(variant["unresolved"]?.array ?? []).isEmpty }

    private static func compact(_ text: String) -> String {
        String(text.uppercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Hex as Python's `bytes.fromhex` reads it: pairs of digits, white space between the pairs allowed.
    static func bytes(_ hex: String) -> [UInt8]? {
        var out: [UInt8] = []
        var high: UInt8?
        for c in hex.utf8 {
            if [0x20, 0x09, 0x0A, 0x0B, 0x0C, 0x0D].contains(c) {
                if high != nil { return nil }
                continue
            }
            let n: UInt8
            switch c {
            case 0x30...0x39: n = c - 0x30
            case 0x41...0x46: n = c - 0x41 + 10
            case 0x61...0x66: n = c - 0x61 + 10
            default: return nil
            }
            if let h = high { out.append(h << 4 | n); high = nil } else { high = n }
        }
        return high == nil ? out : nil
    }

    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined() }

    /// The bytes read for one DID of one module; nil when the module or the value is absent or unreadable.
    static func raw(_ modules: Modules, _ address: String, _ did: String) throws -> [UInt8]? {
        guard let value = modules[address]?.value(did) else { return nil }
        guard let data = bytes(value) else { throw Failure(code: "invalid", detail: "module \(address) DID \(did): not hex") }
        return data
    }

    /// `applies_to`: every key present must match; something the app does not know about the car never matches.
    static func applies(_ variant: JSONValue, _ car: Car) -> Bool {
        guard let rule = variant["applies_to"], rule.object != nil else { return false }
        if let platforms = rule["platform"] {
            guard let have = car.platform, (platforms.strings ?? []).contains(have) else { return false }
        }
        if let codes = rule["vin_chassis"] {
            guard (codes.strings ?? []).contains((car.vinChassis ?? "").uppercased()) else { return false }
        }
        if let years = rule["model_years"] {
            guard let year = car.modelYear, let range = years.array, range.count == 2,
                  let low = range[0].integer, let high = range[1].integer, low <= year, year <= high else { return false }
        }
        return true
    }

    /// `match`: every key present must match the scanned module. A module whose coding was not read does not
    /// match a `coding_length`.
    static func stepMatches(_ step: JSONValue, _ module: Module) -> Bool {
        guard let rule = step["match"] else { return true }
        if let prefixes = rule["part_number_prefix"] {
            let part = compact(module.partNumber ?? "")
            guard !part.isEmpty, (prefixes.strings ?? []).contains(where: { part.hasPrefix($0) }) else { return false }
        }
        if let length = rule["coding_length"] {
            guard let coding = module.value(codingDID), let n = length.integer, coding.count == 2 * n else { return false }
        }
        if let needles = rule["system_name_contains"] {
            let name = (module.systemName ?? "").lowercased()
            guard (needles.strings ?? []).contains(where: { name.contains($0.lowercased()) }) else { return false }
        }
        return true
    }

    /// Availability of one variant whose `applies_to` already matched.
    static func variantAvailability(_ variant: JSONValue, _ modules: Modules) -> Availability {
        let all = steps(variant)
        if all.contains(where: { modules[address($0)] == nil }) { return .moduleMissing }
        if variant["sfd"]?.string == "required" { return .locked }
        for step in all {
            let module = modules[address(step)]!
            if module.value(did(step)) == nil
                || (step["match"]?.has("coding_length") == true && module.value(codingDID) == nil) {
                return .locked
            }
        }
        if hasUnresolved(variant) || !all.allSatisfy({ stepMatches($0, modules[address($0)]!) }) { return .unknownLayout }
        do { _ = try featureState(variant, modules) } catch { return .unknownLayout }
        return .available
    }

    /// Which variant of a feature is used for this car, and how available the feature is. The first variant
    /// that applies and is available wins. When none is, the reason comes from the first applying variant
    /// whose modules are all present and whose `match` keys all pass; failing that, from the applying
    /// variant with the strongest reason (locked, then unknown_layout, then module_missing; first on a tie).
    static func selectVariant(_ feature: JSONValue, _ car: Car, _ modules: Modules) -> (availability: Availability, variant: Int?) {
        let order: [Availability] = [.moduleMissing, .unknownLayout, .locked]
        var best: (rank: Int, index: Int, status: Availability)?
        for (index, variant) in (feature["variants"]?.array ?? []).enumerated() {
            guard applies(variant, car) else { continue }
            let status = variantAvailability(variant, modules)
            if status == .available { return (.available, index) }
            let fits = steps(variant).allSatisfy { step in
                modules[address(step)].map { stepMatches(step, $0) } ?? false
            }
            let rank = fits ? order.count : (order.firstIndex(of: status) ?? 0)
            if best == nil || rank > best!.rank { best = (rank, index, status) }
        }
        guard let best else { return (.notApplicable, nil) }
        return (best.status, best.index)
    }

    private enum Field: Equatable {
        case bits(UInt8)
        case whole([UInt8])
    }

    static func mask(_ step: JSONValue) -> UInt8? { step["mask"]?.string.flatMap(byteLiteral) }

    /// `0x1F` → 0x1F.
    static func byteLiteral(_ text: String) -> UInt8? {
        let digits = text.hasPrefix("0x") || text.hasPrefix("0X") ? String(text.dropFirst(2)) : text
        guard !digits.isEmpty, digits.allSatisfy({ $0.isHexDigit }) else { return nil }
        return UInt8(digits, radix: 16)
    }

    /// The part of a value a step is about: the masked byte, or the whole adaptation value.
    private static func field(_ step: JSONValue, _ raw: [UInt8]) throws -> Field {
        let expected = step["kind"]?.string == "adaptation" ? step["length"]?.integer : step["match"]?["coding_length"]?.integer
        if let expected, raw.count != expected {
            throw Failure(code: "length_mismatch", detail: "module \(address(step)) DID \(did(step)): \(raw.count) bytes, expected \(expected)")
        }
        guard step.has("mask") else { return .whole(raw) }
        guard let index = step["byte"]?.integer, let m = mask(step) else { throw Failure(code: "invalid", detail: "byte / mask") }
        guard index >= 0, index < raw.count else {
            throw Failure(code: "length_mismatch", detail: "module \(address(step)) DID \(did(step)): no byte \(index) in \(raw.count) bytes")
        }
        return .bits(raw[index] & m)
    }

    private static func stateValue(_ step: JSONValue, _ state: String) throws -> Field {
        guard let text = step["states"]?[state]?.string else { throw Failure(code: "invalid", detail: "state \(state)") }
        if step.has("mask") {
            guard let v = byteLiteral(text) else { throw Failure(code: "invalid", detail: "state value \(text)") }
            return .bits(v)
        }
        guard let v = bytes(text) else { throw Failure(code: "invalid", detail: "state value \(text)") }
        return .whole(v)
    }

    /// State of one step for the value read: a key of `states`, or "unknown" (not read, or no state has this
    /// value). Throws `length_mismatch` when the value is not the size the step describes.
    static func stepState(_ step: JSONValue, _ raw: [UInt8]?) throws -> String {
        guard let raw else { return unknown }
        let current = try field(step, raw)
        for state in step["states"]?.keys ?? [] where try stateValue(step, state) == current { return state }
        return unknown
    }

    /// Current state of a feature: the state every step is in; "mixed" when the steps are in different
    /// states; "unknown" when any step's value was not read or matches none of its states.
    static func featureState(_ variant: JSONValue, _ modules: Modules) throws -> String {
        let states = try steps(variant).map { try stepState($0, try raw(modules, address($0), did($0))) }
        if states.contains(unknown) || states.isEmpty { return unknown }
        return Set(states).count == 1 ? states[0] : mixed
    }

    struct PlanStep: Equatable {
        let module: String
        let did: String
        let old: [UInt8]
        let new: [UInt8]
        var changed: Bool { old != new }
    }

    /// What applying `target` would write, one entry per step in order. Only the bits under a step's mask
    /// change. Steps on the same value build on each other. Throws and returns nothing when any step cannot
    /// be computed: nothing is ever half-planned.
    static func featureApply(_ variant: JSONValue, _ modules: Modules, _ target: String) throws -> [PlanStep] {
        if hasUnresolved(variant) { throw Failure(code: "incomplete", detail: "the variant has parts that are not expressible as steps") }
        var working: [String: [UInt8]] = [:]
        var plan: [PlanStep] = []
        for step in steps(variant) {
            guard step["states"]?.has(target) == true else {
                throw Failure(code: "unknown_state", detail: "'\(target)' is not a state of the step on module \(address(step))")
            }
            let addr = address(step), id = did(step), key = addr + "/" + id
            var old = working[key]
            if old == nil { old = try raw(modules, addr, id) }
            guard let old else { throw Failure(code: "unreadable", detail: "module \(addr) DID \(id) was not read") }
            _ = try field(step, old)   // size checks
            let new: [UInt8]
            switch try stateValue(step, target) {
            case .whole(let value): new = value
            case .bits(let want):
                guard let m = mask(step), let index = step["byte"]?.integer else { throw Failure(code: "invalid") }
                var patched = old
                patched[index] = (old[index] & ~m) | want
                new = patched
            }
            guard new.count == old.count else {
                throw Failure(code: "length_mismatch", detail: "module \(addr) DID \(id): new value has another length")
            }
            working[key] = new
            plan.append(PlanStep(module: addr, did: id, old: old, new: new))
        }
        return plan
    }
}
