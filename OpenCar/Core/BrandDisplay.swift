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
