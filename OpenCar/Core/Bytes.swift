/// Byte and hex helpers. Port of opencar/core/bytes.ts.
import Foundation

enum Bytes {
    /// Uppercase hex, no separators — the form the ELM327 expects.
    static func hex(_ data: [UInt8]) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    /// Parses an even-length hex string. Returns nil on anything malformed.
    static func fromHex(_ text: String) -> [UInt8]? {
        let s = text.uppercased()
        guard s.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(s.count / 2)
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<j], radix: 16) else { return nil }
            out.append(b)
            i = j
        }
        return out
    }

    static func isHexDigits(_ text: String) -> Bool { isHex(text) }

    static func isHex(_ text: String) -> Bool {
        !text.isEmpty && text.uppercased().allSatisfy { "0123456789ABCDEF".contains($0) }
    }

    /// Big-endian unsigned integer from `count` bytes at `start`.
    static func uint(_ data: [UInt8], _ start: Int, _ count: Int) -> Int {
        var v = 0
        for i in start..<(start + count) where i < data.count { v = (v << 8) | Int(data[i]) }
        return v
    }

    static func ascii(_ text: String) -> [UInt8] { Array(text.utf8) }

    /// Adapter traffic is ASCII; anything else is line noise and becomes U+FFFD, exactly as the
    /// desktop's `decode("ascii", errors="replace")` does.
    static func asciiString(_ data: [UInt8]) -> String {
        var out = ""
        for b in data {
            let printable = (b >= 0x20 && b <= 0x7e) || b == 0x09 || b == 0x0a || b == 0x0d
            out.append(printable ? Character(UnicodeScalar(b)) : "\u{FFFD}")
        }
        return out
    }

    static func hx(_ n: Int) -> String { String(format: "%02X", n) }
}
