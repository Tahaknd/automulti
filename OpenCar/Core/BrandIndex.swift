import Foundation

/// One line of the brand index: what the app needs to know about a brand file without decoding its rows.
///
/// The package's brand files are about 7.5 MB of JSON, fourteen of them share-alike packs of several
/// hundred rows each. Listing the modules for a vehicle needs the title, the VIN prefixes, the standing
/// and the licence of each — not seven thousand formulas. So the list is made from this index, and a
/// module's rows are decoded only when its screen is opened (`DataPackage.brandModule(id:)`).
struct BrandIndexEntry: Codable, Equatable, Identifiable, BrandSelectable {
    /// Path inside the package, e.g. `brands/vag/obdb_vag_engine.json`.
    let path: String
    /// The manifest's SHA-256 of the file this entry was made from: a cached entry is only as good as that.
    let sha: String
    let brand: String
    let module: String?
    let title: String
    /// `verified` or `community`.
    let status: String
    /// The file's own licence where it is not the package's (`CC-BY-SA-4.0`).
    let license: String?
    /// The source and licence line shown with the module, e.g. `CC-BY-SA-4.0 — OBDb contributors`.
    let credit: String
    let makes: [String]
    let wmi: [String]
    let appliesTo: String?
    let ecuCount: Int
    let parameterCount: Int

    var id: String { BrandModule.id(path: path) }
    var isCommunity: Bool { status != "verified" }
    /// Control units and no parameters: an address table, not something to read (`renault/can_ecus`).
    var isAddressingTable: Bool { parameterCount == 0 }
    func matches(vin: String?) -> Bool { BrandSelection.matches(vin: vin, wmi: wmi) }
}

/// The top of a brand file. The two long lists are counted, not decoded.
struct BrandHeader: Decodable {
    struct Source: Decodable {
        let name: String?
        let license: String?
    }

    /// A JSON array of which only the length is wanted.
    struct Counted: Decodable {
        let count: Int
        private struct Skip: Decodable {}

        init(from decoder: Decoder) throws {
            var list = try decoder.unkeyedContainer()
            if let known = list.count {
                count = known
            } else {
                var n = 0
                while !list.isAtEnd { _ = try list.decode(Skip.self); n += 1 }
                count = n
            }
        }
    }

    let schema: Int
    let title: String?
    let brand: String
    let module: String?
    let status: String
    let makes: [String]
    let wmi: [String]
    let appliesTo: String?
    let license: String?
    let sources: [String: Source]
    let ecus: Counted
    let parameters: Counted

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        schema = try c.decode(Int.self, forKey: AnyKey("schema"))
        title = c.optionalString("title")
        brand = try c.string("brand")
        module = c.optionalString("module")
        status = try c.string("status")
        makes = (try? c.decodeIfPresent([String].self, forKey: AnyKey("makes"))) ?? []
        wmi = ((try? c.decodeIfPresent([String].self, forKey: AnyKey("wmi"))) ?? []).map { $0.uppercased() }
        appliesTo = c.optionalString("applies_to")
        license = c.optionalString("license")
        sources = (try? c.decodeIfPresent([String: Source].self, forKey: AnyKey("sources"))) ?? [:]
        ecus = try c.decode(Counted.self, forKey: AnyKey("ecus"))
        parameters = try c.decode(Counted.self, forKey: AnyKey("parameters"))
    }

    func entry(path: String, sha: String) -> BrandIndexEntry {
        BrandIndexEntry(path: path, sha: sha, brand: brand, module: module, title: title ?? BrandModule.id(path: path),
                        status: status, license: license, credit: BrandCredit.line(license: license, sources: sources),
                        makes: makes, wmi: wmi, appliesTo: appliesTo, ecuCount: ecus.count, parameterCount: parameters.count)
    }
}

