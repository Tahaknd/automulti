/// Two-tier write policy — pure logic, no I/O. The iOS mirror of the desktop engine's `SafetyPolicy`
/// pro-mode model (car-diag `opencar/safety/policy.py`) and the shared contract
/// `automulti.com/docs/obd-core.md`.
///
/// Default is read-only, exactly as today: standard OBD, ReadDataByIdentifier (0x22), ReadDTCInformation
/// (0x19) and the other read services are always allowed; a write is refused. When the owner turns **Pro
/// mode** on, the generic write primitives become *approvable* — each still needs an explicit,
/// per-action user confirmation before it is sent (the UI gate), just like the desktop's one-request-at-a-time
/// approval. Pro mode widens *what may be approved*; it never makes anything fire on its own, and a service is
/// never sent unless it is either a read service or an individually approved write.
///
/// Never approvable, in any mode (the owner's rule; the desktop's `NEVER_APPROVABLE_UDS` and
/// `PROGRAMMING_SESSION`): memory write (3D), download / upload / transfer (34–38), communication control
/// (28), authentication (29), DTC-setting control (85), and the programming session (10 02, with or
/// without the suppress-response bit). `neverApprovable` is checked before anything else in `mayApprove`.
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
        0x17,  // ReadStatusOfDTC (legacy)
        0x1a,  // ReadEcuIdentification (KWP)
        0x3e,  // TesterPresent
    ]

    /// DiagnosticSessionControl. Only the two read sessions go out without approval: the default session
    /// (10 01) and the extended diagnostic session (10 03), which by themselves change nothing. The
    /// programming session (10 02) is never sent. Every other session — safety system (10 04), a
    /// manufacturer's own — needs Pro mode and an individual approval (`mayApprove`).
    static let sessionService: UInt8 = 0x10
    static let readSessions: Set<UInt8> = [0x01, 0x03]
    /// 10 02: the way into reprogramming. Never approvable, whatever the suppress-response bit says.
    static let programmingSession: UInt8 = 0x02

    /// Services that are never sent, approved or not, Pro mode or not. Exactly the desktop's
    /// `NEVER_APPROVABLE_UDS` (`opencar/safety/policy.py`); a test holds the two lists together.
    static let neverApprovable: Set<UInt8> = [
        0x28,  // CommunicationControl
        0x29,  // Authentication
        0x34, 0x35, 0x36, 0x37, 0x38,  // RequestDownload / Upload, TransferData, TransferExit, FileTransfer
        0x3d,  // WriteMemoryByAddress
        0x85,  // ControlDTCSetting
    ]

    /// `10 02` / `10 82`, with or without further bytes.
    static func isProgrammingSession(_ payload: [UInt8]) -> Bool {
        payload.count >= 2 && payload[0] == sessionService && payload[1] & 0x7f == programmingSession
    }

    /// `10 01` or `10 03`, exactly two bytes. The suppress-positive-response bit is not accepted here: a
    /// session change whose answer is suppressed cannot be confirmed.
    static func isReadSession(_ payload: [UInt8]) -> Bool {
        payload.count == 2 && payload[0] == sessionService && readSessions.contains(payload[1])
    }

    /// Generic write / configuration primitives. Approvable only when Pro mode is on, and only one
    /// explicitly-confirmed request at a time. The non-read services of the desktop's
    /// `APPROVABLE_UDS | PRO_ONLY_UDS`; nothing of `neverApprovable` is in it.
    static let proWriteServices: Set<UInt8> = [
        0x14,  // ClearDiagnosticInformation
        0x23,  // ReadMemoryByAddress: a read by name, a way to copy keys out of an ECU in practice (`security`)
        0x11,  // ECUReset
        0x27,  // SecurityAccess (seed/key transport only; key supplied by the owner)
        0x2c,  // DynamicallyDefineDataIdentifier
        0x2e,  // WriteDataByIdentifier (coding / adaptation)
        0x2f,  // InputOutputControlByIdentifier (actuator tests)
        0x31,  // RoutineControl (service functions / basic settings)
    ]

    /// SAE J1979 Mode 04, clear the emission fault codes on every OBD ECU (owner, 2026-12-10: like every
    /// generic OBD app). Approvable without Pro mode, one confirmed request at a time, as on the desktop.
    /// Mode 08 (on-board control) stays prohibited.
    static let obdClear: UInt8 = 0x04
    /// SAE J1979-2's replacement for Mode 04 (group FFFF33 only; any other 14 stays Pro-only).
    static let udsEmissionClear: [UInt8] = [0x14, 0xFF, 0xFF, 0x33]

    enum Access: Equatable { case read, session, writePro, prohibited }

    static func classify(_ service: UInt8) -> Access {
        if readServices.contains(service) { return .read }
        if service == sessionService { return .session }
        if neverApprovable.contains(service) { return .prohibited }
        if proWriteServices.contains(service) { return .writePro }
        return .prohibited  // 0x83/0x84/0x86/0x87 and everything not listed above
    }

    /// Whether a request may be sent with no approval. This is the always-on read-only behaviour: the read
    /// services, and the two read sessions.
    static func isAllowedWithoutApproval(_ payload: [UInt8]) -> Bool {
        guard let service = payload.first else { return false }
        if service == sessionService { return isReadSession(payload) }
        return classify(service) == .read
    }

    /// Whether the owner may approve this exact request. Reads and read sessions: always. Mode 04: the
    /// confirmation is the gate. Everything else — writes, clears, resets, actuation, security access,
    /// memory reads, any other session — only in Pro mode. Security-access level 0 is not a real request.
    /// `neverApprovable` and the programming session: never. Mirrors desktop
    /// `SafetyPolicy.check_approvable(req, pro:)`.
    static func mayApprove(_ payload: [UInt8], pro: Bool) -> Bool {
        guard let service = payload.first else { return false }
        if neverApprovable.contains(service) || isProgrammingSession(payload) { return false }
        if service == obdClear { return payload.count == 1 }  // Mode 04: the user's confirmation is the gate
        // The OBD-on-UDS emission clear, exactly `14 FF FF 33`: Mode 04 by another name, same gate.
        if payload == udsEmissionClear { return true }
        switch classify(service) {
        case .prohibited:
            return false
        case .read:
            return true
        case .session:
            if isReadSession(payload) { return true }
            // Every other session (10 02 was refused above): Pro only, and a session type must be named.
            return pro && payload.count >= 2
        case .writePro:
            if !pro { return false }
            // 27 00 is not a valid security-access level; never used as a probe.
            if service == 0x27, payload.count >= 2, payload[1] & 0x7f == 0x00 { return false }
            return true
        }
    }

    /// The one question the adapter asks before any request leaves the phone (`Elm327Adapter.transmit`).
    /// `approved` is true only when the user confirmed this very action on screen; `pro` is the Pro-mode
    /// switch at that moment. A read needs neither. Nothing else is sent without both — except Mode 04,
    /// which needs the confirmation and not Pro mode (see `obdClear`).
    static func permits(_ payload: [UInt8], pro: Bool, approved: Bool) -> Bool {
        if isAllowedWithoutApproval(payload) { return true }
        return approved && mayApprove(payload, pro: pro)
    }

    /// Services that need the user's confirmation but not Pro mode. Exactly one, by the owner's decision.
    static let confirmOnlyServices: Set<UInt8> = [obdClear]
}
