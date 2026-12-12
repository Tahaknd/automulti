import Foundation
import CryptoKit

/// JSON as it was written: objects keep the order of their keys and a number keeps whether it was written as
/// an integer or as a fraction. `JSONSerialization` loses both, and two things here need them:
///
/// - the feature catalogue (`brands/<brand>/features.json`) lists a feature's states in the order they are
///   shown, and the first state whose value matches is the one reported;
/// - an `automulti.backup` file carries the SHA-256 of its own canonical form, computed by the desktop with
///   Python's `json.dumps(sort_keys=True, separators=(",", ":"), ensure_ascii=True)`. `canonical` writes the
///   same bytes, so a file made by one app is accepted by the other.
indirect enum JSONValue: Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object(JSONObject)

    struct JSONObject: Equatable {
        private(set) var keys: [String] = []
        private(set) var map: [String: JSONValue] = [:]

        init() {}
        init(_ pairs: [(String, JSONValue)]) { for (k, v) in pairs { self[k] = v } }

        subscript(key: String) -> JSONValue? {
            get { map[key] }
            set {
                if let newValue {
                    if map[key] == nil { keys.append(key) }
                    map[key] = newValue
                } else if map.removeValue(forKey: key) != nil {
                    keys.removeAll { $0 == key }
                }
            }
        }
        var count: Int { keys.count }
        var pairs: [(String, JSONValue)] { keys.map { ($0, map[$0]!) } }
    }

    // MARK: Reading

    subscript(key: String) -> JSONValue? { if case .object(let o) = self { return o[key] }; return nil }
    var object: JSONObject? { if case .object(let o) = self { return o }; return nil }
    var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    var string: String? { if case .string(let s) = self { return s }; return nil }
    /// An integer written as one (`3`, not `3.0`, not `true`).
    var integer: Int? { if case .int(let i) = self { return Int(exactly: i) }; return nil }
    var number: Double? {
        switch self {
        case .int(let i): return Double(i)
        case .double(let d): return d
        default: return nil
        }
    }
    var isNull: Bool { self == .null }
    /// The keys of an object in file order; empty for anything else.
    var keys: [String] { object?.keys ?? [] }
    func has(_ key: String) -> Bool { object?.map[key] != nil }
    var strings: [String]? {
        guard let a = array else { return nil }
        let out = a.compactMap(\.string)
        return out.count == a.count ? out : nil
    }

    static func obj(_ pairs: KeyValuePairs<String, JSONValue>) -> JSONValue { .object(JSONObject(pairs.map { ($0.key, $0.value) })) }
    static func text(_ s: String?) -> JSONValue { s.map { .string($0) } ?? .null }

    // MARK: Parsing

    struct ParseError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Nesting deeper than this is refused: nothing the app reads is deeper than a handful of levels, and a
    /// file somebody hands to the app does not get to exhaust the stack.
    static let maxDepth = 32

    static func parse(_ data: Data) throws -> JSONValue {
        var p = Parser(bytes: [UInt8](data))
        p.skipSpace()
        let v = try p.value(depth: 0)
        p.skipSpace()
        guard p.i == p.bytes.count else { throw ParseError(message: "text after the end of the JSON value") }
        return v
    }

    static func parse(_ text: String) throws -> JSONValue { try parse(Data(text.utf8)) }

    private struct Parser {
        let bytes: [UInt8]
        var i = 0

        mutating func skipSpace() {
            while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 }
        }

        mutating func value(depth: Int) throws -> JSONValue {
            guard depth <= JSONValue.maxDepth else { throw ParseError(message: "nested too deeply") }
            guard i < bytes.count else { throw ParseError(message: "unexpected end") }
            switch bytes[i] {
            case UInt8(ascii: "{"):
                i += 1
                var out = JSONObject()
                skipSpace()
                if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object(out) }
                while true {
                    skipSpace()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw ParseError(message: "expected a key") }
                    let key = try string()
                    skipSpace()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw ParseError(message: "expected ':'") }
                    i += 1
                    skipSpace()
                    out[key] = try value(depth: depth + 1)   // a repeated key: the last one counts, as in Python
                    skipSpace()
                    guard i < bytes.count else { throw ParseError(message: "unexpected end") }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(out) }
                    throw ParseError(message: "expected ',' or '}'")
                }
            case UInt8(ascii: "["):
                i += 1
                var out: [JSONValue] = []
                skipSpace()
                if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array(out) }
                while true {
                    skipSpace()
                    out.append(try value(depth: depth + 1))
                    skipSpace()
                    guard i < bytes.count else { throw ParseError(message: "unexpected end") }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(out) }
                    throw ParseError(message: "expected ',' or ']'")
                }
            case UInt8(ascii: "\""):
                return .string(try string())
            case UInt8(ascii: "t"): try literal("true"); return .bool(true)
            case UInt8(ascii: "f"): try literal("false"); return .bool(false)
            case UInt8(ascii: "n"): try literal("null"); return .null
            default:
                return try number()
            }
        }

        mutating func literal(_ word: String) throws {
            let w = Array(word.utf8)
            guard i + w.count <= bytes.count, Array(bytes[i..<(i + w.count)]) == w else {
                throw ParseError(message: "unexpected text")
            }
            i += w.count
        }

        mutating func number() throws -> JSONValue {
            let start = i
            var fraction = false
            while i < bytes.count {
                let c = bytes[i]
                if c == UInt8(ascii: ".") || c == UInt8(ascii: "e") || c == UInt8(ascii: "E") { fraction = true }
                else if !(c == UInt8(ascii: "-") || c == UInt8(ascii: "+") || (0x30...0x39).contains(c)) { break }
                i += 1
            }
            let text = String(decoding: bytes[start..<i], as: UTF8.self)
            guard !text.isEmpty else { throw ParseError(message: "unexpected character") }
            if !fraction {
                guard let n = Int64(text), !text.hasPrefix("+") else { throw ParseError(message: "'\(text)' is not a number this app reads") }
                return .int(n)
            }
            guard let d = Double(text), d.isFinite, text.first != "+", text.first != "." else {
                throw ParseError(message: "'\(text)' is not a number")
            }
            return .double(d)
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= bytes.count, let n = UInt32(String(decoding: bytes[i..<(i + 4)], as: UTF8.self), radix: 16) else {
                throw ParseError(message: "bad \\u escape")
            }
            i += 4
            return n
        }

        mutating func string() throws -> String {
            i += 1   // the opening quote
            var out = [UInt8]()
            while true {
                guard i < bytes.count else { throw ParseError(message: "unterminated string") }
                let c = bytes[i]
                i += 1
                if c == UInt8(ascii: "\"") { break }
                if c < 0x20 { throw ParseError(message: "control character in a string") }
                guard c == UInt8(ascii: "\\") else { out.append(c); continue }
                guard i < bytes.count else { throw ParseError(message: "unterminated string") }
                let e = bytes[i]
                i += 1
                switch e {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(e)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "u"):
                    var code = try hex4()
                    if (0xD800...0xDBFF).contains(code), i + 1 < bytes.count, bytes[i] == UInt8(ascii: "\\"), bytes[i + 1] == UInt8(ascii: "u") {
                        let save = i
                        i += 2
                        let low = try hex4()
                        if (0xDC00...0xDFFF).contains(low) { code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00) } else { i = save }
                    }
                    guard let scalar = Unicode.Scalar(code) else { throw ParseError(message: "a lone surrogate in a string") }
                    out.append(contentsOf: Array(String(Character(scalar)).utf8))
                default: throw ParseError(message: "bad escape")
                }
            }
            guard let text = String(bytes: out, encoding: .utf8) else {
                throw ParseError(message: "a string is not UTF-8")
            }
            return text
        }
    }

    // MARK: Writing

    /// Python's `json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=True)`, byte for byte.
    var canonical: String {
        var out = ""
        write(into: &out, sorted: true, pretty: nil, level: 0)
        return out
    }

    /// For a file a person may open: keys in their own order, two-space indent, still ASCII only.
    var pretty: String {
        var out = ""
        write(into: &out, sorted: false, pretty: "  ", level: 0)
        return out
    }

    var sha256: String {
        SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func write(into out: inout String, sorted: Bool, pretty: String?, level: Int) {
        func newline(_ l: Int) { if let pretty { out += "\n" + String(repeating: pretty, count: l) } }
        switch self {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .int(let i): out += String(i)
        case .double(let d): out += JSONValue.pythonRepr(d)
        case .string(let s): JSONValue.quote(s, into: &out)
        case .array(let a):
            if a.isEmpty { out += "[]"; return }
            out += "["
            for (n, v) in a.enumerated() {
                if n > 0 { out += "," }
                newline(level + 1)
                v.write(into: &out, sorted: sorted, pretty: pretty, level: level + 1)
            }
            newline(level)
            out += "]"
        case .object(let o):
            if o.count == 0 { out += "{}"; return }
            let keys = sorted ? o.keys.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) } : o.keys
            out += "{"
            for (n, k) in keys.enumerated() {
                if n > 0 { out += "," }
                newline(level + 1)
                JSONValue.quote(k, into: &out)
                out += pretty == nil ? ":" : ": "
                o[k]!.write(into: &out, sorted: sorted, pretty: pretty, level: level + 1)
            }
            newline(level)
            out += "}"
        }
    }

    private static func quote(_ s: String, into out: inout String) {
        out += "\""
        for u in s.unicodeScalars {
            switch u.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x20...0x7E: out.unicodeScalars.append(u)
            case 0x10000...:
                let v = u.value - 0x10000
                out += String(format: "\\u%04x\\u%04x", 0xD800 + (v >> 10), 0xDC00 + (v & 0x3FF))
            default: out += String(format: "\\u%04x", u.value)
            }
        }
        out += "\""
    }

    /// `repr(float)` of Python: the shortest digits that read back as the same number, written without an
    /// exponent from 1e-4 up to (not including) 1e16, with one otherwise.
    static func pythonRepr(_ d: Double) -> String {
        if d == 0 { return d.sign == .minus ? "-0.0" : "0.0" }
        // Swift prints the same shortest digits; only where it switches to an exponent differs.
        var text = "\(abs(d))".lowercased()
        var exponent = 0
        if let e = text.firstIndex(of: "e") {
            exponent = Int(text[text.index(after: e)...]) ?? 0
            text = String(text[..<e])
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        var whole = String(parts[0]), frac = parts.count > 1 ? String(parts[1]) : ""
        if frac == "0" { frac = "" }
        // digits and the position of the decimal point after the first digit
        var digits = whole + frac
        var point = whole.count + exponent
        let leading = digits.prefix { $0 == "0" }.count
        digits = String(digits.dropFirst(leading))
        point -= leading
        while digits.count > 1, digits.last == "0" { digits.removeLast() }
        let exp10 = point - 1
        var out: String
        if exp10 >= -4 && exp10 < 16 {
            if point <= 0 {
                out = "0." + String(repeating: "0", count: -point) + digits
            } else if digits.count <= point {
                out = digits + String(repeating: "0", count: point - digits.count) + ".0"
            } else {
                let cut = digits.index(digits.startIndex, offsetBy: point)
                out = digits[..<cut] + "." + digits[cut...]
            }
        } else {
            let mantissa = digits.count == 1 ? digits : String(digits.prefix(1)) + "." + digits.dropFirst()
            out = mantissa + "e" + (exp10 < 0 ? "-" : "+") + String(format: "%02d", abs(exp10))
        }
        whole = out
        return (d < 0 ? "-" : "") + whole
    }
}