/// The source and licence line of a module, made from the file's own `license` and `sources`.
enum BrandCredit {
    /// Who a source is, without the file and commit the package records after the name:
    /// `OBDb contributors, Audi (signalsets/v3/default.json) at commit …` → `OBDb contributors`.
    static func holder(_ name: String) -> String {
        var text = name
        for cut in [" at commit", ", ", " ("] {
            if let range = text.range(of: cut) { text = String(text[..<range.lowerBound]) }
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// `CC-BY-SA-4.0 — OBDb contributors` for a share-alike pack; for the other files the licences and
    /// names of their sources, in the order of the source keys (`MIT — evDash, Open Vehicle Monitoring System 3`).
    static func line(license: String?, sources: [String: BrandHeader.Source]) -> String {
        let ordered = sources.keys.sorted().compactMap { sources[$0] }
        var holders: [String] = []
        var licences: [String] = []
        for source in ordered {
            if let name = source.name.map(holder), !name.isEmpty, !holders.contains(name) { holders.append(name) }
            if let licence = source.license, !licence.isEmpty, !licences.contains(licence) { licences.append(licence) }
        }
        let licence = license ?? licences.joined(separator: " / ")
        let who = holders.joined(separator: ", ")
        if licence.isEmpty { return who }
        return who.isEmpty ? licence : "\(licence) — \(who)"
    }
}

/// The index as it is kept on disk between starts.
struct BrandIndexCache: Codable, Equatable {
    /// The package version the index was made from; the cache file is named after it as well.
    let version: String
    /// Every brand file the manifest listed when the index was made, with its hash. A cache is used only
    /// when this is exactly what the manifest lists now, so a re-synced package of the same version
    /// (it happens while the package is being worked on) is indexed again.
    let files: [String: String]
    let entries: [BrandIndexEntry]
    /// Files that were left out, and why.
    let notes: [String]

    static func fileName(version: String) -> String {
        let safe = version.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" }
        return "brand-index-\(String(safe)).json"
    }
}

// MARK: - Which rows are for this vehicle

/// A share-alike pack covers a whole make: a row may carry the models it was found in and the model
/// years it is for. Rows that carry neither are for every car of the make.
enum BrandApplies {
    struct Vehicle: Equatable {
        var make: String?
        var model: String?
        var year: Int?

        /// Whether anything is known that a row could be held against.
        var narrows: Bool { year != nil || !(model ?? "").isEmpty }
    }

    /// Whether `text` (`2019-`, `-2018`, `2015-2017`, `2016`, or several of those separated by commas)
    /// includes the year. Text that does not read as years excludes nothing.
    static func years(_ text: String?, include year: Int) -> Bool {
        guard let text, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return true }
        var understood = false
        for part in text.split(separator: ",") {
            let item = part.trimmingCharacters(in: .whitespaces)
            let range: ClosedRange<Int>
            if item.hasPrefix("-"), let to = Int(item.dropFirst()) {
                range = Int.min...to
            } else if item.hasSuffix("-"), let from = Int(item.dropLast()) {
                range = from...Int.max
            } else if let single = Int(item) {
                range = single...single
            } else {
                let ends = item.split(separator: "-").map { Int($0.trimmingCharacters(in: .whitespaces)) }
                guard ends.count == 2, let from = ends[0], let to = ends[1], from <= to else { return true }
                range = from...to
            }
            understood = true
            if range.contains(year) { return true }
        }
        return !understood
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    private static func contains(_ long: [String], _ short: [String]) -> Bool {
        guard !short.isEmpty, short.count <= long.count else { return false }
        return (0...(long.count - short.count)).contains { Array(long[$0..<($0 + short.count)]) == short }
    }

    /// Whether one of the row's models is the vehicle's. Generous on purpose: `A3` is taken to be in
    /// `Audi A3` and in `Audi A3 e tron`, because hiding a row that does apply is worse than showing
    /// one that does not. An empty list is every model.
    static func models(_ models: [String], include model: String, make: String? = nil) -> Bool {
        if models.isEmpty { return true }
        var wanted = words(model)
        let makeWords = make.map(words) ?? []
        if !makeWords.isEmpty, wanted.count > makeWords.count, Array(wanted.prefix(makeWords.count)) == makeWords {
            wanted.removeFirst(makeWords.count)
        }
        // Nothing but the make is known: that is not a model, and excludes nothing.
        if wanted.isEmpty || wanted == makeWords { return true }
        return models.contains { candidate in
            var have = words(candidate)
            // `Audi A3` against an `A3 Sportback` of the make Audi: the make is not part of the model.
            if !makeWords.isEmpty, have.count > makeWords.count, Array(have.prefix(makeWords.count)) == makeWords {
                have.removeFirst(makeWords.count)
            }
            return contains(have, wanted) || contains(wanted, have)
        }
    }

    static func applies(_ parameter: BrandParameter, to vehicle: Vehicle) -> Bool {
        if let year = vehicle.year, !years(parameter.years, include: year) { return false }
        if let model = vehicle.model, !model.isEmpty, !models(parameter.models, include: model, make: vehicle.make) { return false }
        return true
    }
}

// MARK: - Reading a large module in runs

/// A module of a thousand rows is never read whole over a Bluetooth adapter. The person picks a category
/// or rows; what they picked is asked in runs of at most `cap` rows, and the next run starts only when
/// they say so. Two things are remembered for as long as the connection lasts, so that no run pays for
/// them twice: control units that answer nothing, and rows this vehicle said it does not have.
enum BrandRun {
    /// The most rows one run asks. At the adapter's usual pace that is a few seconds; if every row
    /// times out, well under a minute.
    static let cap = 40
    /// Rows asked of a control unit that has never answered before it is left alone.
    static let silenceLimit = 3
    /// Negative answers that mean "this control unit has no such row": serviceNotSupported,
    /// subFunctionNotSupported, requestOutOfRange. Others (conditions, security, session) may pass.
    static let absentNRCs: Set<UInt8> = [0x11, 0x12, 0x31]

    struct Memory: Equatable {
        /// Module id → rows the vehicle does not have (`7F .. 31`, or no data from a unit that does answer).
        var notOnVehicle: [String: Set<String>] = [:]
        /// Control units (`tx/rx`) that have answered something.
        var heard: Set<String> = []
        /// Control unit → rows asked without any answer, while it has never been heard.
        var silences: [String: Int] = [:]

        static func unit(_ ecu: BrandRead.ECUPlan) -> String { "\(ecu.tx)/\(ecu.rx)" }

        func isSilent(_ ecu: BrandRead.ECUPlan) -> Bool {
            let unit = Memory.unit(ecu)
            return !heard.contains(unit) && silences[unit, default: 0] >= BrandRun.silenceLimit
        }

        var isEmpty: Bool { notOnVehicle.isEmpty && silences.isEmpty }

        /// Forgets what was learned about one module's rows and every silent unit, so they are asked
        /// again (the ignition may have been off).
        mutating func forget(module: String) {
            notOnVehicle[module] = nil
            silences = [:]
        }
    }

    struct Result: Equatable {
        /// Parameter key → what came back.
        var outcomes: [String: BrandRead.Outcome] = [:]
        /// Parameter key → why it was not asked.
        var skipped: [String: BrandRead.Skip] = [:]
        /// ECUs that refused the extended session their rows need.
        var sessionRefused: Set<String> = []
        var at = Date()
    }

    /// Cuts a plan down to one run: at most `cap` rows, none for a unit known to be silent, none the
    /// vehicle already said it does not have. `later` is what was left for the next run, in plan order.
    static func take(_ plan: BrandRead.Plan, module: String, memory: Memory, cap: Int = BrandRun.cap)
        -> (now: BrandRead.Plan, later: [String]) {
        var now = BrandRead.Plan(ecus: [], skipped: plan.skipped)
        var later: [String] = []
        var taken = 0
        let absent = memory.notOnVehicle[module] ?? []
        for ecu in plan.ecus {
            if memory.isSilent(ecu) {
                for step in ecu.steps + ecu.extendedSteps { now.skipped[step.parameter] = .ecuSilent }
                continue
            }
            var mine = BrandRead.ECUPlan(ecu: ecu.ecu, tx: ecu.tx, rx: ecu.rx)
            func sort(_ steps: [BrandRead.Step]) -> [BrandRead.Step] {
                var kept: [BrandRead.Step] = []
                for step in steps {
                    if absent.contains(step.parameter) {
                        now.skipped[step.parameter] = .notOnThisVehicle
                    } else if taken < cap {
                        kept.append(step)
                        taken += 1
                    } else {
                        later.append(step.parameter)
                    }
                }
                return kept
            }
            mine.steps = sort(ecu.steps)
            mine.extendedSteps = sort(ecu.extendedSteps)
            if !mine.steps.isEmpty || !mine.extendedSteps.isEmpty { now.ecus.append(mine) }
        }
        return (now, later)
    }

    /// Takes what one control unit answered into the result and the memory. `answers` holds an entry
    /// for every row that was asked (nil = no answer); a row without an entry was not asked. Returns
    /// the rows that were not asked and still should be: the run was stopped before it reached them.
    static func fold(_ ecu: BrandRead.ECUPlan, answers: [String: [UInt8]?], sessionRefused: Bool,
                     blocked: Stationary.Verdict?, cancelled: Bool, module: BrandModule,
                     result: inout Result, memory: inout Memory) -> [String] {
        let unit = Memory.unit(ecu)
        let all = ecu.steps + ecu.extendedSteps
        let heardNow = all.contains { step in
            if case .some(.some(let bytes)) = answers[step.parameter] { return !bytes.isEmpty }
            return false
        }
        if heardNow {
            memory.heard.insert(unit)
            memory.silences[unit] = nil
        }
        if sessionRefused { result.sessionRefused.insert(ecu.ecu) }
        let extended = Set(ecu.extendedSteps.map(\.parameter))
        var left: [String] = []
        for step in all {
            let key = step.parameter
            guard let parameter = module.parameter(key) else { continue }
            if let answer = answers[key] {
                let outcome = BrandRead.decode(parameter, request: step.request, response: answer)
                result.outcomes[key] = outcome
                result.skipped[key] = nil
                switch outcome {
                case .refused(let nrc) where absentNRCs.contains(nrc):
                    memory.notOnVehicle[module.id, default: []].insert(key)
                case .silent:
                    // No data from a unit that answers its other rows: the row is not there. From a unit
                    // that has never answered, it says nothing about the row.
                    if heardNow {
                        memory.notOnVehicle[module.id, default: []].insert(key)
                    } else if !memory.heard.contains(unit) {
                        memory.silences[unit, default: 0] += 1
                    }
                default: break
                }
            } else if extended.contains(key), let blocked {
                // Not asked because the vehicle was moving, or would not say: that reason, not silence.
                result.skipped[key] = blocked == .unknown ? .speedUnknown : .vehicleMoving
            } else if cancelled {
                left.append(key)
            } else if extended.contains(key), sessionRefused {
                result.outcomes[key] = .silent
            } else if !memory.heard.contains(unit) {
                result.skipped[key] = .ecuSilent
            } else {
                left.append(key)
            }
        }
        return left
    }
}
