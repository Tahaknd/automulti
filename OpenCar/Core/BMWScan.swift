/// The BMW / MINI module scan over D-CAN (the OBD port's CAN, through an ELM327 that supports ATCEA) — pure
/// logic, no I/O.
///
/// BMW ECUs are addressed with ISO 15765-2 *extended* addressing: the tester sends on CAN id 6F1 with the
/// module's diagnostic address as the first data byte, and the module answers on 600 + address with the
/// tester's address (F1) first. Everything here is read-only: `22 <DID>` and `19 02 FF`.
///
/// What a BMW module answers, from the desktop engine's scan of a G20 320i (2021) on 2026-11-22
/// (car-diag `services/bmw_scan.py`, ADR 0004) and the iOS captures of 2026-12-10:
/// - ISO 14229-1 Annex C identification: F186 (active session), F18A (supplier, a numeric code), F18B
///   (manufacturing date, BCD YY MM DD), F18C (serial number) and F190 (VIN). The VW-style F187/F189/F191/
///   F197 come back `7F 22 31` (request out of range) and are not asked.
/// - A module without its own VIN answers F190 with zeros. That is "not stored", not a VIN.
/// - `19 02 FF` lists every DTC the module *knows*, each with its status byte. Most BMW records carry only
///   the "test not completed" bits (0x10 / 0x40); a fault is a record with a failed, pending, confirmed or
///   failed-since-clear bit, or the warning-lamp bit.
/// - BMW fault codes are the manufacturer's own 3-byte numbers (shown as six hex digits, e.g. 930BD1), not
///   SAE J2012 P/C/B/U codes.
import Foundation

enum BMWScan {
    /// Physical diagnostic addresses 0x01–0xEF, without the functional address 0xDF.
    static let addresses: [UInt8] = (0x01...0xEF).filter { $0 != 0xDF }.map { UInt8($0) }

    /// Presence probe. Any answer at all — positive, or any refusal — means a module is at the address.
    static let probe: [UInt8] = [0x22, 0xF1, 0x8C]

    /// The identification DIDs a BMW module answers, in display order.
    enum DID: UInt16, CaseIterable {
        case serial = 0xF18C
        case supplier = 0xF18A
        case manufactured = 0xF18B
        case session = 0xF186
        case vin = 0xF190

        var request: [UInt8] { [0x22, UInt8(rawValue >> 8), UInt8(rawValue & 0xFF)] }
        var source: String { String(format: "22 %04X", rawValue) }
    }

    /// A well-known role for a BMW F/G-series diagnostic address, as a hint shown next to the address. The
    /// module does not name itself over UDS, so this is the community's address table, not the car's word;
    /// the UI says so. Only the long-established ones are listed; any other address is shown by number.
    static func typicalName(_ address: UInt8, turkish: Bool) -> String? {
        let table: [UInt8: (String, String)] = [
            0x01: ("ACSM — crash safety (airbag)", "ACSM — çarpışma güvenliği (hava yastığı)"),
            0x10: ("ZGW — central gateway", "ZGW — merkezi ağ geçidi"),
            0x12: ("DME — engine", "DME — motor"),
            0x13: ("DME 2 — engine (second unit)", "DME 2 — motor (ikinci ünite)"),
            0x18: ("EGS — automatic transmission", "EGS — otomatik şanzıman"),
            0x29: ("DSC — stability control / ABS", "DSC — denge kontrolü / ABS"),
            0x30: ("EPS — electric power steering", "EPS — elektrikli direksiyon"),
            0x40: ("BDC — body domain controller", "BDC — gövde kontrol ünitesi"),
            0x5D: ("KAFAS — camera driver assistance", "KAFAS — kamera sürüş destek"),
            0x60: ("KOMBI — instrument cluster", "KOMBI — gösterge paneli"),
            0x63: ("Head unit", "Multimedya ünitesi"),
            0x78: ("IHKA — climate control", "IHKA — klima"),
        ]
        guard let names = table[address] else { return nil }
        return turkish ? names.1 : names.0
    }

    // MARK: - Decoding

    /// The value of one identification DID, or nil when the module gave nothing usable.
    static func ident(_ did: DID, _ outcome: VAGScan.DIDOutcome) -> String? {
        guard case .positive(let data) = outcome, !data.isEmpty else { return nil }
        switch did {
        case .session:
            return String(format: "0x%02X", data[0])
        case .supplier:
            return Bytes.hex(data)  // a numeric supplier code; there is no public name table
        case .manufactured:
            if data.count == 3 {  // BCD YY MM DD
                return String(format: "20%02X-%02X-%02X", data[0], data[1], data[2])
            }
            return VAGScan.asciiField(data) ?? Bytes.hex(data)
        case .vin:
            guard let text = VAGScan.asciiField(data) else { return nil }
            // Modules without their own VIN answer zeros: "not stored", never shown as a VIN.
            return text.allSatisfy { $0 == "0" || $0 == " " } ? nil : text
        case .serial:
            if let text = VAGScan.asciiField(data), text.count >= max(1, data.count / 2) { return text }
            return Bytes.hex(data)
        }
    }

    /// Classifies a `22 <DID>` answer from a BMW module (same wire shape as any UDS module).
    static func classify(_ responses: [EcuResponse], did: DID) -> VAGScan.DIDOutcome {
        let hi = UInt8(did.rawValue >> 8), lo = UInt8(did.rawValue & 0xFF)
        var negative: UInt8?
        for r in responses {
            let p = r.payload
            if p.count >= 3, p[0] == 0x62, p[1] == hi, p[2] == lo { return .positive(Array(p.dropFirst(3))) }
            if p.count >= 3, p[0] == 0x7F, p[1] == 0x22, p[2] != 0x78, negative == nil { negative = p[2] }
        }
        if let nrc = negative { return .negative(nrc) }
        return .silent
    }

    /// The status bits that make a DTC record a fault rather than a "not tested yet" entry: testFailed,
    /// pendingDTC, confirmedDTC, testFailedSinceLastClear, and the warning-lamp request.
    static let faultBits: UInt8 = 0x01 | 0x04 | 0x08 | 0x20 | 0x80

    static func isFault(_ status: DTCStatus) -> Bool { status.raw & faultBits != 0 }

    /// Decodes `59 02 <mask> [DTC(3) status]…` into BMW faults (six-hex-digit codes) and the total number of
    /// records the module listed. `read` is false when no positive answer came back.
    static func faults(_ responses: [EcuResponse]) -> (read: Bool, faults: [UDSFault], records: Int) {
        // (Works for either status mask: with 2D every record listed is a fault; with FF the rest are dropped.)
        for r in responses {
            let p = r.payload
            guard p.count >= 3, p[0] == 0x59, p[1] == 0x02 else { continue }
            var out: [UDSFault] = []
            var records = 0
            var i = 3
            while i + 4 <= p.count {
                let code = Bytes.hex([p[i], p[i + 1], p[i + 2]])
                let status = DTCStatus(raw: p[i + 3])
                i += 4
                records += 1
                if isFault(status) {
                    out.append(UDSFault(code: code, raw: code, status: status, ecu: r.source))
                }
            }
            return (true, out, records)
        }
        return (false, [], 0)
    }
}
