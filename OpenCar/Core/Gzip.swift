/// gzip (RFC 1952), on the system's own deflate so the app carries no dependency.
///
/// The server wants `Content-Encoding: gzip`. Foundation's `.zlib` algorithm is, despite the name, raw
/// DEFLATE (RFC 1951): no zlib header and no gzip header either. A gzip member is that same raw stream with
/// a ten-byte header in front and the CRC-32 and length of the original behind, so that is all this adds.
/// Sending the raw stream with a gzip label would be accepted by nothing.
import Foundation

enum Gzip {
    /// A complete single-member gzip file. Nil only if the system compressor fails.
    static func compress(_ data: Data) -> Data? {
        guard let deflated = try? (data as NSData).compressed(using: .zlib) as Data else { return nil }
        var out = Data(capacity: deflated.count + 18)
        // ID1 ID2, CM = 8 (deflate), FLG = 0, MTIME = 0 (none: a timestamp here would only make two
        // uploads of the same session differ), XFL = 0, OS = 255 (unknown).
        out.append(contentsOf: [0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0xff])
        out.append(deflated)
        appendLE32(&out, crc32(data))
        // ISIZE is the length modulo 2^32, by definition.
        appendLE32(&out, UInt32(truncatingIfNeeded: data.count))
        return out
    }

    /// CRC-32 as gzip and zip define it (IEEE 802.3, reflected, polynomial 0xEDB88320).
    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xffff_ffff
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for b in raw {
                c = table[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8)
            }
        }
        return c ^ 0xffff_ffff
    }

    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xedb8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    private static func appendLE32(_ d: inout Data, _ v: UInt32) {
        d.append(contentsOf: [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8(v >> 24)])
    }
}
