/// The manufacturer-specific (VAG) module scan — pure logic, no I/O.
///
/// Standard OBD (J1979) sees one emissions ECU through a fixed PID list. A modern car has twenty-odd control
/// modules — ABS, airbag, cluster, doors, radar — each with its own part number, software version and, above
/// all, its own fault memory. This drives a **read-only** scan of those modules over the manufacturer's UDS
/// (ISO 14229) services, through the same standard OBD port.
///
/// It is read-only by construction. The only services it will ever build are 0x22 (ReadDataByIdentifier) and
/// 0x19 (ReadDTCInformation); both are ISO 14229 *read* services and change nothing. `allowedServices` is the
/// contract, and the adapter enforces the same allowlist on the wire (`Elm327Adapter.readOnlyServices`), so a
/// write service cannot be sent even by mistake. Security access (0x27) and SFD unlock are never attempted:
/// if a module's coding is locked behind SFD it is shown as "locked" and left alone.
///
/// Follows `automulti.com/docs/manufacturer-diagnostics.md`. The decoders here are unit-tested against real
/// captures from an Audi A3 8Y.
import Foundation

enum VAGScan {
    // MARK: - Read-only contract

    /// The only services this scan is permitted to build. 0x22 ReadDataByIdentifier and 0x19
    /// ReadDTCInformation — both reads. No session control (0x10) is sent either: on the vehicles observed
    /// the reads succeed in the default session, so there is nothing to justify changing session state.
    /// Anything outside this set is refused here and, independently, on the wire by the adapter.
    static let allowedServices: Set<UInt8> = [0x22, 0x19]

    /// Whether a request may be sent. A write (0x2E/0x2F/0x31), a reset (0x11), erase (0x14), security
    /// access (0x27) or any other service is not in the set and is refused.
    static func isReadOnly(_ payload: [UInt8]) -> Bool {
        guard let service = payload.first else { return false }
        return allowedServices.contains(service)
    }

    // MARK: - Identifiers read per module (each is a `22 <DID>`)

    /// The data identifiers read from every module, in order. F197 (system name) is authoritative: it is the
    /// module's own statement of what it is. The rest may be unsupported or SFD-locked, in which case the
    /// field is shown empty — never invented.
    enum DID: UInt16, CaseIterable {
        case systemName = 0xF197
        case partNumber = 0xF187
        case software = 0xF189
        case hardware = 0xF191
        case vin = 0xF190
        case coding = 0x0600
        /// The gateway's installation list (bitmap of fitted control units), and its older fallback DID.
        case installationList = 0x2A26
        case installationListFallback = 0x04A3
        /// ISO 14229-1 Annex C supplier and serial, read on other makes (as the desktop does).
        case supplier = 0xF18A
        case serial = 0xF18C

        /// `22 <hi> <lo>`.
        var request: [UInt8] { [0x22, UInt8(rawValue >> 8), UInt8(rawValue & 0xFF)] }
    }

    /// Service 0x19 sub-function 0x02 with status mask 0x2D: only faults (failed now, pending, confirmed,
    /// failed since clear). With 0xFF a module also lists every test that merely has not run yet — a real VW
    /// gateway returned 115 such records, a BMW airbag module 34 — which are not faults and make replies big
    /// enough to time out. Same as the desktop. A module that refuses 2D is asked again with 0xFF.
    static let dtcRequest: [UInt8] = [0x19, 0x02, 0x2D]
    static let dtcRequestAll: [UInt8] = UDS.readByStatusMask

    /// The adapter's own wait for a module's probe and reads in the VW-group scan: the ELM327 default
    /// (`ATST32`, 0.2 s), so no timing command is needed per module. Enough for a module that is there —
    /// on the reference car every one answered `22 F197` within about 0.1 s, the slow ones with "response
    /// pending" first — and a catalogue address that stays silent under it is asked once more under the
    /// long wait before it is called absent.
    static let quickWait: TimeInterval = 0.2

