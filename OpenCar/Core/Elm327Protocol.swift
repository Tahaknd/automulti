/// ELM327/STN command-interface parsing.
///
/// The ELM327 is a *command interpreter*: we send AT commands and hex request strings, it answers with text.
/// We configure `ATE0` (no echo), `ATS0` (no spaces), `ATH1` (headers on), and do the ISO 15765-2 (ISO-TP)
/// reassembly ourselves so that every frame is attributed to its sending ECU.
///
/// Only CAN protocols (ELM protocol numbers 6-9) are supported in this release.
/// Port of opencar/core/protocols/elm327.ts, which is itself a port of the desktop engine. Kept line-for-line
/// comparable so a reply that decodes on the laptop decodes here.
import Foundation

/// One ECU's answer to one request, after ISO-TP reassembly.
struct EcuResponse: Equatable {
    let source: String
    let payload: [UInt8]
}

enum ElmError: LocalizedError {
    /// The vehicle did not answer. Normal for unsupported PIDs — not a failure.
    case noData(String)
    case adapter(String)
    /// An adapter error string the data package's table recognises (`elm327/errors.json`).
    case reported(ElmFault)

    var errorDescription: String? {
        switch self {
        case .noData(let m): return m
        case .adapter(let m): return m
        case .reported(let f): return "\(f.meaning) [\(f.key)]"
        }
    }

    /// The text to show or log, whichever kind of failure it is. Nil for plain silence.
    var adapterMessage: String? {
        switch self {
        case .noData: return nil
        case .adapter(let m): return m
        case .reported: return errorDescription
        }
    }
}

enum Elm327 {
    /// ELM protocol number -> (description, header length in hex characters)
    static let canProtocols: [Character: (String, Int)] = [
        "6": ("ISO 15765-4 CAN (11 bit, 500 kbaud)", 3),
        "7": ("ISO 15765-4 CAN (29 bit, 500 kbaud)", 8),
        "8": ("ISO 15765-4 CAN (11 bit, 250 kbaud)", 3),
        "9": ("ISO 15765-4 CAN (29 bit, 250 kbaud)", 8),
    ]

    /// Splits a raw reply (up to the '>' prompt) into meaningful lines.
    static func cleanLines(_ text: String) -> [String] {
        text.replacingOccurrences(of: ">", with: "")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { ln in
                !ln.isEmpty
                    && !["OK", "SEARCHING..."].contains(ln.uppercased())
                    && !ln.hasPrefix("BUS INIT")
            }
    }

    /// Parses an `ATRV` reply such as `12.6V`.
    static func parseVoltage(_ text: String) -> Double? {
        for ln in cleanLines(text) {
            var s = ln.uppercased()
            if s.hasSuffix("V") { s.removeLast() }
            if let v = Double(s.trimmingCharacters(in: .whitespaces)) { return v }
        }
        return nil
    }

    /// Parses `ATDPN` (e.g. `A6` = automatic, currently 6).
    static func parseProtocolNumber(_ text: String) -> Character? {
        for raw in cleanLines(text) {
            let ln = raw.uppercased().drop(while: { $0 == "A" })
            if let first = ln.first, "0123456789ABC".contains(first) { return first }
        }
        return nil
    }
}
