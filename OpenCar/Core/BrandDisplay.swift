import Foundation

/// What the brand-module screen and the monitor-test list show, worked out apart from SwiftUI so it can
/// be tested.
enum BrandDisplay {
    struct Row: Identifiable, Equatable {
        let id: String
        let label: String
        let value: String
        /// The request and the ECU, e.g. `22 F4 0D · ecm`.
        let source: String
    }

    static func source(_ parameter: BrandParameter) -> String {
        let bytes = Bytes.fromHex(parameter.request) ?? []
        let spaced = bytes.map { Bytes.hx(Int($0)) }.joined(separator: " ")
        return "\(spaced.isEmpty ? parameter.request : spaced) · \(parameter.ecu)"
    }

    /// One row per decoded field of every parameter that answered, in file order. A parameter with one
    /// field is named by the parameter; with several, by the parameter and the field.
    static func rows(_ module: BrandModule, outcomes: [String: BrandRead.Outcome]) -> [Row] {
        var out: [Row] = []
        for parameter in module.parameters {
            guard case .values(let values)? = outcomes[parameter.key] else { continue }
            let name = AppLanguage.pick(parameter.name, parameter.nameTR)
            for value in values {
                let field = parameter.fields.first { $0.key == value.key }
                let fieldName = field.map { AppLanguage.pick($0.name, $0.nameTR) }
                let label = values.count > 1 && fieldName != nil && fieldName != name ? "\(name) · \(fieldName!)" : name
                out.append(Row(id: "\(parameter.key).\(value.key)", label: label, value: DecodedText.value(value),
                               source: source(parameter)))
            }
        }
        return out
    }

    /// Parameters that were asked and gave no value: silent, refused (with the ECU's reason), unreadable,
    /// or answered with nothing the fields could be read from.
    static func unanswered(_ module: BrandModule, outcomes: [String: BrandRead.Outcome]) -> [Row] {
        module.parameters.compactMap { parameter in
            let text: String
            switch outcomes[parameter.key] {
            case .none: return nil
            case .values(let values)?:
                guard values.isEmpty else { return nil }
                text = String(localized: "BRAND_ROW_EMPTY")
            case .silent?: text = String(localized: "BRAND_ROW_SILENT")
            case .refused(let nrc)?: text = OBD.nrcLabel(nrc)
            case .unreadable(let why)?: text = why
            }
            return Row(id: parameter.key, label: AppLanguage.pick(parameter.name, parameter.nameTR), value: text,
                       source: source(parameter))
        }
    }

    // MARK: The list of modules

    struct Group: Identifiable, Equatable {
        /// The brand key (`vag`).
        let id: String
        /// `VAG`, `HYUNDAI / KIA`.
        let title: String
        let entries: [BrandIndexEntry]
    }

    /// The modules of a vehicle by brand, in package order. One vehicle usually has several: the
    /// hand-made file for its platform and the share-alike packs of its make.
    static func groups(_ entries: [BrandIndexEntry]) -> [Group] {
        var order: [String] = []
        var byBrand: [String: [BrandIndexEntry]] = [:]
        for entry in entries {
            if byBrand[entry.brand] == nil { order.append(entry.brand) }
            byBrand[entry.brand, default: []].append(entry)
        }
        return order.map { Group(id: $0, title: $0.uppercased().replacingOccurrences(of: "_", with: " / "), entries: byBrand[$0] ?? []) }
    }

    // MARK: Large modules: one row at a time, categories, search

    /// The decoded fields of one parameter, labelled as in `rows`. Empty when it gave no value.
    static func lines(_ parameter: BrandParameter, outcome: BrandRead.Outcome?) -> [Row] {
        guard case .values(let values)? = outcome else { return [] }
        let name = AppLanguage.pick(parameter.name, parameter.nameTR)
        return values.map { value in
            let field = parameter.fields.first { $0.key == value.key }
            let fieldName = field.map { AppLanguage.pick($0.name, $0.nameTR) }
            let label = values.count > 1 && fieldName != nil && fieldName != name ? "\(name) · \(fieldName!)" : (fieldName ?? name)
            return Row(id: "\(parameter.key).\(value.key)", label: label, value: DecodedText.value(value), source: source(parameter))
        }
    }

    /// What to say about a row that has no value to show: what the ECU answered, or why it was not
    /// asked. Nil for a row that has a value, and for one nobody has asked yet.
    static func remark(outcome: BrandRead.Outcome?, skip: BrandRead.Skip?) -> String? {
        switch outcome {
        case .values(let values)?: return values.isEmpty ? String(localized: "BRAND_ROW_EMPTY") : nil
        case .silent?: return String(localized: "BRAND_ROW_SILENT")
        case .refused(let nrc)?: return OBD.nrcLabel(nrc)
        case .unreadable(let why)?: return why
        case .none: return skip.map(text)
        }
    }

