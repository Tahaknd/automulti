/// Two-tier write policy — pure logic, no I/O. The iOS mirror of the desktop engine's `SafetyPolicy`
/// pro-mode model (car-diag `opencar/safety/policy.py`) and the shared contract
/// `automulti.com/docs/obd-core.md`.
///
/// Default is read-only, exactly as today: standard OBD, ReadDataByIdentifier (0x22), ReadDTCInformation
/// (0x19) and the other read services are always allowed; a write is refused. When the owner turns **Pro
/// mode** on, the generic write/reprogramming primitives become *approvable* — each still needs an explicit,
/// per-action user confirmation before it is sent (the UI gate), just like the desktop's one-request-at-a-time
/// approval. Pro mode widens *what may be approved*; it never makes anything fire on its own, and a service is
/// never sent unless it is either a read service or an individually approved write.
///
/// Deliberately NOT provided at any tier (this is Claude's standing boundary, see obd-core.md): the turnkey
/// immobilizer key / EEPROM-virginize and airbag/SRS crash-reset procedures, and the key/access-code
/// derivation (A8-style) or SFD cracking that would defeat an ECU's security. Security access (0x27) is
/// seed/key transport only: the key comes from the owner (or a code the owner supplies), never a built-in
/// solver. These are higher-level procedures/algorithms, not service bytes, so they simply are not built —
/// the generic primitives below can be driven manually by a pro with their own bytes and key.
import Foundation

enum WritePolicy {
    /// ISO 14229 / SAE J1979 read services. Always allowed, Pro mode or not. Matches
    /// `Elm327Adapter.readOnlyServices` plus the extra UDS reads the desktop allows one ECU at a time.
    static let readServices: Set<UInt8> = [
        0x01, 0x02, 0x03, 0x06, 0x07, 0x09, 0x0a,  // OBD-II modes (current/freeze/stored/monitors/pending/info/permanent)
        0x22,  // ReadDataByIdentifier
        0x19,  // ReadDTCInformation (UDS)
        0x18,  // ReadDTCInformation (KWP)
        0x21,  // ReadDataByLocalIdentifier (KWP)
        0x23,  // ReadMemoryByAddress (explicit address + length; no sweep)
        0x17,  // ReadStatusOfDTC (legacy)
        0x1a,  // ReadEcuIdentification (KWP)
        0x3e,  // TesterPresent
    ]

    /// DiagnosticSessionControl. Allowed (a read session changes nothing by itself); the programming
    /// sub-function (10 02) is gated on Pro mode in `mayApprove`.
    static let sessionService: UInt8 = 0x10

    /// Generic write / reprogramming / configuration primitives. Approvable only when Pro mode is on, and
    /// only one explicitly-confirmed request at a time. Mirrors the desktop `APPROVABLE_UDS | PRO_ONLY_UDS`.
    static let proWriteServices: Set<UInt8> = [
        0x14,  // ClearDiagnosticInformation
        0x11,  // ECUReset
        0x27,  // SecurityAccess (seed/key transport only; key supplied by the owner)
        0x2c,  // DynamicallyDefineDataIdentifier
        0x2e,  // WriteDataByIdentifier (coding / adaptation)
        0x2f,  // InputOutputControlByIdentifier (actuator tests)
        0x31,  // RoutineControl (service functions / basic settings)
        0x34, 0x35, 0x36, 0x37,  // RequestDownload/Upload, TransferData, RequestTransferExit (reprogramming)
        0x3d,  // WriteMemoryByAddress
    ]

    /// SAE J1979 Mode 04, clear the emission fault codes on every OBD ECU (owner, 2026-12-10: like every
    /// generic OBD app). Approvable without Pro mode, one confirmed request at a time, as on the desktop.
    /// Mode 08 (on-board control) stays prohibited.
    static let obdClear: UInt8 = 0x04

    enum Access: Equatable { case read, session, writePro, prohibited }

    static func classify(_ service: UInt8) -> Access {
        if readServices.contains(service) { return .read }
        if service == sessionService { return .session }
        if proWriteServices.contains(service) { return .writePro }
        return .prohibited  // 0x28/0x29/0x83/0x84/0x85/0x86/0x87 etc.
    }

    /// Whether a request may be sent with no approval. This is the unchanged, always-on read-only behaviour:
    /// read services, plus a plain default/extended/clear-less session change.
    static func isAllowedWithoutApproval(_ payload: [UInt8]) -> Bool {
        guard let service = payload.first else { return false }
        return classify(service) == .read || service == sessionService
    }

    /// Whether the owner may approve this exact request. Reads/sessions: always. Writes: only in Pro mode.
    /// The programming session (10 02) needs Pro mode. Security-access level 0 is not a real request.
    /// Mirrors desktop `SafetyPolicy.check_approvable(req, pro:)`.
    static func mayApprove(_ payload: [UInt8], pro: Bool) -> Bool {
        guard let service = payload.first else { return false }
        if service == obdClear { return payload.count == 1 }  // Mode 04: the user's confirmation is the gate
        switch classify(service) {
        case .prohibited:
            return false
        case .read:
            return true
        case .session:
            // 10 02 (programming session) is a Pro-only gateway; any other session is a read-level change.
            if payload.count > 1, payload[1] & 0x7f == 0x02 { return pro }
            return true
        case .writePro:
            if !pro { return false }
            // 27 00 is not a valid security-access level; never used as a probe.
            if service == 0x27, payload.count >= 2, payload[1] & 0x7f == 0x00 { return false }
            return true
        }
    }
}
