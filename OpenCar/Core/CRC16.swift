/// CRC-16 variants used by VAG coding and the OBDeleven binary protocol — pure, no I/O.
///
/// Shared contract: `automulti.com/docs/vag-coding-knowledge.json` (`crc`). The desktop engine implements
/// the same two functions against the same test vectors (`opencar/protocols/crc.py`), so a checksum computed
/// on iOS matches the desktop.
///
/// - `ccittFalse`: RMC/MMI dataset / CarMenu / BusAssignment / DriveModes checksum (the last two bytes of a
///   dataset block). Poly 0x1021, init 0xFFFF, no reflection.
/// - `xmodem`: OBDeleven NextGen/Pro BLE frame CRC (over the scrambled body, low byte first). Poly 0x1021,
///   init 0x0000, no reflection.
///
/// Not wired to any write path yet; the verified primitive the coding features will build on.
import Foundation

enum CRC16 {
    private static let poly: UInt16 = 0x1021

    private static func crc(_ data: [UInt8], init initial: UInt16) -> UInt16 {
        var crc = initial
        for byte in data {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                crc = (crc & 0x8000) != 0 ? (crc << 1) ^ poly : crc << 1
            }
        }
        return crc
    }

    /// CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF).
    static func ccittFalse(_ data: [UInt8]) -> UInt16 { crc(data, init: 0xFFFF) }

    /// CRC-16/XMODEM (poly 0x1021, init 0x0000).
    static func xmodem(_ data: [UInt8]) -> UInt16 { crc(data, init: 0x0000) }

    /// CCITT-FALSE checksum as 2 big-endian bytes, as appended to a VAG dataset block.
    static func ccittFalseBytes(_ data: [UInt8]) -> [UInt8] {
        let c = ccittFalse(data)
        return [UInt8(c >> 8), UInt8(c & 0xFF)]
    }

    /// CRC-16/X-25 (reflected poly 0x8408, init 0xFFFF, xorout 0xFFFF). Check value of "123456789" is 0x906E.
    static func x25(_ data: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0x8408 : crc >> 1 }
        }
        return crc ^ 0xFFFF
    }
}
