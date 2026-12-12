import Foundation

/// The app's side of the named coding features: the catalogue as shipped, the format check the app repeats
/// before it acts on an entry, the car in the shape the reference wants, and — for one feature and one car —
/// availability with its reason, the current state, and the writes a target state needs. Pure; the desktop's
/// `services/features.py`. Writing is not here: `CarOps` turns a plan into gated, journalled, verified writes.
enum FeatureEngine {
    static let categories = ["comfort", "lighting", "driver_assistance", "infotainment", "instrument", "locking", "other"]

    // MARK: - Catalogue

    struct Catalog {
        let brand: String
        let features: [JSONValue]
        let sources: JSONValue?

        static let empty = Catalog(brand: "vag", features: [], sources: nil)

        func feature(_ id: String) -> JSONValue? { features.first { $0["id"]?.string == id } }
    }

    static func decode(_ data: Data, brand: String = "vag") -> Catalog {
        guard let doc = try? JSONValue.parse(data), doc["kind"]?.string == "coding_features",
              doc["schema"]?.integer == DataPackage.supportedSchema else { return .empty }
        return Catalog(brand: brand, features: doc["features"]?.array ?? [], sources: doc["sources"])
    }

    private static let lock = NSLock()
    private static var loaded: [String: Catalog] = [:]

    /// The brand's catalogue from the data package the app carries; an empty one when the package has none.
    static func catalog(_ brand: String = "vag", package: DataPackage = .bundled) -> Catalog {
        lock.lock(); defer { lock.unlock() }
        let key = "\(brand)|\(package.root?.path ?? "")"
        if let c = loaded[key] { return c }
        var out = Catalog.empty
        if let root = package.root, let data = try? Data(contentsOf: root.appendingPathComponent("brands/\(brand)/features.json")) {
            out = decode(data, brand: brand)
        }
        loaded[key] = out
        return out
    }

    // MARK: - The format, enforced
    //
    // The package's validator checks the catalogue when it is built. The app checks again what it is about to
    // act on: a step can only ever become `2E 0600` with bits changed under a mask, or `2E <adaptation DID>` —
    // never an identification DID, never another service, session or login, whatever a catalogue file says.

    static let stepKeys: Set<String> = ["module", "match", "kind", "did", "byte", "mask", "states", "length"]
    static let moduleKeys: Set<String> = ["vag_address", "name", "name_tr"]
    static let matchKeys: Set<String> = ["part_number_prefix", "coding_length", "system_name_contains"]
    /// A step on one of these VW-group addresses makes the feature high risk, whatever its `risk` says.
    static let safetyAddresses: Set<String> = ["01", "02", "03", "05", "13", "15", "23", "2B", "44", "A5"]
    static let maxAdaptationLength = 64

