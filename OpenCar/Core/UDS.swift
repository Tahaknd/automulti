/// ISO 14229-1 service 0x19, ReadDTCInformation — fault codes from any ECU that speaks UDS.
///
/// Mode 03 only reaches emissions-related ECUs and only returns codes that are confirmed. This service is
/// the general one: it returns every stored code with a status byte that says whether the fault is failing
/// right now or merely remembered. That distinction — active or archived — is what Mode 03 cannot express.
///
/// This is a read. ISO 14229 defines 0x19 as a diagnostic *read* service: it returns the ECU's fault memory
/// and changes nothing. No session is opened and no identifier is swept: the ECUs asked are the ones that
/// already answered the standard functional request, plus the physical address range ISO 15765-4 itself
/// assigns to OBD (0x7E0-0x7E7). Nothing here is guessed.
import Foundation

/// ISO 14229-1 Annex D, DTC status bits. One byte, eight independent facts about one code.
struct DTCStatus: Equatable {
    let raw: UInt8

    /// The test failed the last time it ran. This is what "active" means.
    var testFailed: Bool { raw & 0x01 != 0 }
    var testFailedThisCycle: Bool { raw & 0x02 != 0 }
    var pending: Bool { raw & 0x04 != 0 }
    /// The ECU has committed the fault to memory. Still set long after the fault stops happening.
    var confirmed: Bool { raw & 0x08 != 0 }
    var testNotCompletedSinceClear: Bool { raw & 0x10 != 0 }
    var testFailedSinceClear: Bool { raw & 0x20 != 0 }
    var testNotCompletedThisCycle: Bool { raw & 0x40 != 0 }
    /// The ECU is asking for a warning lamp.
    var warningIndicator: Bool { raw & 0x80 != 0 }

    /// Present now, or remembered from before. The single question an owner actually asks.
    var isActive: Bool { testFailed || testFailedThisCycle }

    /// The key is looked up in the strings file.
    var summaryKey: String {
        if isActive { return "DTC_ACTIVE" }
        if confirmed { return "DTC_ARCHIVED" }
        if pending { return "DTC_PENDING" }
        return "DTC_RECORDED"
    }

    /// Every bit that is set, named. Shown under the code so the summary above can be checked.
    var setBits: [String] {
        var out: [String] = []
        if testFailed { out.append("testFailed") }
        if testFailedThisCycle { out.append("testFailedThisOperationCycle") }
        if pending { out.append("pendingDTC") }
        if confirmed { out.append("confirmedDTC") }
        if testNotCompletedSinceClear { out.append("testNotCompletedSinceLastClear") }
        if testFailedSinceClear { out.append("testFailedSinceLastClear") }
        if testNotCompletedThisCycle { out.append("testNotCompletedThisOperationCycle") }
        if warningIndicator { out.append("warningIndicatorRequested") }
        return out
    }
}

struct UDSFault: Identifiable, Equatable {
    /// e.g. "P0171-1C" — the J2012 code plus the failure type byte UDS adds.
    let code: String
    /// The three DTC bytes as the ECU sent them.
    let raw: String
    let status: DTCStatus
    let ecu: String

    var id: String { "\(ecu)-\(code)" }

    /// SAE J2012 groups codes by their first digits. Naming the area is honest where naming the fault is
    /// not: the text for a specific code is manufacturer data this app does not have a licence for.
    var area: String {
        guard let letter = code.first, let second = code.dropFirst().first else { return "UNKNOWN_AREA" }
        switch (letter, second) {
        case ("P", "0"), ("P", "2"): return powertrainArea
        case ("P", _): return "AREA_P_MANUFACTURER"
        case ("B", "0"): return "AREA_BODY"
        case ("B", _): return "AREA_BODY_MANUFACTURER"
        case ("C", "0"): return "AREA_CHASSIS"
        case ("C", _): return "AREA_CHASSIS_MANUFACTURER"
        case ("U", "0"): return "AREA_NETWORK"
        case ("U", _): return "AREA_NETWORK_MANUFACTURER"
        default: return "UNKNOWN_AREA"
        }
    }

    /// J2012 assigns the third character of a P0/P2 code to a subsystem.
    private var powertrainArea: String {
        let chars = Array(code)
        guard chars.count > 2 else { return "UNKNOWN_AREA" }
        switch chars[2] {
        case "0", "1", "2": return "AREA_FUEL_AIR"
        case "3": return "AREA_IGNITION"
        case "4": return "AREA_EMISSION"
        case "5": return "AREA_SPEED_IDLE"
        case "6": return "AREA_COMPUTER"
        case "7", "8", "9": return "AREA_TRANSMISSION"
        case "A", "B", "C": return "AREA_HYBRID"
        default: return "UNKNOWN_AREA"
        }
    }
}

enum UDS {
    /// Service 0x19 sub-function 0x02, reportDTCByStatusMask. 0xFF asks for every code whatever its state,
    /// which is what "archived or active" needs.
    static let readByStatusMask: [UInt8] = [0x19, 0x02, 0xFF]

    /// Service 0x19 sub-function 0x01, reportNumberOfDTCByStatusMask. Its answer carries the ECU's
    /// DTCFormatIdentifier, which says what the three DTC bytes mean.
    static let formatRequest: [UInt8] = [0x19, 0x01, 0xFF]

