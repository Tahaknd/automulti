import Foundation

/// A fault code and the ECU that reported it.
struct OBDFault: Equatable, Hashable {
    let code: String
    /// The reply header of the ECU (7E8, 7E9…).
    let ecu: String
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

    /// The distinct codes, first report first.
    var codes: [String] {
        var seen = Set<String>()
        return faults.map(\.code).filter { seen.insert($0).inserted }
    }

    /// The ECUs that reported `code`.
    func ecus(reporting code: String) -> [String] {
        faults.filter { $0.code == code }.map(\.ecu)
    }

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