    /// The model and year note of a row (`Audi A3, Audi Q2 · 2019-`), nil for a row that is for every car.
    static func scope(_ parameter: BrandParameter) -> String? {
        var parts: [String] = []
        if !parameter.models.isEmpty {
            let shown = parameter.models.prefix(3).joined(separator: ", ")
            parts.append(parameter.models.count > 3 ? "\(shown) +\(parameter.models.count - 3)" : shown)
        }
        if let years = parameter.years, !years.isEmpty { parts.append(years) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The key rows without a category are listed under.
    static let uncategorised = "other"

    struct Category: Identifiable, Equatable {
        let id: String
        let name: String
        let count: Int
    }

    /// The categories of a list of rows, largest first.
    static func categories(_ parameters: [BrandParameter]) -> [Category] {
        var counts: [String: Int] = [:]
        for parameter in parameters { counts[parameter.category ?? uncategorised, default: 0] += 1 }
        return counts.map { Category(id: $0.key, name: categoryName($0.key), count: $0.value) }
            .sorted { ($1.count, $0.id) < ($0.count, $1.id) }
    }

    /// Category keys as the package writes them, with a Turkish name; a key not listed is shown as written.
    static let categoryNames: [String: (en: String, tr: String)] = [
        "engine": ("Engine", "Motor"), "battery": ("Battery", "Batarya"), "transmission": ("Transmission", "Şanzıman"),
        "movement": ("Movement", "Hareket"), "tires": ("Tyres", "Lastikler"), "fuel": ("Fuel", "Yakıt"),
        "trips": ("Trips", "Yolculuk"), "climate": ("Climate", "Klima"), "control": ("Controls", "Kumandalar"),
        "drivetrain": ("Drivetrain", "Aktarma"), "ecu": ("Control unit", "Kontrol ünitesi"),
        "cruise_control": ("Cruise control", "Hız sabitleyici"), "lights": ("Lights", "Aydınlatma"), "doors": ("Doors", "Kapılar"),
        "electrical": ("Electrical", "Elektrik"), "emissions": ("Emissions", "Emisyon"), "seatbelts": ("Seat belts", "Emniyet kemerleri"),
        "orientation": ("Orientation", "Yönelim"), "stats": ("Statistics", "İstatistik"), "dtcs": ("Fault codes", "Arıza kodları"),
        "brakes": ("Brakes", "Frenler"), "details": ("Details", "Ayrıntılar"), "fluids": ("Fluids", "Sıvılar"), "gps": ("GPS", "GPS"),
        "windows": ("Windows", "Camlar"), "clocks": ("Clocks", "Saatler"), "identification": ("Identification", "Kimlik"),
        "charging": ("Charging", "Şarj"), "battery_cells": ("Battery cells", "Batarya hücreleri"), "vehicle": ("Vehicle", "Araç"),
        "tyres": ("Tyres", "Lastikler"), "tpms": ("Tyre pressure", "Lastik basıncı"), "other": ("Other", "Diğer"),
    ]

    static func categoryName(_ key: String) -> String {
        if let known = categoryNames[key] { return AppLanguage.pick(known.en, known.tr) }
        return key.replacingOccurrences(of: "_", with: " ").capitalized
    }

    /// Whether a row answers a search: every word typed must be in its names, its key, its request,
    /// its ECU or one of its field names.
    static func matches(_ parameter: BrandParameter, search: String) -> Bool {
        let words = search.lowercased().split(separator: " ")
        if words.isEmpty { return true }
        var hay = [parameter.name, parameter.nameTR ?? "", parameter.key, parameter.request, parameter.ecu].joined(separator: " ")
        for field in parameter.fields { hay += " \(field.name) \(field.nameTR ?? "") \(field.unit ?? "")" }
        let text = hay.lowercased()
        return words.allSatisfy { text.contains($0) }
    }

    /// The rows of a module the screen lists: for this vehicle unless `allModels`, in one category
    /// unless nil, answering the search. File order.
    static func shown(_ module: BrandModule, vehicle: BrandApplies.Vehicle, allModels: Bool, category: String?,
                      search: String) -> [BrandParameter] {
        module.parameters.filter { parameter in
            (allModels || BrandApplies.applies(parameter, to: vehicle))
                && (category == nil || (parameter.category ?? uncategorised) == category)
                && matches(parameter, search: search)
        }
    }

    struct Reason: Identifiable, Equatable {
        let id: String
        let text: String
        let count: Int
    }

    /// The text of one skip reason, in the app's language.
    static func text(_ skip: BrandRead.Skip) -> String {
        let base = String(localized: String.LocalizationValue(skip.stringKey))
        switch skip {
        case .bus(let bus): return "\(base) (\(bus))"
        case .idWidth(let needs): return "\(base) (\(needs) bit)"
        case .invalidRequest(let why): return "\(base) (\(why))"
        case .unknownECU(let key): return "\(base) (\(key))"
        default: return base
        }
    }

    /// The skipped rows grouped by reason, most frequent first.
    static func skipReasons(_ skipped: [String: BrandRead.Skip]) -> [Reason] {
        var counts: [String: Int] = [:]
        for skip in skipped.values { counts[text(skip), default: 0] += 1 }
        return counts.map { Reason(id: $0.key, text: $0.key, count: $0.value) }
            .sorted { ($1.count, $0.text) < ($0.count, $1.text) }
    }
}