    /// DTCFormatIdentifier values (ISO 14229-1 D.3) under which the first two DTC bytes are an SAE J2012 /
    /// ISO 15031-6 code (`P0171`) and the third its failure type: 0x00 ISO 15031-6, 0x04 SAE J2012-DA
    /// format 04. Under any other stated format (0x01 ISO 14229-1, 0x02 J1939-73, 0x03 ISO 11992-4…) the
    /// three bytes are the manufacturer's own number, and a P/C/B/U code made of them would be invented.
    static let j2012Formats: Set<UInt8> = [0x00, 0x04]

    /// The DTCFormatIdentifier from a `59 01 <availability mask> <format> <count hi> <count lo>` answer.
    static func dtcFormat(_ payload: [UInt8]) -> UInt8? {
        guard payload.count >= 4, payload[0] == 0x59, payload[1] == 0x01 else { return nil }
        return payload[3]
    }

    /// The first format any of the responses states.
    static func dtcFormat(_ responses: [EcuResponse]) -> UInt8? { responses.lazy.compactMap { dtcFormat($0.payload) }.first }

    /// How a three-byte DTC is shown: `P0171-1C` when the format says J2012, or when the ECU did not say
    /// (nil: as before, and as the desktop does; the raw bytes stay in `UDSFault.raw` and are shown beside
    /// it). A stated format that is not J2012 gives the three bytes as sent (`0x16A500`), the last one
    /// being the failure type.
    static func render(_ hi: UInt8, _ mid: UInt8, _ lo: UInt8, format: UInt8?) -> String {
        if format.map(j2012Formats.contains) ?? true { return OBD.j2012Code(hi, mid) + "-" + String(format: "%02X", lo) }
        return "0x" + String(format: "%02X%02X%02X", hi, mid, lo)
    }

    /// Decodes a positive response: `59 02 <availability mask> [3 DTC bytes + 1 status byte]…`. `format` is
    /// the ECU's DTCFormatIdentifier (`formatRequest`); nil (not asked, or not answered) keeps J2012.
    static func faults(_ payload: [UInt8], ecu: String, format: UInt8?) throws -> [UDSFault] {
        guard payload.count >= 3 else { throw ObdError.unexpected("UDS reply too short") }
        if payload.count >= 3, payload[0] == 0x7f, payload[1] == 0x19 {
            throw ObdError.negative(service: 0x19, nrc: payload[2])
        }
        guard payload[0] == 0x59, payload[1] == 0x02 else {
            throw ObdError.unexpected(
                "unexpected reply \(Bytes.hex(payload).lowercased()) to service 0x19")
        }
        var out: [UDSFault] = []
        var i = 3  // skip 59 02 and the availability mask
        while i + 3 < payload.count + 1 && i + 4 <= payload.count {
            let hi = payload[i], mid = payload[i + 1], lo = payload[i + 2], status = payload[i + 3]
            i += 4
            if hi == 0 && mid == 0 && lo == 0 { continue }  // padding
            let code = render(hi, mid, lo, format: format)
            out.append(UDSFault(
                code: code,
                raw: Bytes.hex([hi, mid, lo]),
                status: DTCStatus(raw: status),
                ecu: ecu))
        }
        return out
    }

    /// The physical request addresses ISO 15765-4 assigns to OBD on 11-bit CAN. Not a guess: the standard
    /// names this range, and an ECU's reply comes back eight higher.
    static let standardRequestAddresses: [String] =
        (0..<8).map { String(format: "%03X", 0x7E0 + $0) }

    /// Physical request / reply pairs for single-ECU requests, by the width of the bus (ISO 15765-4).
    ///
    /// 11-bit: the standard range 7E0-7E7 (replies 7E8-7EF) whoever answered, because an ECU may answer a
    /// physical request without answering the broadcast one. 29-bit: the ECUs that answered on this bus,
    /// `18DAF1xx` → request `18DAxxF1`; when none is known yet, the OBD range of addresses 10-17. Never an
    /// 11-bit id on a 29-bit bus (AUD-27): it does not fit, and every request would count as silence.
    static func physicalPairs(responders: [String], headerLen: Int) -> [(request: String, reply: String)] {
        guard headerLen == 8 else {
            return standardRequestAddresses.compactMap { request in
                Int(request, radix: 16).map { (request, String(format: "%03X", $0 + 8)) }
            }
        }
        var seen: [UInt8] = []
        for header in responders {
            let id = header.replacingOccurrences(of: " ", with: "").uppercased()
            guard id.count == 8, id.hasPrefix("18DAF1"), let ecu = UInt8(id.suffix(2), radix: 16), ecu != 0xF1,
                  !seen.contains(ecu) else { continue }
            seen.append(ecu)
        }
        let ecus = seen.isEmpty ? Array(0x10...0x17).map(UInt8.init) : seen.sorted()
        return ecus.map { (String(format: "18DA%02XF1", $0), String(format: "18DAF1%02X", $0)) }
    }

    /// The address to send to, for an ECU whose reply arrived from `responseHeader`.
    static func requestAddress(forReply responseHeader: String) -> String? {
        guard let v = Int(responseHeader, radix: 16), (0x7E8...0x7EF).contains(v) else { return nil }
        return String(format: "%03X", v - 8)
    }
}
