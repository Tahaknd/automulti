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
    static let errorReplies = [
        "NO DATA", "CAN ERROR", "UNABLE TO CONNECT", "BUS INIT", "BUS BUSY", "BUS ERROR",
        "DATA ERROR", "FB ERROR", "LV RESET", "STOPPED", "BUFFER FULL", "ACT ALERT", "ERR",
    ]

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

    static func checkForErrors(_ lines: [String]) throws {
        if lines.isEmpty { throw ElmError.noData("empty reply") }
        let joined = lines.joined(separator: " ").uppercased()
        if joined.contains("NO DATA") { throw ElmError.noData("NO DATA") }
        if joined.trimmingCharacters(in: .whitespaces) == "?" {
            throw ElmError.adapter("adapter did not understand the command (?)")
        }
        for err in errorReplies where joined.contains(err) {
            throw ElmError.adapter("adapter reported: \(err)")
        }
    }

    private struct Assembly {
        var expected: Int
        var data: [UInt8]
        var nextSeq: Int
    }

    /// Reassembles ISO-TP frames per sending ECU from header-on, space-off ELM output.
    /// `extRx`: ISO 15765-2 extended addressing (BMW D-CAN) — every frame starts with the receiver's address
    /// byte (F1, the tester) before the PCI; it is dropped. No PCI starts with F, so the check is unambiguous.
    static func parseCanReply(_ lines: [String], headerLen: Int, extRx: UInt8? = nil) throws -> [EcuResponse] {
        try checkForErrors(lines)
        var singles: [EcuResponse] = []
        var pending: [String: Assembly] = [:]
        var order: [String] = []

        for raw in lines {
            let ln = raw.replacingOccurrences(of: " ", with: "")
            // Status text we do not interpret, e.g. adapter banners.
            guard ln.count >= headerLen + 2, Bytes.isHex(ln) else { continue }
            let header = String(ln.prefix(headerLen)).uppercased()
            let body = String(ln.dropFirst(headerLen))
            guard body.count % 2 == 0, var frame = Bytes.fromHex(body), !frame.isEmpty else { continue }
            if let extRx, frame.count > 1, frame[0] == extRx { frame.removeFirst() }

            let pci = frame[0] >> 4
            if pci == 0x0 {
                let length = Int(frame[0] & 0x0f)
                let end = min(1 + length, frame.count)
                singles.append(EcuResponse(source: header, payload: Array(frame[1..<max(1, end)])))
            } else if pci == 0x1 {
                guard frame.count >= 2 else { continue }
                let length = (Int(frame[0] & 0x0f) << 8) | Int(frame[1])
                pending[header] = Assembly(expected: length, data: Array(frame.dropFirst(2)), nextSeq: 1)
                order.append(header)
            } else if pci == 0x2, var asm = pending[header] {
                guard Int(frame[0] & 0x0f) == asm.nextSeq % 16 else {
                    throw ElmError.adapter("ISO-TP sequence error from \(header)")
                }
                asm.nextSeq += 1
                asm.data.append(contentsOf: frame.dropFirst(1))
                pending[header] = asm
            }
        }

        var multi: [EcuResponse] = []
        for h in order {
            guard let asm = pending[h] else { continue }
            guard asm.data.count >= asm.expected else {
                throw ElmError.adapter("incomplete multi-frame response from \(h)")
            }
            multi.append(EcuResponse(source: h, payload: Array(asm.data.prefix(asm.expected))))
        }
        return singles + multi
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