    /// True when the module refused a 19 request outright (`7F 19 <nrc>`, not "response pending").
    static func refused(_ responses: [EcuResponse]) -> Bool {
        responses.contains { $0.payload.count >= 3 && $0.payload[0] == 0x7F && $0.payload[1] == 0x19 && $0.payload[2] != 0x78 }
    }

    /// A fault: any of testFailed, pending, confirmed, failed-since-clear, or the warning lamp.
    static func isFault(_ s: DTCStatus) -> Bool { s.raw & (0x01 | 0x04 | 0x08 | 0x20 | 0x80) != 0 }

    /// A VIN answer of zeros means "this module does not store the VIN".
    static func isZeroVIN(_ text: String?) -> Bool {
        guard let text else { return false }
        return !text.isEmpty && text.allSatisfy { $0 == "0" || $0 == " " }
    }

    // MARK: - Response classification

    /// One module's answer to one `22 <DID>` read, after ISO-TP reassembly.
    enum DIDOutcome: Equatable {
        /// `62 <hi> <lo>` followed by these bytes.
        case positive([UInt8])
        /// `7F 22 <nrc>`.
        case negative(UInt8)
        /// Nothing came back.
        case silent
    }

    /// Classifies the reassembled responses to one `22 <DID>`. A module under load first answers
    /// `7F 22 78` (requestCorrectlyReceived-ResponsePending) and the adapter resends automatically, so both
    /// the pending refusal and the real answer arrive from the same header; the positive one wins. A refusal
    /// other than "response pending" is reported as the negative it is.
    static func classify(_ responses: [EcuResponse], did: DID) -> DIDOutcome {
        let hi = UInt8(did.rawValue >> 8), lo = UInt8(did.rawValue & 0xFF)
        var negative: UInt8?
        for r in responses {
            let p = r.payload
            if p.count >= 3, p[0] == 0x62, p[1] == hi, p[2] == lo {
                return .positive(Array(p.dropFirst(3)))
            }
            if p.count >= 3, p[0] == 0x7F, p[1] == 0x22 {
                let nrc = p[2]
                // Keep the first substantive refusal; ignore "response pending", which is transient.
                if nrc != 0x78, negative == nil { negative = nrc }
            }
        }
        if let nrc = negative { return .negative(nrc) }
        return .silent
    }

    /// Whether a module exists at an address, from its answer to `22 F197`. Per the spec: present if it gave
    /// a positive response, or any negative response other than NRC 0x11 (serviceNotSupported). Silence, and
    /// a bare serviceNotSupported, mean nothing is there to answer the manufacturer UDS DIDs — which is how
    /// the engine behaves on the OBD port, and is not treated as an error.
    /// `7F 22 11` to the identity probe: an ECU is there, but it offers no identity reads at all here.
    static func identityRefused(_ probe: [EcuResponse]) -> Bool {
        classify(probe, did: .systemName) == .negative(0x11)
    }

    /// A positive answer to `19 02`, or a refusal other than "response pending" (which `record` answers
    /// by asking for every status). Silence and a refusal of service 19 itself (`7F 19 11`) are not.
    static func faultMemoryAnswered(_ responses: [EcuResponse]) -> Bool {
        responses.contains { r in
            let p = r.payload
            if p.count >= 2, p[0] == 0x59, p[1] == 0x02 { return true }
            return p.count >= 3 && p[0] == 0x7F && p[1] == 0x19 && p[2] != 0x78 && p[2] != 0x11
        }
    }

    static func isPresent(_ systemName: DIDOutcome) -> Bool {
        switch systemName {
        case .positive: return true
        case .negative(let nrc): return nrc != 0x11
        case .silent: return false
        }
    }

    // MARK: - Field decoding

