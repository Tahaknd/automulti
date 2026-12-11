import Foundation

/// The pure rules of a Pro-mode write to one data identifier (`2E <DID> <value>`): VW long coding (`0600`) or an
/// adaptation channel / any manufacturer DID. Same contract as the desktop's `CodingSession.write_coding` /
/// `write_adaptation`: extended session → (optional) the owner's login → back up the current value → write →
/// read back → verified only when the module returns exactly the requested bytes.
///
/// Nothing is written when the current value cannot be read (no backup), when it changed since the user read it
/// (a stale edit), or when the new value has a different length. An identical value is not sent at all.
enum CodingWrite {
    static let codingDID: UInt16 = 0x0600
    /// The session and the security-access level of the classic VW login (10 03, 27 03 / 27 04).
    static let securityLevel: UInt8 = 0x03
    /// The session a DID write is made in: the extended diagnostic session, `10 03`. Its own constant, not
    /// derived from `securityLevel` (that both are 3 is a coincidence of VW's numbering; AUD-26).
    static let session: [UInt8] = [0x10, 0x03]

    enum Refusal: LocalizedError, Equatable {
        case noBackup(String)
        case stale
        case length(new: Int, old: Int)
        case loginRefused(UInt8)
        case sessionRefused(UInt8?)
        case writeRefused(UInt8?)
        /// The write was sent, no decisive answer came (silence, or only "response pending"), and the value
        /// read back is not the new one — or could not be read back. Not a refusal: nobody knows.
        case outcomeUnknown(readback: [UInt8]?)

        var errorDescription: String? {
            switch self {
            case .noBackup(let why): return "cannot back up the current value (\(why)); nothing was written"
            case .stale: return "the value changed since it was read for this edit; read it again and retry"
            case .length(let new, let old):
                return "the new value is \(new) bytes but the module holds \(old); nothing was written"
            case .loginRefused(let nrc): return "the module refused the login (\(OBD.nrcLabel(nrc)))"
            case .sessionRefused(let nrc):
                return nrc.map { "the module refused the extended session (\(OBD.nrcLabel($0)))" }
                    ?? "the module did not answer the extended session"
            case .writeRefused(let nrc):
                return nrc.map { "the module refused the write (\(OBD.nrcLabel($0)))" }
                    ?? "the module did not answer the write"
            case .outcomeUnknown(let readback):
                return "the module gave no final answer to the write; "
                    + (readback.map { "it now reads \(Bytes.hex($0)), which is not the new value" } ?? "the value could not be read back")
                    + ". The outcome is unknown: read the value again before doing anything else"
            }
        }
    }

    struct Result: Equatable {
        var unchanged: Bool
        var old: [UInt8]
        var new: [UInt8]
        var readback: [UInt8]?
        var verified: Bool { readback == new }
    }

    /// The classic VW login response: `key = (seed + code) & mask`, big-endian, key width = seed width. The login
    /// code is the owner's (published per control unit); this computes the answer, it searches for nothing.
    static func loginKey(seed: [UInt8], code: UInt32) -> [UInt8] {
        let width = max(seed.count, 1)
        var carry = UInt64(code)
        var out = [UInt8](repeating: 0, count: width)
        for i in stride(from: width - 1, through: 0, by: -1) {
            let s = UInt64(i < seed.count ? seed[i] : 0) + (carry & 0xFF)
            out[i] = UInt8(s & 0xFF)
            carry = (carry >> 8) + (s >> 8)
        }
        return out
    }

    /// Decides, from the backup just read, whether to write. Throws a `Refusal` when nothing may be written.
    static func shouldWrite(current: [UInt8], expected: [UInt8]?, new: [UInt8]) throws -> Bool {
        if let expected, expected != current { throw Refusal.stale }
        guard new.count == current.count else { throw Refusal.length(new: new.count, old: current.count) }
        return new != current
    }

    static func writeRequest(did: UInt16, value: [UInt8]) -> [UInt8] {
        [0x2E, UInt8(did >> 8), UInt8(did & 0xFF)] + value
    }

    /// One coding bit switched on or off (a named bit from a label pack).
    static func setBit(_ coding: [UInt8], byte: Int, bit: Int, on: Bool) -> [UInt8] {
        guard coding.indices.contains(byte), (0...7).contains(bit) else { return coding }
        var out = coding
        if on { out[byte] |= 1 << UInt8(bit) } else { out[byte] &= ~(1 << UInt8(bit)) }
        return out
    }

    /// The bytes that differ, for the confirmation: (index, old, new).
    static func diff(_ old: [UInt8], _ new: [UInt8]) -> [(byte: Int, from: UInt8, to: UInt8)] {
        zip(old, new).enumerated().compactMap { i, p in p.0 == p.1 ? nil : (i, p.0, p.1) }
    }

    /// The decisive answer of a module to one request: the last reply that is not "response pending" (7F xx 78).
    static func decisive(_ replies: [EcuResponse], from rx: String) -> [UInt8]? {
        replies.filter { $0.source.uppercased() == rx.uppercased() }.map(\.payload)
            .last { !($0.count >= 3 && $0[0] == 0x7F && $0[2] == 0x78) }
    }

    static func nrc(_ p: [UInt8]?) -> UInt8? {
        guard let p, p.count >= 3, p[0] == 0x7F else { return nil }
        return p[2]
    }
}
