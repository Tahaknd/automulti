import Foundation

/// How serious a fault code is: Critical / Warning / Info for every J2012-shaped code.
///
/// No per-code guidance is bundled in this app, so the level is the estimate by system: the first range rule
/// the code falls in. The table is a verbatim copy of the desktop engine's `knowledge/dtc_severity_rules.json`
/// (version 2026.12.19); `DTCSeverityTests` pins a few rows of it. A code no rule covers (the
/// manufacturer powertrain range P1xxx, for one) stays unrated rather than guessed.
enum DTCSeverity: String, Equatable, CaseIterable {
    case critical, warning, info, unrated

    static let rulesVersion = "2026.12.19"

    struct Rule {
        let letter: Character
        let from: Int
        let to: Int
        let level: DTCSeverity
        let system: String
    }

    static let rules: [Rule] = [
        .init(letter: "P", from: 0x0016, to: 0x0019, level: .critical, system: "timing"),
        .init(letter: "P", from: 0x0217, to: 0x0219, level: .critical, system: "overheat_overspeed"),
        .init(letter: "P", from: 0x0234, to: 0x0234, level: .critical, system: "turbo_overboost"),
        .init(letter: "P", from: 0x0300, to: 0x0312, level: .critical, system: "misfire"),
        .init(letter: "P", from: 0x0520, to: 0x0524, level: .critical, system: "oil_pressure"),
        .init(letter: "P", from: 0x0335, to: 0x0349, level: .critical, system: "crank_cam_sensor"),
        .init(letter: "P", from: 0x0600, to: 0x0606, level: .critical, system: "ecu_internal"),
        .init(letter: "P", from: 0x0A00, to: 0x0AFF, level: .critical, system: "hybrid_high_voltage"),
        .init(letter: "P", from: 0x0700, to: 0x0700, level: .warning, system: "transmission"),
        .init(letter: "P", from: 0x0010, to: 0x0015, level: .warning, system: "vvt"),
        .init(letter: "P", from: 0x0020, to: 0x0099, level: .warning, system: "vvt_o2_heater"),
        .init(letter: "P", from: 0x0100, to: 0x0199, level: .warning, system: "air_fuel"),
        .init(letter: "P", from: 0x0200, to: 0x0299, level: .warning, system: "injection_turbo"),
        .init(letter: "P", from: 0x0313, to: 0x0334, level: .warning, system: "ignition_knock"),
        .init(letter: "P", from: 0x0350, to: 0x0399, level: .warning, system: "ignition"),
        .init(letter: "P", from: 0x0400, to: 0x0439, level: .warning, system: "egr_catalyst"),
        .init(letter: "P", from: 0x0440, to: 0x0499, level: .info, system: "evap"),
        .init(letter: "P", from: 0x0500, to: 0x0599, level: .info, system: "speed_idle_aux"),
        .init(letter: "P", from: 0x0607, to: 0x06FF, level: .warning, system: "ecu_outputs"),
        .init(letter: "P", from: 0x0701, to: 0x09FF, level: .warning, system: "transmission"),
        .init(letter: "P", from: 0x2000, to: 0x20FF, level: .warning, system: "aftertreatment"),
        .init(letter: "P", from: 0x2100, to: 0x21FF, level: .critical, system: "throttle_actuator"),
        .init(letter: "P", from: 0x2200, to: 0x2FFF, level: .warning, system: "powertrain"),
        .init(letter: "P", from: 0x3000, to: 0x3FFF, level: .warning, system: "powertrain"),
        .init(letter: "P", from: 0x0000, to: 0x0009, level: .warning, system: "fuel_volume"),
        .init(letter: "B", from: 0x0000, to: 0x00FF, level: .critical, system: "airbag"),
        .init(letter: "B", from: 0x0100, to: 0x3FFF, level: .info, system: "body"),
        .init(letter: "C", from: 0x0000, to: 0x3FFF, level: .warning, system: "chassis_abs"),
        .init(letter: "U", from: 0x0000, to: 0x3FFF, level: .warning, system: "network"),
    ]

    /// The level and the system it was estimated from. `P0171-1C`: the UDS suffix is ignored.
    static func of(_ code: String) -> (level: DTCSeverity, system: String?) {
        let base = code.uppercased().split(separator: "-").first.map(String.init) ?? ""
        guard base.count == 5, let letter = base.first, "PBCU".contains(letter),
              let n = Int(base.dropFirst(), radix: 16) else { return (.unrated, nil) }
        for r in rules where r.letter == letter && r.from <= n && n <= r.to { return (r.level, r.system) }
        return (.unrated, nil)
    }

    /// Sort key: critical first.
    var rank: Int { [.critical: 0, .warning: 1, .info: 2, .unrated: 3][self] ?? 3 }

    var labelKey: String {
        switch self {
        case .critical: return "DTC_SEVERITY_CRITICAL"
        case .warning: return "DTC_SEVERITY_WARNING"
        case .info: return "DTC_SEVERITY_INFO"
        case .unrated: return "DTC_SEVERITY_UNRATED"
        }
    }

    /// A web search for the code (and the make, when known): the person's own research, opened in Safari.
    static func searchURL(code: String, make: String? = nil, title: String? = nil) -> URL? {
        let base = code.split(separator: "-").first.map(String.init) ?? code
        let q = [base, make, title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        var c = URLComponents(string: "https://www.google.com/search")!
        c.queryItems = [URLQueryItem(name: "q", value: q)]
        return c.url
    }
}