    private static func upperHex(_ text: String, count: Int? = nil) -> Bool {
        !text.isEmpty && (count == nil || text.count == count) && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x46).contains($0) }
    }

    private static func maskLiteral(_ value: JSONValue?) -> UInt8? {
        guard let text = value?.string, text.count == 4, text.hasPrefix("0x"), upperHex(String(text.dropFirst(2)), count: 2) else { return nil }
        return UInt8(text.dropFirst(2), radix: 16)
    }

    /// Why a step is outside the `coding_features` format (empty: it is inside).
    static func stepProblems(_ step: JSONValue) -> [String] {
        guard let st = step.object else { return ["a step is not an object"] }
        var out = Set(st.keys).subtracting(stepKeys).sorted().map { "unknown key '\($0)'" }
        let module = step["module"]
        if module?.object == nil || !Set(module!.keys).isSubset(of: moduleKeys)
            || !(module?["vag_address"]?.string.map { upperHex($0, count: 2) } ?? false) {
            out.append("module must be {vag_address (2 hex digits), name, name_tr}")
        }
        if let match = step["match"], match.object == nil || !Set(match.keys).isSubset(of: matchKeys) {
            out.append("match has unknown keys")
        }
        let kind = step["kind"]?.string
        let did = step["did"]?.string
        let masked = step.has("mask") || step.has("byte")
        if kind != "coding_bits" && kind != "adaptation" { out.append("kind '\(kind ?? "")' does not exist") }
        if let did, upperHex(did, count: 4) {
            if kind == "coding_bits", did != FeatureRef.codingDID { out.append("a coding_bits step is always DID 0600") }
            if kind == "adaptation", did == FeatureRef.codingDID || did.hasPrefix("F1") {
                out.append("an adaptation step never addresses \(did) (the coding / identification)")
            }
        } else {
            out.append("did must be 4 upper-case hex digits")
        }
        if kind == "coding_bits", !masked { out.append("a coding_bits step needs byte and mask") }
        let length = step["length"]?.integer
        if kind == "adaptation", !(length.map { (1...maxAdaptationLength).contains($0) } ?? false) {
            out.append("an adaptation step needs its length in bytes")
        }
        if kind == "coding_bits", step.has("length") { out.append("length belongs to adaptation steps") }
        var mask: UInt8 = 0
        if masked {
            if let m = maskLiteral(step["mask"]), m != 0 { mask = m } else {
                out.append("mask must be 0x + two upper-case hex digits, not zero")
            }
            if let index = step["byte"]?.integer, index >= 0, length.map({ index < $0 }) ?? true {} else {
                out.append("byte must be an index inside the value")
            }
        }
        guard let states = step["states"]?.object, states.count >= 2 else { return out + ["states needs at least two entries"] }
        if states.keys.contains(FeatureRef.mixed) || states.keys.contains(FeatureRef.unknown) {
            out.append("mixed / unknown are results, not state names")
        }
        for (name, value) in states.pairs {
            if masked {
                if let v = maskLiteral(value) {
                    if v & ~mask != 0 { out.append("state '\(name)' sets bits outside the mask") }
                } else {
                    out.append("state '\(name)' must be 0x + two hex digits")
                }
            } else if !(value.string.map { upperHex($0) && $0.count % 2 == 0 && (length == nil || $0.count == 2 * length!) } ?? false) {
                out.append("state '\(name)' must be exactly the value's length in upper-case hex")
            }
        }
        if Set(states.pairs.map { $0.1.string ?? "?" }).count != states.count { out.append("two states have the same value") }
        return out
    }

    /// Format problems of one catalogue feature, over all its variants.
    static func featureProblems(_ feature: JSONValue) -> [String] {
        guard let variants = feature["variants"]?.array, !variants.isEmpty else { return ["no variants"] }
        var out: [String] = []
        for (vi, variant) in variants.enumerated() {
            guard let steps = variant["steps"]?.array, !steps.isEmpty else { out.append("variant \(vi): no steps"); continue }
            if let sfd = variant["sfd"], !["not_required", "required", "unknown"].contains(sfd.string ?? "") {
                out.append("variant \(vi): sfd")
            }
            let rule = variant["applies_to"]
            if rule?.object == nil || !(rule!.has("platform") || rule!.has("vin_chassis")) {
                out.append("variant \(vi): applies_to needs a platform or a chassis code")
            }
            var keys = Set<Set<String>>()
            for (si, step) in steps.enumerated() {
                let problems = stepProblems(step)
                out += problems.map { "variant \(vi) step \(si): \($0)" }
                if problems.isEmpty { keys.insert(Set(step["states"]?.keys ?? [])) }
            }
            if keys.count > 1 { out.append("variant \(vi): the steps do not have the same states") }
        }
        return out
    }

    /// A step of any variant addresses one of the VW-group safety-relevant modules.
    static func touchesSafetyModule(_ feature: JSONValue) -> Bool {
        (feature["variants"]?.array ?? []).contains { FeatureRef.steps($0).contains { safetyAddresses.contains(FeatureRef.address($0)) } }
    }

    static func catalogProblems(_ catalog: Catalog) -> [String] {
        var out: [String] = []
        for f in catalog.features {
            let id = f["id"]?.string ?? "?"
            let problems = featureProblems(f)
            out += problems.map { "\(id): \($0)" }
            if problems.isEmpty, f["risk"]?.string != "high", touchesSafetyModule(f) {
                out.append("\(id): a step addresses a safety-relevant module, so the risk must be high")
            }
        }
        return out
    }

    /// The risk the app goes by: high when a safety-relevant module is involved, else the entry's own.
    static func risk(_ feature: JSONValue) -> String {
        touchesSafetyModule(feature) ? "high" : (feature["risk"]?.string ?? "medium")
    }

    // MARK: - The car

    /// One control unit as the scan (or a backup read by this app) saw it.
    struct Module: Equatable {
        var req: String
        var resp: String
        var vagAddress: String?
        var name: String?
        var nameTR: String?
        var partNumber: String?
        var systemName: String?
        var software: String?
        /// `22 0600` answered `7F 22 31`.
        var codingLocked = false
        /// As the scan / backup read it, hex (spaces allowed).
        var codingHex: String?
    }

    struct Car: Equatable {
        var vin: String?
        var modelYear: Int?
        var modules: [Module] = []
        /// Request id → the module's label: a write was refused there with NRC 33 / 31 on this connection.
        var locked: Set<String> = []
        /// False: no module scan or backup of this car yet.
        var scanned = true

        func module(_ vagAddress: String) -> Module? {
            modules.first { ($0.vagAddress ?? "").uppercased() == vagAddress.uppercased() }
        }
    }

    struct ValueKey: Hashable {
        let req: String
        let did: String
        init(_ req: String, _ did: String) { self.req = req.uppercased(); self.did = did.uppercased() }
    }

    /// What a `22` gave on this connection.
    enum ReadValue: Equatable {
        case bytes([UInt8])
        case unreadable(String)

        var data: [UInt8]? { if case .bytes(let b) = self { return b }; return nil }
    }

    typealias Values = [ValueKey: ReadValue]

    /// Platform words looked for in what the modules say about themselves (F197).
    static let platformTokens: [(String, String)] = [
        ("MQB EVO", "MQB_EVO"), ("MQBEVO", "MQB_EVO"), ("MQB37W", "MQB_EVO"), ("MQB", "MQB"), ("MLBEVO", "MLB_EVO"),
        ("MLB EVO", "MLB_EVO"), ("MLB", "MLB"), ("MEB", "MEB"), ("PQ35", "PQ35"), ("PQ25", "PQ25"), ("PQ46", "PQ46"),
    ]
    /// When several tags fit, the newest generation counts.
    static let platformOrder = ["MQB_EVO", "MLB_EVO", "MEB", "MQB", "MLB"]

    /// VIN chassis code (positions 7–8) → platform tags, from the VIN table and the label packs' chassis
    /// lists. Read from the app's resources on first use; a test hands in what it read from the source tree.
    static var chassisPlatforms: [String: Set<String>] = bundledChassisPlatforms()

    static func chassisPlatforms(vinTable: Data?, labelPacks: Data?) -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        if let vinTable, let doc = try? JSONValue.parse(vinTable), let models = doc["models"]?.object {
            for (code, model) in models.pairs {
                if let p = model["platform"]?.string, !p.isEmpty { out[code.uppercased(), default: []].insert(p.uppercased()) }
            }
        }
        if let labelPacks, let doc = try? JSONValue.parse(labelPacks) {
            for pack in doc["packs"]?.array ?? [] {
                guard let p = pack["platform"]?.string, !p.isEmpty else { continue }
                for code in pack["chassisCodes"]?.strings ?? [] { out[code.uppercased(), default: []].insert(p.uppercased()) }
            }
        }
        return out
    }

    private static func bundledChassisPlatforms() -> [String: Set<String>] {
        func data(_ name: String) -> Data? { Bundle.main.url(forResource: name, withExtension: "json").flatMap { try? Data(contentsOf: $0) } }
        return chassisPlatforms(vinTable: data("vag-vin"), labelPacks: data("vag-label-packs"))
    }

    static func chassis(_ vin: String?) -> String? {
        let v = (vin ?? "").trimmingCharacters(in: .whitespaces).uppercased()
        return v.count == 17 ? String(Array(v)[6...7]) : nil
    }

    /// Platform tags for the car. Sources, none of them a guess from the model year: the chassis code in the
    /// VIN and what the modules call themselves. `PQ25_T51` also yields its family `PQ25`; `MQB_EVO` does
    /// not imply `MQB` (another coding layout).
    static func platformTags(_ car: Car) -> Set<String> {
        var tags = Set<String>()
        if let code = chassis(car.vin) { tags.formUnion(chassisPlatforms[code] ?? []) }
        for m in car.modules {
            let text = "\(m.systemName ?? "") \(m.name ?? "")".uppercased()
            if let hit = platformTokens.first(where: { text.contains($0.0) }) { tags.insert(hit.1) }
        }
        for tag in tags where tag.contains("_") && !tag.hasSuffix("_EVO") {
            tags.insert(String(tag.split(separator: "_")[0]))
        }
        if tags.contains("MQB_EVO") { tags.remove("MQB") }
        return tags
    }

    static func platform(_ car: Car) -> String? {
        let tags = platformTags(car)
        return platformOrder.first { tags.contains($0) } ?? tags.min()
    }

    static func refCar(_ car: Car) -> FeatureRef.Car {
        FeatureRef.Car(platform: platform(car), vinChassis: chassis(car.vin), modelYear: car.modelYear)
    }

    /// The scanned modules by VAG address, each with the values read from it. The coding comes from `values`
    /// (read on this connection) or else from what the scan / backup stored.
    static func refModules(_ car: Car, _ values: Values) -> FeatureRef.Modules {
        var out: FeatureRef.Modules = [:]
        for m in car.modules {
            let addr = (m.vagAddress ?? "").uppercased()
            guard !addr.isEmpty, out[addr] == nil else { continue }
            var entry = FeatureRef.Module(partNumber: m.partNumber, systemName: m.systemName)
            if let hex = m.codingHex, let b = FeatureRef.bytes(hex) {
                entry.values[FeatureRef.codingDID] = .some(FeatureRef.hex(b))
            } else if m.codingLocked {
                entry.values[FeatureRef.codingDID] = .some(nil)
            }
            for (key, value) in values where key.req == m.req.uppercased() {
                entry.values[key.did] = .some(value.data.map(FeatureRef.hex))
            }
            out[addr] = entry
        }
        return out
    }

    static func applyingVariants(_ feature: JSONValue, _ car: Car) -> [JSONValue] {
        let c = refCar(car)
        return (feature["variants"]?.array ?? []).filter { FeatureRef.applies($0, c) }
    }

    static func selectedVariant(_ feature: JSONValue, _ car: Car, _ values: Values) -> JSONValue? {
        let sel = FeatureRef.selectVariant(feature, refCar(car), refModules(car, values))
        return sel.variant.flatMap { feature["variants"]?.array?[$0] }
    }

    // MARK: - Evaluation

    struct ModuleLabel: Equatable {
        let address: String
        let name: String
        let nameTR: String

        var text: String { "\(AppLanguage.pick(name, nameTR)) (\(address))" }
    }

    /// Why a feature has no active control, kept as facts; the screen puts them into plain words.
    enum Reason: Equatable {
        case notApplicable
        case noScan
        case moduleMissing([ModuleLabel])
        /// A write was refused there earlier on this connection.
        case refusedThisSession([ModuleLabel])
        case sfd
        case unreadable([ModuleLabel])
        /// Parts of the procedure the app cannot do (English, Turkish).
        case incomplete([String], [String])
        case layout([LayoutProblem])
        case badEntry(String)
    }

    enum LayoutProblem: Equatable {
        case partNumber(ModuleLabel, String?)
        case codingLength(ModuleLabel, have: Int, want: Int)
        case systemName(ModuleLabel, String?)
        case valueSize(ModuleLabel)
    }

    struct StepRow: Equatable {
        let label: ModuleLabel
        let kind: String
        let did: String
        let byte: Int?
        let mask: UInt8?
        var req: String?
        var resp: String?
        var value: [UInt8]?
        var state: String?
    }

    struct Row: Equatable, Identifiable {
        let id: String
        var name = ""
        var nameTR = ""
        var summary = ""
        var summaryTR = ""
        var category = "other"
        var risk = "medium"
        var confidence = "low"
        var notes: String?
        var hardware: [String] = []
        var hardwareTR: [String] = []
        var requiresNotes: String?
        var requiresNotesTR: String?
        var states: [String] = []
        var stateNames: [String: String] = [:]
        var stateNamesTR: [String: String] = [:]
        var aliases: [String] = []
        var availability = FeatureRef.Availability.notApplicable
        var reason: Reason?
        /// A state name, `mixed`, `unknown`, or nil when it is not to be shown.
        var state: String?
        /// Available, but a value was not read yet: it is read before anything is offered to be written.
        var needsRead = false
        var sfd: String?
        var steps: [StepRow] = []

        var isSwitch: Bool { Set(states) == ["on", "off"] }
        var title: String { AppLanguage.pick(name, nameTR) }
        var detail: String { AppLanguage.pick(summary, summaryTR) }
        func stateTitle(_ state: String) -> String? {
            AppLanguage.isTurkish ? (stateNamesTR[state] ?? stateNames[state]) : stateNames[state]
        }
    }

    private static func label(_ step: JSONValue) -> ModuleLabel {
        let name = step["module"]?["name"]?.string ?? "control unit"
        return ModuleLabel(address: FeatureRef.address(step), name: name, nameTR: step["module"]?["name_tr"]?.string ?? name)
    }

    private static func strings(_ v: JSONValue?) -> [String: String] {
        var out: [String: String] = [:]
        for (k, x) in v?.object?.pairs ?? [] { if let s = x.string { out[k] = s } }
        return out
    }

    /// The catalogue fields the screen shows. A variant can carry its own confidence and notes.
    static func row(_ feature: JSONValue, variant: JSONValue? = nil) -> Row {
        var r = Row(id: feature["id"]?.string ?? "?")
        r.name = feature["name"]?.string ?? r.id
        r.nameTR = feature["name_tr"]?.string ?? r.name
        r.summary = feature["description"]?.string ?? ""
        r.summaryTR = feature["description_tr"]?.string ?? r.summary
        let category = feature["category"]?.string ?? "other"
        r.category = categories.contains(category) ? category : "other"
        r.risk = feature["variants"]?.array != nil && featureProblems(feature).isEmpty ? risk(feature) : (feature["risk"]?.string ?? "medium")
        r.confidence = variant?["confidence"]?.string ?? feature["confidence"]?.string ?? "low"
        r.notes = variant?["notes"]?.string ?? feature["notes"]?.string
        r.hardware = feature["requires"]?["hardware"]?.strings ?? []
        r.hardwareTR = feature["requires"]?["hardware_tr"]?.strings ?? r.hardware
        r.requiresNotes = feature["requires"]?["notes"]?.string
        r.requiresNotesTR = feature["requires"]?["notes_tr"]?.string ?? r.requiresNotes
        r.states = feature["variants"]?.array?.first?["steps"]?.array?.first?["states"]?.keys ?? []
        r.stateNames = strings(feature["state_names"])
        r.stateNamesTR = strings(feature["state_names_tr"])
        r.aliases = feature["aliases"]?.strings ?? []
        return r
    }

    private static func matchProblem(_ step: JSONValue, _ module: FeatureRef.Module, _ label: ModuleLabel) -> LayoutProblem? {
        if FeatureRef.stepMatches(step, module) { return nil }
        let rule = step["match"]
        if let prefixes = rule?["part_number_prefix"] {
            let only = JSONValue.obj(["match": .obj(["part_number_prefix": prefixes])])
            if !FeatureRef.stepMatches(only, module) { return .partNumber(label, module.partNumber) }
        }
        if let want = rule?["coding_length"]?.integer {
            guard let coding = module.value(FeatureRef.codingDID) else { return nil }   // reported as not read, not as a layout problem
            if coding.count != 2 * want { return .codingLength(label, have: coding.count / 2, want: want) }
        }
        return .systemName(label, module.systemName)
    }

    /// Availability, reason and current state of one feature for `car`. `values` holds what was read from the
    /// car on this connection. A value nobody tried to read yet leaves the feature `available` with state
    /// `unknown` and `needsRead`.
    static func evaluate(_ feature: JSONValue, _ car: Car, _ values: Values) -> Row {
        let problems = featureProblems(feature)
        if let first = problems.first {
            // Not a control, whatever else is true: the entry is outside the format the app is willing to write.
            var bad = Row(id: feature["id"]?.string ?? "?")
            bad.name = feature["name"]?.string ?? bad.id
            bad.nameTR = feature["name_tr"]?.string ?? bad.name
            bad.availability = .unknownLayout
            bad.reason = .badEntry(first)
            return bad
        }
        let md = refModules(car, values)
        let sel = FeatureRef.selectVariant(feature, refCar(car), md)
        let variant = sel.variant.flatMap { feature["variants"]?.array?[$0] }
        var out = row(feature, variant: variant)
        guard let variant else {
            out.availability = .notApplicable
            out.reason = .notApplicable
            return out
        }
        out.sfd = variant["sfd"]?.string ?? "unknown"
        let unresolved = variant["unresolved"]?.array ?? []
        guard car.scanned else {
            out.availability = .moduleMissing
            out.reason = .noScan
            return out
        }
        var missing: [ModuleLabel] = [], refused: [ModuleLabel] = [], unreadable: [ModuleLabel] = []
        var layout: [LayoutProblem] = []
        var unread = false
        for step in FeatureRef.steps(variant) {
            let addr = FeatureRef.address(step), did = FeatureRef.did(step).uppercased(), lbl = label(step)
            var r = StepRow(label: lbl, kind: step["kind"]?.string ?? "", did: did, byte: step["byte"]?.integer, mask: FeatureRef.mask(step))
            defer { out.steps.append(r) }
            guard let module = car.module(addr), let entry = md[addr] else {
                if !missing.contains(lbl) { missing.append(lbl) }
                continue
            }
            r.req = module.req
            r.resp = module.resp
            if car.locked.contains(module.req.uppercased()), !refused.contains(lbl) { refused.append(lbl) }
            if let known = entry.values[did] {
                if let hex = known, let raw = FeatureRef.bytes(hex) {
                    r.value = raw
                    if let s = try? FeatureRef.stepState(step, raw) { r.state = s == FeatureRef.unknown ? nil : s }
                    else { layout.append(.valueSize(lbl)) }
                } else if !unreadable.contains(lbl) {
                    unreadable.append(lbl)
                }
            } else {
                unread = true
            }
            if let problem = matchProblem(step, entry, lbl) { layout.append(problem) }
        }
        let state = try? FeatureRef.featureState(variant, md)
        out.availability = sel.availability
        if sel.availability == .moduleMissing {
            out.reason = .moduleMissing(missing)
            return out
        }
        if !refused.isEmpty {
            out.availability = .locked
            out.reason = .refusedThisSession(refused)
            out.state = state
            return out
        }
        if sel.availability == .locked {
            if variant["sfd"]?.string == "required" {
                out.reason = .sfd
            } else if !unreadable.isEmpty || !unread {
                out.reason = .unreadable(unreadable)
            } else {   // nobody tried to read it yet: not locked, just not read
                out.availability = .available
                out.state = FeatureRef.unknown
                out.needsRead = true
            }
            return out
        }
        if sel.availability == .unknownLayout {
            let en = unresolved.compactMap { $0["what"]?.string }, tr = unresolved.compactMap { $0["what_tr"]?.string }
            out.reason = en.isEmpty ? .layout(layout) : .incomplete(en, tr.count == en.count ? tr : en)
            out.state = state
            return out
        }
        out.state = state
        return out
    }

    // MARK: - Planning

    /// One write a feature (or a restore, or an undo) needs: the whole new value of one DID of one module.
    struct PlannedWrite: Equatable {
        var req: String
        var resp: String
        var vagAddress: String?
        var moduleName: String?
        var moduleNameTR: String?
        /// Four upper-case hex digits.
        var did: String
        var old: [UInt8]
        var new: [UInt8]
        /// What it is for, in the words of the confirmation.
        var what: [String] = []

        var kind: String { did == FeatureRef.codingDID ? "coding" : "adaptation" }
        var didNumber: UInt16 { UInt16(did, radix: 16) ?? 0 }
    }

    enum PlanError: LocalizedError, Equatable {
        case notAvailable(FeatureRef.Availability)
        case needsRead
        case unknownState(String)
        case unreadable
        case lengthMismatch
        case incomplete
        case foreignBits
        case other(String)

        var errorDescription: String? {
            switch self {
            case .notAvailable: return String(localized: "FEATURE_PLAN_NOT_AVAILABLE")
            case .needsRead: return String(localized: "FEATURE_PLAN_NEEDS_READ")
            case .unknownState(let s): return String(format: String(localized: "FEATURE_PLAN_UNKNOWN_STATE"), s)
            case .unreadable: return String(localized: "FEATURE_PLAN_UNREADABLE")
            case .lengthMismatch: return String(localized: "FEATURE_PLAN_LENGTH")
            case .incomplete: return String(localized: "FEATURE_PLAN_INCOMPLETE")
            case .foreignBits: return String(localized: "FEATURE_PLAN_FOREIGN_BITS")
            case .other(let s): return s
            }
        }
    }

    /// Which bits of a step, in words that fit both languages: `coding · byte 1 · bit 0`.
    static func describe(_ step: JSONValue) -> String {
        let place = step["kind"]?.string == "coding_bits" ? "0600" : FeatureRef.did(step).uppercased()
        guard let mask = FeatureRef.mask(step), let byte = step["byte"]?.integer else { return place }
        let bits = (0..<8).filter { mask >> UInt8($0) & 1 == 1 }.map(String.init).joined(separator: "/")
        return "\(place) · byte \(byte) · bit \(bits)"
    }

    /// The writes that put `feature` into `state`, in step order. Steps on the same value become one write. A
    /// value that is already right yields no write. Throws unless the feature is available and every step's
    /// current value was read: nothing is ever half-planned.
    static func planWrites(_ feature: JSONValue, _ car: Car, _ values: Values, state: String) throws -> [PlannedWrite] {
        let ev = evaluate(feature, car, values)
        guard ev.availability == .available else { throw PlanError.notAvailable(ev.availability) }
        if ev.needsRead { throw PlanError.needsRead }
        let md = refModules(car, values)
        guard let variant = selectedVariant(feature, car, values) else { throw PlanError.notAvailable(.notApplicable) }
        let plan: [FeatureRef.PlanStep]
        do {
            plan = try FeatureRef.featureApply(variant, md, state)
        } catch let e as FeatureRef.Failure {
            switch e.code {
            case "unknown_state": throw PlanError.unknownState(state)
            case "unreadable": throw PlanError.unreadable
            case "length_mismatch": throw PlanError.lengthMismatch
            case "incomplete": throw PlanError.incomplete
            default: throw PlanError.other(e.code)
            }
        }
        var order: [ValueKey] = []
        var writes: [ValueKey: PlannedWrite] = [:]
        var allowed: [ValueKey: [UInt8]] = [:]   // the bits the steps on a value may change
        for (step, p) in zip(FeatureRef.steps(variant), plan) {
            guard let module = car.module(p.module) else { throw PlanError.notAvailable(.moduleMissing) }
            let key = ValueKey(module.req, p.did)
            if writes[key] == nil {
                order.append(key)
                let lbl = label(step)
                writes[key] = PlannedWrite(req: module.req.uppercased(), resp: module.resp.uppercased(), vagAddress: module.vagAddress,
                                           moduleName: lbl.name, moduleNameTR: lbl.nameTR, did: key.did, old: p.old, new: p.old)
                allowed[key] = [UInt8](repeating: 0, count: p.old.count)
            }
            writes[key]!.new = p.new
            if let mask = FeatureRef.mask(step), let byte = step["byte"]?.integer, byte < allowed[key]!.count {
                allowed[key]![byte] |= mask
            } else if !step.has("mask") {
                allowed[key] = [UInt8](repeating: 0xFF, count: allowed[key]!.count)
            }
            if p.changed {
                let from = (try? FeatureRef.stepState(step, p.old)) ?? FeatureRef.unknown
                writes[key]!.what.append("\(describe(step)): \(from) → \(state)")
            }
        }
        // The invariant of this file, checked on the very bytes that would be written.
        for key in order {
            let w = writes[key]!, mask = allowed[key]!
            guard w.new.count == w.old.count, mask.count == w.old.count,
                  !zip(zip(w.old, w.new), mask).contains(where: { ($0.0.0 ^ $0.0.1) & ~$0.1 != 0 }) else { throw PlanError.foreignBits }
        }
        return order.compactMap { writes[$0] }.filter { $0.new != $0.old }
    }

    /// VAG address → adaptation DIDs any feature step reads there (what a backup also saves).
    static func stepDIDs(_ catalog: Catalog) -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        for f in catalog.features where featureProblems(f).isEmpty {
            for v in f["variants"]?.array ?? [] {
                for st in FeatureRef.steps(v) where st["kind"]?.string == "adaptation" {
                    out[FeatureRef.address(st), default: []].insert(FeatureRef.did(st).uppercased())
                }
            }
        }
        return out
    }
}
