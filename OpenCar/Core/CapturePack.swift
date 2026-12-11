/// Packs the raw adapter traffic into the share payload's `capture` blob: JSON Lines, gzipped, base64, and
/// capped at 1.5 MiB gzipped. Pure — no I/O, no globals — so the cap, the middle cut and the per-line
/// scrubbing can be tested on their own. See `docs/data-sharing.md` §5 and the desktop's `capture_blob`.
///
/// What reaches here has already had the VIN handled the v1 way (`VINRedaction.sanitize`: a VIN reply becomes
/// `[redacted:vin]`, the serial masked) — the raw capture is exactly the place a VIN cannot be split
/// reliably, so the serial is never kept even as a prefix. This step additionally removes the local
/// identifiers that only describe the phone and its surroundings: Bluetooth peripheral UUIDs, MAC and IP
/// addresses, the adapter's advertised name and the car's nickname.
import Foundation

enum CapturePack {
    /// The gzip budget for one session's capture.
    static let defaultCap = 1536 * 1024

    private nonisolated(unsafe) static let uuidRE = try! NSRegularExpression(
        pattern: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}")
    private nonisolated(unsafe) static let macRE = try! NSRegularExpression(
        pattern: "([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}")
    private nonisolated(unsafe) static let ipRE = try! NSRegularExpression(
        pattern: "\\b((25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])\\.){3}(25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])\\b")

    /// Removes the local identifiers from one already-VIN-sanitised line. `names` are exact strings to blank
    /// (the adapter's advertised name, the car's nickname); the Wi-Fi host is passed in `names` too.
    static func scrubIdentifiers(_ text: String, names: [String]) -> String {
        var s = text
        // Names first: an adapter name may itself contain hex that the MAC/UUID passes would mangle.
        for name in names where !name.isEmpty {
            s = s.replacingOccurrences(of: name, with: "[name]")
        }
        s = replace(uuidRE, in: s, with: "[uuid]")
        s = replace(macRE, in: s, with: "[mac]")
        s = replace(ipRE, in: s, with: "[ip]")
        return s
    }

    private static func replace(_ re: NSRegularExpression, in text: String, with repl: String) -> String {
        let ns = text as NSString
        return re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: repl)
    }

    struct Line { var t: Double?; var dir: String; var data: String }

    /// Builds the capped blob. Returns nil only when there is nothing to send (no lines) or gzip fails.
    static func pack(_ lines: [Line], cap: Int = defaultCap) -> SharePayload.CaptureBlob? {
        guard !lines.isEmpty else { return nil }
        let total = lines.count

        // The whole thing, if it fits.
        if let gz = gzip(render(lines)), gz.count <= cap {
            return blob(gz, total: total, sent: total, truncated: false)
        }

        // Binary-search the largest kept count whose blob (with the middle marker) fits.
        var lo = 0, hi = total - 1, best = -1, bestGz: Data? = nil
        while lo <= hi {
            let n = (lo + hi) / 2
            guard let gz = gzip(render(withMarker(lines, keep: n))) else { hi = n - 1; continue }
            if gz.count <= cap { best = n; bestGz = gz; lo = n + 1 } else { hi = n - 1 }
        }
        guard best >= 0, let gz = bestGz else { return nil }
        return blob(gz, total: total, sent: best, truncated: true)
    }

    /// Keeps `keep` lines (half from the front, half from the back) with a marker line in the middle.
    private static func withMarker(_ lines: [Line], keep n: Int) -> [Line] {
        let head = (n + 1) / 2
        let tail = n - head
        let omitted = lines.count - n
        let marker = Line(t: nil, dir: "info", data: "[truncated: \(omitted) lines omitted]")
        return Array(lines.prefix(head)) + [marker] + Array(lines.suffix(tail))
    }

    private static func blob(_ gz: Data, total: Int, sent: Int, truncated: Bool) -> SharePayload.CaptureBlob {
        SharePayload.CaptureBlob(linesTotal: total, linesSent: sent, truncated: truncated,
                                 bytesGz: gz.count, data: gz.base64EncodedString())
    }

    private static func gzip(_ text: String) -> Data? { Gzip.compress(Data(text.utf8)) }

    /// The JSON Lines body: one compact JSON object per line, newline-separated.
    static func render(_ lines: [Line]) -> String {
        var out = ""
        out.reserveCapacity(lines.count * 48)
        for line in lines {
            out += "{\"t\":"
            out += line.t.map(number) ?? "null"
            out += ",\"dir\":"
            out += jsonString(line.dir)
            out += ",\"data\":"
            out += jsonString(line.data)
            out += "}\n"
        }
        return out
    }

    private static func number(_ d: Double) -> String {
        if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        return String(format: "%.3f", d)
    }

    /// A JSON string literal, escaping the characters JSON requires.
    static func jsonString(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }
}