    /// An ASCII identifier field (part number, software, hardware, system name, VIN). Non-printable and
    /// padding bytes are dropped and the result trimmed; an empty field returns nil rather than "".
    static func asciiField(_ bytes: [UInt8]) -> String? {
        var out = ""
        for b in bytes where b >= 0x20 && b < 0x7F { out.append(Character(UnicodeScalar(b))) }
        let trimmed = out.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The ASCII value of a DID whose outcome is already classified, or nil if it was not a positive answer.
    static func text(_ outcome: DIDOutcome) -> String? {
        guard case .positive(let bytes) = outcome else { return nil }
        return asciiField(bytes)
    }

    /// Long coding (DID 0x0600). Raw bytes when readable; `.locked` when the module answers NRC 0x31, which
    /// on a 2020+ VAG car is the SFD lock; `.unsupported` for any other refusal or silence. The lock is
    /// never challenged — this feature only reads.
    enum Coding: Equatable {
        case bytes(String)
        case locked
        case unsupported

        var localizationKey: String {
            switch self {
            case .bytes: return "VAG_CODING_READ"
            case .locked: return "VAG_CODING_LOCKED"
            case .unsupported: return "VAG_CODING_UNSUPPORTED"
            }
        }
    }

    static func coding(_ outcome: DIDOutcome) -> Coding {
        switch outcome {
        case .positive(let bytes):
            return bytes.isEmpty ? .unsupported : .bytes(Bytes.hex(bytes))
        case .negative(0x31):
            return .locked
        default:
            return .unsupported
        }
    }

    // MARK: - Fault memory (service 0x19)

    /// Decodes a module's `19 02 FF` answer into faults. The ECU may send `7F 19 78` (response pending) then
    /// the real `59 02 …`; both arrive, so the first response that decodes is the answer. `read` is true only
    /// when a positive `59 02` was seen — so an empty fault list means "the module reported none", distinct
    /// from "the module did not offer this service", which leaves `read` false.
    static func faults(_ responses: [EcuResponse], format: UInt8?) -> (read: Bool, faults: [UDSFault]) {
        for r in responses {
            if let decoded = try? UDS.faults(r.payload, ecu: r.source, format: format) {
                return (true, decoded)
            }
        }
        return (false, [])
    }

    /// As `faults`, keeping only records with a fault bit, plus how many records the module listed.
    static func faultsCounted(_ responses: [EcuResponse], format: UInt8?) -> (read: Bool, faults: [UDSFault], records: Int) {
        for r in responses {
            if let decoded = try? UDS.faults(r.payload, ecu: r.source, format: format) {
                return (true, decoded.filter { isFault($0.status) }, decoded.count)
            }
        }
        return (false, [], 0)
    }
}

/// Everything one module reported, decoded. The authoritative identity is `systemName` (DID F197), stated by
/// the module itself; `friendlyName`/`friendlyNameTR` are the catalogue's best-effort labels. A field left
/// nil was not readable — unsupported or SFD-locked — and is shown as such, never guessed.
struct VAGModuleResult: Identifiable, Equatable {
    let req: String
    let resp: String
    let vagAddress: String?
    let friendlyName: String
    let friendlyNameTR: String
    /// DID F197, authoritative.
    var systemName: String?
    /// DID F187.
    var partNumber: String?
    /// DID F189.
    var software: String?
    /// DID F191.
    var hardware: String?
    /// DID F190. Shown as read: this app shows the owner their own car, and does not mask the local display.
    var vin: String?
    var coding: VAGScan.Coding
    var faults: [UDSFault]
    /// True when service 0x19 returned a positive answer, so an empty `faults` means "none reported".
    var faultsRead: Bool
    /// What the module stored with each fault (19 06), keyed by the fault's raw DTC bytes.
    var environments: [String: FaultEnvironment] = [:]
    /// What the module froze with each fault (ISO 14229 19 04, other makes), keyed by the fault's raw DTC bytes.
    var snapshots: [String: FaultSnapshot] = [:]
    /// Read as a VW-group unit (coding 0600, named bits, fault environment). False on another make's generic scan.
    var vw: Bool = true
    /// Set on a BMW D-CAN scan: the module's address and its ISO 14229 identification.
    var bmw: BMWModuleInfo? = nil
    /// "2D" or "FF": the 19 02 status mask that answered; and how many records the module listed.
    var dtcMask: String? = nil
    var dtcRecords: Int? = nil
    /// The module's DTCFormatIdentifier (`19 01`), nil when it did not say. Decides how codes are shown.
    var dtcFormat: UInt8? = nil
    /// False when the module answered F190 with zeros.
    var vinStored: Bool? = nil
    /// Other makes: F18A supplier and F18C serial, as the module sent them.
    var supplier: String? = nil
    var serial: String? = nil
    /// The identification DIDs (F180-F19F) read from this module on request, in ISO order. Empty until asked for.
    var identification: [UDSIdent.Entry] = []

