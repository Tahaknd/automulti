import Foundation

/// Which control units need the extra safety acknowledgement before a write: the ones where a wrong value
/// changes how the car brakes, steers, protects its occupants, drives or starts.
///
/// Decided by what the module does, per make (AUD-52) — not by a VW request id alone, which said nothing
/// about a BMW or about a car read through the generic scan:
/// - VW group: the request-id table (`VAGTools.safetyCriticalModules`, the desktop's list).
/// - BMW: the diagnostic address (`BMWScan`'s long-established addresses).
/// - any make: the legislated OBD addresses (7E0-7E7, the powertrain's emission ECUs), on a 29-bit bus the
///   SAE J2178 address ranges, and the name the module gives itself or the catalogue gives it.
/// - a module of another make that nobody can name counts as safety-relevant: not knowing what a control
///   unit does is no reason to write to it with less care.
///
/// The lists are compiled in on purpose, like every other write rule: a data file cannot lower this bar.
/// It only ever adds a confirmation; it never allows anything `WritePolicy` and the speed check refuse.
enum ModuleSafety {
    /// What the unit does, in the words the acknowledgement shows; nil when no extra one is needed.
    static func critical(_ module: VAGModuleResult) -> String? {
        if let bmw = module.bmw {
            return bmwAddresses[bmw.address] ?? named(module) ?? (BMWScan.typicalName(bmw.address, turkish: false) == nil ? unidentified : nil)
        }
        if module.vw || module.vagAddress != nil {
            return VAGTools.safetyCritical(module.req) ?? named(module)
        }
        return byAddress(module.req) ?? named(module) ?? (namesItself(module) ? nil : unidentified)
    }

    static let unidentified = "a control unit whose function is not known"

    /// BMW F/G-series diagnostic addresses with a safety function.
    static let bmwAddresses: [UInt8: String] = [
        0x01: "airbag (ACSM)", 0x12: "engine (DME)", 0x13: "engine (DME 2)", 0x18: "transmission (EGS)",
        0x29: "ABS / stability control (DSC)", 0x30: "power steering (EPS)",
        0x40: "body controller / start authorisation (BDC)", 0x5D: "driver assistance camera (KAFAS)",
    ]

    /// The function an address has on any make: the legislated OBD pairs on 11-bit CAN (7E0 the engine,
    /// 7E1 usually the transmission, 7E2-7E7 further emission-related powertrain ECUs), and on 29-bit CAN
    /// (`18DA<target>F1`) the target's SAE J2178 range.
    static func byAddress(_ request: String) -> String? {
        let id = request.uppercased()
        if id.count == 3, let n = Int(id, radix: 16) {
            switch n {
            case 0x7E0: return "engine"
            case 0x7E1: return "transmission"
            case 0x7E2...0x7E7: return "powertrain (OBD address)"
            default: return nil
            }
        }
        guard id.count == 8, id.hasPrefix("18DA"), id.hasSuffix("F1"),
              let target = Int(id.dropFirst(4).prefix(2), radix: 16) else { return nil }
        switch target {
        case 0x10...0x17: return "engine"
        case 0x18...0x1F: return "transmission"
        case 0x28...0x2F: return "brakes / ABS"
        case 0x30...0x37: return "steering"
        case 0x58...0x5F: return "airbag / restraints"
        default: return nil
        }
    }

    /// Whole words (short abbreviations) and word stems that name a safety function, in the languages a
    /// module or the catalogue may answer in (English, German, Turkish).
    private static let vocabulary: [(function: String, words: Set<String>, stems: [String])] = [
        ("airbag / restraints", ["srs", "acsm"], ["airbag", "restraint", "hava yast", "crash", "gurtstraff"]),
        ("brakes / ABS", ["abs", "esp", "esc", "dsc", "asr", "ebs"], ["brake", "brems", "fren", "stability", "stabilit"]),
        ("steering", ["eps"], ["steering", "lenk", "direksiyon"]),
        ("engine", ["ecm", "pcm", "dme", "dde"], ["engine", "motor"]),
        ("transmission", ["tcm", "egs", "dsg", "cvt"], ["transmission", "gearbox", "getriebe", "şanzıman", "sanziman"]),
        ("immobiliser / start authorisation", ["kessy", "cas"], ["immobil", "wegfahr", "keyless", "start authori"]),
        ("driver assistance", ["acc", "adas"], ["radar", "adaptive cruise", "front camera", "lane keep", "abstandsregel"]),
    ]

    /// The safety function named in a text, if any.
    static func function(named text: String) -> String? {
        let lower = text.lowercased()
        let words = Set(lower.split { !($0.isLetter || $0.isNumber) }.map(String.init))
        return vocabulary.first { entry in
            !entry.words.isDisjoint(with: words) || entry.stems.contains { lower.contains($0) }
        }?.function
    }

    private static func named(_ module: VAGModuleResult) -> String? {
        for text in [module.systemName, module.friendlyName, module.friendlyNameTR].compactMap({ $0 }) {
            if let found = function(named: text) { return found }
        }
        return nil
    }

    /// The module said what it is (F197), or the catalogue knows it by more than its address.
    private static func namesItself(_ module: VAGModuleResult) -> Bool {
        if let name = module.systemName, !name.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        return !module.friendlyName.hasPrefix("Address ")
    }
}
