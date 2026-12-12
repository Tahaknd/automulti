import Foundation

/// A fault code and the ECU that reported it.
///
/// A classic answer (Mode 03 / 07 / 0A) holds two bytes per code and nothing else. An OBD-on-UDS answer
/// (`19 42`, `19 55`) holds three bytes, a status and the format the ECU encodes its codes in, and those
/// are kept: the third byte is the failure type of a J2012 code, and a J1939-format code is not J2012 at all.
struct OBDFault: Equatable, Hashable {
    /// `P0142` for a J2012 code (without its failure type), `SPN 3226 FMI 4` for a J1939 one, the six hex
    /// digits for a format this app does not know.
    let code: String
    /// The reply header of the ECU (7E8, 7E9…).
    let ecu: String
    /// The failure-type byte of a three-byte J2012 code. Nil for a classic two-byte code and for other formats.
    var failureType: UInt8? = nil
    /// The DTC format identifier the ECU sent (04 = SAE J2012-DA, 02 = SAE J1939-73). Nil for a classic answer.
    var format: UInt8? = nil
    /// The three bytes as sent, hex. Nil for a classic answer.
    var raw: String? = nil
    /// The UDS status byte. Nil for a classic answer.
    var status: UInt8? = nil

    /// The code with its failure type, `P0142-11`, which is how a three-byte code is shown and stored
    /// (`DTCInfo.lookup` reads the suffix). The same as `code` when there is none.
    var fullCode: String {
        failureType.map { "\(code)-\(Bytes.hx(Int($0)))" } ?? code
    }

    var isJ1939: Bool { format == DataDecode.dtcFormatJ1939 }
    /// The standard the code is written in, for the label beside it.
    var standard: String { isJ1939 ? "SAE J1939-73" : "SAE J2012" }
}

/// One read of Mode 03, 07 or 0A, with every ECU's answer accounted for.
///
/// Every emission ECU answers these requests for itself: the engine ECU with its codes, the transmission
/// ECU with its own. Merging the answers into one list loses which ECU holds a code, and dropping an
/// answer that would not decode turns "this ECU said something I could not read" into "no codes" — the
/// one mistake a fault-code reader must not make.
struct OBDFaultRead: Equatable {
    /// Every code, under the ECU that reported it, in the order the answers arrived.
    var faults: [OBDFault] = []
    /// ECUs whose answer decoded — including those that answered "no codes".
    var answered: [String] = []
    /// ECUs whose answer did not decode, and why (a negative response, a frame for another service).
    var problems: [Problem] = []

    struct Problem: Equatable {
        let ecu: String
        let message: String
    }

    /// The distinct codes, first report first; a three-byte code with its failure type (`P0142-11`).
    var codes: [String] {
        var seen = Set<String>()
        return faults.map(\.fullCode).filter { seen.insert($0).inserted }
    }

    /// The ECUs that reported `code` (as `codes` lists it).
    func ecus(reporting code: String) -> [String] {
        var seen = Set<String>()
        return faults.filter { $0.fullCode == code }.map(\.ecu).filter { seen.insert($0).inserted }
    }

    /// The first report of `code`, for what the list shows beside it (its standard, its status).
    func fault(_ code: String) -> OBDFault? { faults.first { $0.fullCode == code } }

    /// Somebody answered and nothing they said could be read. Not a clean result.
    var undecodable: Bool { answered.isEmpty && !problems.isEmpty }

    /// One line per ECU that could not be read: "7E9: NRC 11 (Service not supported)".
    var problemText: String { problems.map { "\($0.ecu): \($0.message)" }.joined(separator: "\n") }
}

extension OBD {
    /// Decodes every ECU's answer to a Mode 03/07/0A request. Never throws: an answer that does not decode
    /// becomes a `Problem` beside the answers that did.
    static func faultRead(_ responses: [EcuResponse], kind: DTCKind, can: Bool = true) -> OBDFaultRead {
        var read = OBDFaultRead()
        for r in responses {
            do {
                let codes = try dtcs(r.payload, kind: kind, can: can)
                if !read.answered.contains(r.source) { read.answered.append(r.source) }
                for code in codes where !read.faults.contains(OBDFault(code: code, ecu: r.source)) {
                    read.faults.append(OBDFault(code: code, ecu: r.source))
                }
            } catch ObdError.negative(_, let nrc) {
                read.problems.append(.init(ecu: r.source, message: nrcLabel(nrc)))
            } catch {
                read.problems.append(.init(ecu: r.source, message: (error as? LocalizedError)?.errorDescription ?? "\(error)"))
            }
        }
        return read
    }
}

// MARK: - OBD on UDS (SAE J1979-2 / -3)

extension ObdOnUds {
    /// The DTC format identifier of a `59 42` / `59 55` answer. Nil when the answer is too short to carry it.
    static func dtcFormat(_ payload: [UInt8]) -> UInt8? {
        guard payload.count >= 2, payload[0] == 0x59 else { return nil }
        switch payload[1] {
        case 0x42: return payload.count >= 6 ? payload[5] : nil
        case 0x55: return payload.count >= 5 ? payload[4] : nil
        default: return nil
        }
    }

    /// One read of the UDS request that stands for Mode 03, 07 or 0A, from the raw answers of every ECU.
    /// The same accounting as `OBD.faultRead`, with what the classic answer cannot carry: the failure type,
    /// the status byte and the format. A record whose status does not match what was asked is left out
    /// (`dtcs(_:forClassic:)`); the same code with two failure types is two faults.
    static func faultRead(_ responses: [EcuResponse], kind: DTCKind) -> OBDFaultRead {
        var read = OBDFaultRead()
        for r in responses {
            if r.payload.first == 0x7F {
                guard r.payload.count >= 3, r.payload[1] == readDTC else { continue }
                read.problems.append(.init(ecu: r.source, message: OBD.nrcLabel(r.payload[2])))
                continue
            }
            guard let records = dtcs(r.payload, forClassic: kind.mode), let format = dtcFormat(r.payload) else {
                read.problems.append(.init(ecu: r.source, message: "response \(Bytes.hex(r.payload).lowercased()) does not answer the fault-code request"))
                continue
            }
            if !read.answered.contains(r.source) { read.answered.append(r.source) }
            for record in records where record.bytes != [0, 0, 0] {
                let j2012 = format == DataDecode.dtcFormatJ2012
                let code = j2012 ? OBD.j2012Code(record.bytes[0], record.bytes[1])
                                 : (try? DataDecode.dtcText(record.bytes, format: format)) ?? Bytes.hex(record.bytes).uppercased()
                let fault = OBDFault(code: code, ecu: r.source, failureType: j2012 ? record.bytes[2] : nil, format: format,
                                     raw: Bytes.hex(record.bytes).uppercased(), status: record.status)
                if !read.faults.contains(fault) { read.faults.append(fault) }
            }
        }
        return read
    }
}

