import Foundation

/// OBDeleven NextGen / Pro wire protocol: binary frames over BLE (service FFE0, characteristic FFE1), not
/// ELM327 text. This is the codec only — the foundation for an OBDeleven transport next to the ELM327 one.
///
/// A command payload `P` goes on the wire as `0F escape(K, P[0]^K0, P[1]^K1, …, crcLo, crcHi) 04`, where `K`
/// is a random key with bit 7 set, `K(n+1) = ror(K(n), 1)` (the first payload byte is XORed with `K` itself),
/// the CRC is CRC-16/XMODEM over the scrambled bytes including the key, low byte first, and `04 05 0F` inside
/// the frame are escaped with `05`. A reply body whose first byte lacks bit 7 is plain.
///
/// Only read-only device opcodes are representable (`safeDeviceOpcodes`); opcodes that write adapter
/// configuration or firmware do not exist here, and FFE3/FFE4 (the firmware updater) are never opened.
///
/// Same rules and test vectors as the desktop engine's `opencar/protocols/obdeleven.py`. Facts and vectors
/// from K1ngOfPugs/Bitwerk VAGKit (MIT) and the obd11-re notes; independently written.
enum ObdElevenCodec {
    static let frameStart: UInt8 = 0x0F
    static let frameEnd: UInt8 = 0x04
    static let escape: UInt8 = 0x05
    static let serviceUUID = "FFE0"
    static let characteristicUUID = "FFE1"

    static func ror(_ k: UInt8) -> UInt8 { (k >> 1) | (k << 7) }

    static func scramble(_ payload: [UInt8], key: UInt8) -> [UInt8] {
        var k = key | 0x80
        var out: [UInt8] = [k]
        for b in payload { out.append(b ^ k); k = ror(k) }
        return out
    }

    static func descramble(_ body: [UInt8]) -> [UInt8] {
        guard let first = body.first, first & 0x80 != 0 else { return body }
        var k = first
        var out: [UInt8] = []
        for b in body.dropFirst() { out.append(b ^ k); k = ror(k) }
        return out
    }

    static func wrap(_ body: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [frameStart]
        for b in body {
            if b == frameStart || b == frameEnd || b == escape { out.append(escape) }
            out.append(b)
        }
        out.append(frameEnd)
        return out
    }

    static func encode(_ payload: [UInt8], key: UInt8? = nil, scrambled: Bool = true) -> [UInt8] {
        var body = scrambled ? scramble(payload, key: key ?? (UInt8.random(in: 0...0x7F) | 0x80)) : payload
        let crc = CRC16.xmodem(body)
        body.append(UInt8(crc & 0xFF))
        body.append(UInt8(crc >> 8))
        return wrap(body)
    }

    /// Unescaped frame body → plain payload (CRC dropped, descrambled); nil if too short.
    static func decode(frameBody: [UInt8]) -> [UInt8]? {
        guard frameBody.count >= 3 else { return nil }
        let p = descramble(Array(frameBody.dropLast(2)))
        return p.isEmpty ? nil : p
    }

    static func crcIsValid(frameBody: [UInt8]) -> Bool {
        guard frameBody.count >= 3 else { return false }
        let crc = CRC16.xmodem(Array(frameBody.dropLast(2)))
        return frameBody[frameBody.count - 2] == UInt8(crc & 0xFF) && frameBody[frameBody.count - 1] == UInt8(crc >> 8)
    }

    // MARK: Commands

    enum BusProtocol: UInt8 { case none = 0, can = 1, isoTP = 2, tp20 = 3, tp16 = 4, kLine = 5, isoTPOBD2 = 6 }

    static let safeDeviceOpcodes: Set<UInt8> = [0x08, 0x10, 0x11, 0x12, 0x15, 0x1C]

    static func selectProtocol(_ p: BusProtocol) -> [UInt8] { [0x20, p.rawValue] }

    static func canID(_ id: UInt32, extended: Bool = false) -> [UInt8] {
        let v = extended ? id | 0x8000_0000 : id
        return [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)]
    }

    static func setReceiveID(_ id: UInt32, extended: Bool = false) -> [UInt8] { [0x22, 0x00] + canID(id, extended: extended) }
    static func setTransmitID(_ id: UInt32, extended: Bool = false) -> [UInt8] { [0x22, 0x01] + canID(id, extended: extended) }
    static func setLogicalAddress(_ a: UInt8) -> [UInt8] { [0x22, 0x00, a] }

    static func request(_ payload: [UInt8]) -> [UInt8] {
        [0x21, UInt8(payload.count & 0xFF), UInt8((payload.count >> 8) & 0xFF)] + payload
    }

    /// nil for anything that is not a read-only query: such a command is never built.
    static func deviceQuery(_ opcode: UInt8) -> [UInt8]? { safeDeviceOpcodes.contains(opcode) ? [opcode] : nil }

    static func isResponsePending(_ uds: [UInt8]) -> Bool { uds.count >= 3 && uds[0] == 0x7F && uds[2] == 0x78 }
}

/// Reassembles `0F … 04` frames from BLE notifications of any size.
struct ObdElevenDeframer {
    private var buffer: [UInt8] = []
    private var inFrame = false
    private var escaping = false
    private(set) var discarded = 0

    mutating func feed(_ bytes: [UInt8]) -> [[UInt8]] {
        var frames: [[UInt8]] = []
        for b in bytes {
            if escaping {
                escaping = false
                if inFrame { buffer.append(b) } else { discarded += 1 }
                continue
            }
            switch b {
            case ObdElevenCodec.frameStart:
                if inFrame { discarded += buffer.count }
                buffer.removeAll(); inFrame = true
            case ObdElevenCodec.frameEnd:
                if inFrame { frames.append(buffer) } else { discarded += 1 }
                buffer.removeAll(); inFrame = false
            case ObdElevenCodec.escape:
                escaping = true
            default:
                if inFrame { buffer.append(b) } else { discarded += 1 }
            }
        }
        return frames
    }
}

/// An inner reply after deframing.
enum ObdElevenReply: Equatable {
    case protocolSelected(status: UInt8)
    case accepted
    case failed(status: UInt8)
    case response(status: UInt8, data: [UInt8])
    case ioctl(status: UInt8, data: [UInt8])
    case device(opcode: UInt8, status: UInt8, data: [UInt8])
    case unknown([UInt8])

    init(_ p: [UInt8]) {
        guard let op = p.first else { self = .unknown(p); return }
        switch op {
        case 0x20:
            self = p.count >= 2 ? .protocolSelected(status: p[1]) : .unknown(p)
        case 0x21:
            guard p.count >= 2 else { self = .unknown(p); return }
            if p.count < 4 { self = p[1] == 0 ? .accepted : .failed(status: p[1]); return }
            let n = Int(p[2]) | Int(p[3]) << 8
            let data = Array(p[4..<min(p.count, 4 + n)])
            self = (p[1] != 0 && data.isEmpty) ? .failed(status: p[1]) : .response(status: p[1], data: data)
        case 0x22:
            self = .ioctl(status: p.count >= 2 ? p[1] : 0xFF, data: Array(p.dropFirst(2)))
        default:
            self = .device(opcode: op, status: p.count >= 2 ? p[1] : 0, data: Array(p.dropFirst(2)))
        }
    }
}