    var id: String { req }

    /// This (newer) reading on top of an earlier one of the same module in the same session: what the new scan
    /// read wins, what it did not get an answer for stays as it was last read.
    func merged(over old: VAGModuleResult) -> VAGModuleResult {
        var r = self
        r.systemName = systemName ?? old.systemName
        r.partNumber = partNumber ?? old.partNumber
        r.software = software ?? old.software
        r.hardware = hardware ?? old.hardware
        if vinStored == nil { r.vin = vin ?? old.vin; r.vinStored = old.vinStored }
        r.supplier = supplier ?? old.supplier
        r.serial = serial ?? old.serial
        r.bmw = bmw ?? old.bmw
        if coding == .unsupported { r.coding = old.coding }
        if !faultsRead, old.faultsRead {
            r.faults = old.faults
            r.faultsRead = true
            r.dtcMask = old.dtcMask
            r.dtcRecords = old.dtcRecords
            r.dtcFormat = old.dtcFormat
        }
        // The detail reads are separate requests: one that went unanswered does not erase the earlier answer
        // for a fault whose status byte has not changed.
        let unchanged = Set(r.faults.filter { f in old.faults.contains { $0.raw == f.raw && $0.status.raw == f.status.raw } }.map(\.raw))
        r.environments = environments.merging(old.environments.filter { unchanged.contains($0.key) }) { new, _ in new }
        r.snapshots = snapshots.merging(old.snapshots.filter { unchanged.contains($0.key) }) { new, _ in new }
        if identification.isEmpty { r.identification = old.identification }
        return r
    }

    /// Faults that are failing now, ordered first in the UI.
    var activeFaults: Int { faults.filter { $0.status.isActive }.count }
}

extension Array where Element == VAGModuleResult {
    /// Adds a module a scan has read, or merges it into the entry an earlier scan of this session left for the
    /// same address. Scans cover different addresses (the sweep does not ask 7E1), so one never replaces another.
    mutating func record(_ module: VAGModuleResult) {
        if let i = firstIndex(where: { $0.req == module.req && $0.resp == module.resp }) {
            self[i] = module.merged(over: self[i])
        } else {
            append(module)
        }
    }
}

/// What a BMW module said about itself (see `BMWScan`). `ident` keeps the display order of `BMWScan.DID`;
/// a DID the module did not answer is absent. `faultRecords` is every DTC record the module listed, of
/// which `faults` on the result are the ones with a fault bit set.
struct BMWModuleInfo: Equatable {
    let address: UInt8
    let ident: [(did: BMWScan.DID, value: String)]
    let faultRecords: Int

    static func == (a: BMWModuleInfo, b: BMWModuleInfo) -> Bool {
        a.address == b.address && a.faultRecords == b.faultRecords
            && a.ident.map(\.did) == b.ident.map(\.did) && a.ident.map(\.value) == b.ident.map(\.value)
    }

    func value(_ did: BMWScan.DID) -> String? { ident.first { $0.did == did }?.value }
}
