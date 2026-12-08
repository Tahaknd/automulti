/// Takes the vehicle's serial number out of adapter traffic before any of it leaves the phone.
///
/// A VIN is seventeen characters, and they are not equally sensitive. The first eleven say who built the
/// car, what it is, the model year and the plant: that is what makes a shared session worth anything, and
/// it is sent as `vin_prefix`. The last six are the serial number, and the serial is what turns "a 2019
/// Duster" into "this Duster". The full VIN goes to the server in exactly one field, `vehicle.vin`, where it
/// is keyed-hashed and dropped (see `docs/data-sharing.md` in the website repository); everywhere else the
/// serial must already be gone when the payload is written.
///
/// Traffic is where it hides. The VIN request is answered in hex, so the serial is in the raw reply even
/// though nobody typed it, and this app writes a VIN-derived tag into its own info lines. Two passes:
///
/// 1. Every reply to a VIN request (`0902`, `09 02`, UDS `22F190`) is replaced by `[redacted:vin]`. The line
///    and its timestamp stay, because "the car answered the VIN request, and when" is itself data.
/// 2. Belt and braces: the serial is searched for in every line as ASCII, as contiguous hex and as
///    space-separated hex, and masked with `*` or `XX`.
///
/// Pass 2 cannot see a serial that an ISO-TP reply split across two CAN frames, because the next frame's
/// header and sequence byte sit between its bytes. That is what pass 1 is for, and why pass 1 does not
/// depend on knowing the VIN: a car whose VIN failed the shape check still had its reply redacted.
///
/// Pure: no I/O, no globals, the same input gives the same output, so it can be tested on its own.
import Foundation

enum VINRedaction {
    static let redacted = "[redacted:vin]"

    /// Characters 12–17 of a seventeen-character VIN, uppercased. Nil for anything that is not that shape,
    /// in which case there is no serial to look for and only pass 1 applies.
    static func serial(of vin: String?) -> String? {
        guard let vin else { return nil }
        let v = vin.trimmingCharacters(in: .whitespaces).uppercased()
        guard v.count == 17, v.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return String(v.suffix(6))
    }

    /// The first eleven characters: maker, descriptor, check digit, model year, plant.
    static func prefix(of vin: String?) -> String? {
        guard let vin else { return nil }
        let v = vin.trimmingCharacters(in: .whitespaces).uppercased()
        guard v.count >= 11 else { return nil }
        return String(v.prefix(11))
    }

    /// Whether a transmitted command asks for the VIN. Spaces and case do not matter, and a trailing
    /// single hex digit is allowed because an ELM327 accepts an expected-reply count after the request
    /// (`09021`).
    static func isVINRequest(_ text: String) -> Bool {
        let n = normalised(text)
        for request in ["0902", "22F190"] where n.hasPrefix(request) {
            let rest = n.dropFirst(request.count)
            if rest.isEmpty { return true }
            if rest.count == 1, rest.allSatisfy(\.isHexDigit) { return true }
        }
        return false
    }

    /// Whether a received line looks like a VIN answer on its own: the positive reply to 09 02 (`49 02`)
    /// or to UDS 22 F190 (`62 F1 90`). Only used for replies whose request is not in the log — the log is
    /// a ring buffer, so on a long session the request can have scrolled off while its reply is still the
    /// first line. Not used anywhere else, because `4902` can turn up inside unrelated hex by chance.
    static func looksLikeVINReply(_ text: String) -> Bool {
        let n = normalised(text)
        return n.contains("4902") || n.contains("62F190")
    }

    /// Masks the VIN's serial (characters 12–17) wherever it appears in one free-text field — as ASCII, as
    /// contiguous hex and as space-separated hex. For the VAG module fields (`coding`, `system_name`, …)
    /// that are built outside the traffic log but can still carry the serial: a module's coding or declared
    /// name may embed it. Returns the text unchanged when the VIN is not a 17-character shape, so there is
    /// no serial to look for. The whole VIN itself never reaches a module field — it is dropped, not masked.
    static func maskSerial(in text: String, vin: String?) -> String {
        guard let serial = serial(of: vin) else { return text }
        return Masks(serial: serial).apply(to: text, freeText: false)
    }

    /// Both passes over a session's traffic. `vin` is what the vehicle reported, if anything.
    static func sanitize(_ lines: [SharePayload.TrafficLine], vin: String?) -> [SharePayload.TrafficLine] {
        let serial = serial(of: vin)
        let masks = serial.map(Masks.init)
        var afterVINRequest = false
        var seenTx = false

        return lines.map { line in
            var out = line
            switch line.dir {
            case "tx":
                seenTx = true
                afterVINRequest = isVINRequest(line.text)
            case "rx":
                // Every reply until the next request belongs to this request: a multi-ECU car answers once
                // per ECU, and an adapter may split one answer over several reads.
                if afterVINRequest || (!seenTx && looksLikeVINReply(line.text)) {
                    out.text = redacted
                    return out
                }
            default:
                break
            }
            if let masks { out.text = masks.apply(to: out.text, freeText: line.dir != "tx" && line.dir != "rx") }
            return out
        }
    }

    /// Precompiled once per session rather than per line: a session can hold a hundred thousand lines.
    private struct Masks {
        let ascii: NSRegularExpression
        let hex: NSRegularExpression
        /// The app's own lines name an unnamed car by the last four characters of its VIN
        /// (`VehicleRecord.shortTag`). Four of the six serial digits is most of the serial, so in the
        /// app's own prose those go too. Not applied to tx/rx, where four digits in a row are often just
        /// a reading.
        let tail: NSRegularExpression

        init(serial: String) {
            let escaped = NSRegularExpression.escapedPattern(for: serial)
            ascii = try! NSRegularExpression(pattern: escaped, options: [.caseInsensitive])
            // Each ASCII character as two hex digits, with at most one space between pairs, so one pattern
            // matches "313233343536" and "31 32 33 34 35 36" alike.
            let pairs = serial.utf8.map { String(format: "%02X", $0) }
            hex = try! NSRegularExpression(pattern: pairs.joined(separator: " ?"), options: [.caseInsensitive])
            let tailText = NSRegularExpression.escapedPattern(for: String(serial.suffix(4)))
            tail = try! NSRegularExpression(pattern: tailText, options: [.caseInsensitive])
        }

        func apply(to text: String, freeText: Bool) -> String {
            // Hex first: masking the ASCII form first could break up a hex run that happened to contain it.
            var s = replace(hex, in: text) { match in
                String(match.map { $0 == " " ? " " : "X" })
            }
            s = replace(ascii, in: s) { String(repeating: "*", count: $0.count) }
            if freeText { s = replace(tail, in: s) { String(repeating: "*", count: $0.count) } }
            return s
        }

        private func replace(_ re: NSRegularExpression, in text: String,
                             with make: (String) -> String) -> String {
            let ns = text as NSString
            let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { return text }
            let out = NSMutableString(string: text)
            // Back to front, so earlier ranges stay valid as later ones are rewritten.
            for m in matches.reversed() {
                out.replaceCharacters(in: m.range, with: make(ns.substring(with: m.range)))
            }
            return out as String
        }
    }

    private static func normalised(_ text: String) -> String {
        text.uppercased().filter { !$0.isWhitespace }
    }
}
