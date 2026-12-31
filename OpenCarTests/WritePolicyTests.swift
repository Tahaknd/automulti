import XCTest
@testable import OpenCar

/// Tests for the two-tier write policy (`WritePolicy`), the iOS mirror of the desktop engine's
/// `SafetyPolicy` pro-mode model and the shared contract `automulti.com/docs/obd-core.md`.
///
/// The same assertions were run outside Xcode from a scratch Swift program (`swiftc` on the pure Core
/// source), since Xcode is not installed in the authoring environment. Pro mode widens *what may be
/// approved*; it never opens the no-approval read-only path, and the turnkey immobilizer/airbag procedures
/// and key-derivation/SFD cracking are not representable here at all (they are procedures, not service bytes).
final class WritePolicyTests: XCTestCase {

    func testClassification() {
        XCTAssertEqual(WritePolicy.classify(0x22), .read)
        XCTAssertEqual(WritePolicy.classify(0x19), .read)
        XCTAssertEqual(WritePolicy.classify(0x10), .session)
        XCTAssertEqual(WritePolicy.classify(0x2e), .writePro)
        XCTAssertEqual(WritePolicy.classify(0x31), .writePro)
        XCTAssertEqual(WritePolicy.classify(0x34), .prohibited)
        XCTAssertEqual(WritePolicy.classify(0x3d), .prohibited)
        XCTAssertEqual(WritePolicy.classify(0x28), .prohibited)
        XCTAssertEqual(WritePolicy.classify(0x85), .prohibited)
    }

    func testReadOnlyDefaultIsUnchanged() {
        XCTAssertTrue(WritePolicy.isAllowedWithoutApproval([0x22, 0xf1, 0x90]))
        XCTAssertTrue(WritePolicy.isAllowedWithoutApproval([0x10, 0x03]))
        XCTAssertFalse(WritePolicy.isAllowedWithoutApproval([0x10, 0x02]))
        XCTAssertFalse(WritePolicy.isAllowedWithoutApproval([0x2e, 0xf1, 0x90, 0x00]))
        XCTAssertFalse(WritePolicy.isAllowedWithoutApproval([0x14, 0xff, 0xff, 0xff]))
    }

    func testWritesNeedProMode() {
        for s: UInt8 in [0x14, 0x11, 0x23, 0x2c, 0x2e, 0x2f, 0x31] {
            XCTAssertFalse(WritePolicy.mayApprove([s, 0x01, 0x02], pro: false), "service \(s) must need pro")
            XCTAssertTrue(WritePolicy.mayApprove([s, 0x01, 0x02], pro: true), "service \(s) approvable in pro")
        }
    }

    func testSecurityAccessIsSeedKeyTransportOnly() {
        XCTAssertFalse(WritePolicy.mayApprove([0x27, 0x00], pro: true))  // level 0 is not a request
        XCTAssertTrue(WritePolicy.mayApprove([0x27, 0x01], pro: true))   // real level, key supplied by owner
        XCTAssertFalse(WritePolicy.mayApprove([0x27, 0x01], pro: false))
    }

    /// The owner's rule, the desktop's `NEVER_APPROVABLE_UDS`: memory write, download / upload / transfer,
    /// communication control, authentication and DTC-setting control are never sent — not approved, not
    /// in Pro mode, with any sub-function and any length.
    func testNeverApprovableServicesAreRefusedInEveryMode() {
        // The desktop's list, written out: a change on either side has to be made on both.
        let desktop: Set<UInt8> = [0x28, 0x29, 0x34, 0x35, 0x36, 0x37, 0x38, 0x3D, 0x85]
        XCTAssertEqual(WritePolicy.neverApprovable, desktop)
        XCTAssertTrue(WritePolicy.neverApprovable.isDisjoint(with: WritePolicy.proWriteServices))
        XCTAssertTrue(WritePolicy.neverApprovable.isDisjoint(with: WritePolicy.readServices))
        for service in desktop.sorted() {
            let tag = String(service, radix: 16)
            XCTAssertEqual(WritePolicy.classify(service), .prohibited, tag)
            for sub in 0...0xFF {
                let shapes: [[UInt8]] = [[service], [service, UInt8(sub)], [service, UInt8(sub), 0x00, 0x00],
                                         [service, UInt8(sub), 0x44, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x10]]
                for payload in shapes {
                    for pro in [false, true] {
                        XCTAssertFalse(WritePolicy.mayApprove(payload, pro: pro), "\(tag) \(sub) pro \(pro)")
                        for approved in [false, true] {
                            XCTAssertFalse(WritePolicy.permits(payload, pro: pro, approved: approved), "\(tag) \(sub)")
                        }
                    }
                    XCTAssertFalse(WritePolicy.isAllowedWithoutApproval(payload), tag)
                }
            }
        }
    }

    /// One test per service of the list, so a failure names the service.
    func testCommunicationControl28IsNeverApprovable() { assertNever([0x28, 0x03, 0x01]) }
    func testAuthentication29IsNeverApprovable() { assertNever([0x29, 0x01, 0x00]) }
    func testRequestDownload34IsNeverApprovable() { assertNever([0x34, 0x00, 0x44, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00]) }
    func testRequestUpload35IsNeverApprovable() { assertNever([0x35, 0x00, 0x44, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00]) }
    func testTransferData36IsNeverApprovable() { assertNever([0x36, 0x01, 0xDE, 0xAD]) }
    func testTransferExit37IsNeverApprovable() { assertNever([0x37]) }
    func testFileTransfer38IsNeverApprovable() { assertNever([0x38, 0x01, 0x00, 0x01, 0x41]) }
    func testWriteMemory3DIsNeverApprovable() { assertNever([0x3D, 0x14, 0x00, 0x00, 0x10, 0x00, 0x01, 0xFF]) }
    func testControlDTCSetting85IsNeverApprovable() { assertNever([0x85, 0x02]) }

    private func assertNever(_ payload: [UInt8], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(WritePolicy.mayApprove(payload, pro: true), file: file, line: line)
        XCTAssertFalse(WritePolicy.mayApprove(payload, pro: false), file: file, line: line)
        XCTAssertFalse(WritePolicy.permits(payload, pro: true, approved: true), file: file, line: line)
        XCTAssertFalse(WritePolicy.isAllowedWithoutApproval(payload), file: file, line: line)
    }

    /// 10 02 is never sent: not in Pro mode, not approved, not with the suppress-response bit, not with
    /// trailing bytes. The two read sessions and, in Pro mode, the other sessions are unaffected.
    func testProgrammingSessionIsNeverApprovable() {
        for payload: [UInt8] in [[0x10, 0x02], [0x10, 0x82], [0x10, 0x02, 0x00], [0x10, 0x82, 0x00]] {
            for pro in [false, true] {
                XCTAssertFalse(WritePolicy.mayApprove(payload, pro: pro), Bytes.hex(payload))
                XCTAssertFalse(WritePolicy.permits(payload, pro: pro, approved: true), Bytes.hex(payload))
                XCTAssertFalse(WritePolicy.permits(payload, pro: pro, approved: false), Bytes.hex(payload))
            }
            XCTAssertTrue(WritePolicy.isProgrammingSession(payload))
        }
        XCTAssertTrue(WritePolicy.mayApprove([0x10, 0x03], pro: false))
        XCTAssertTrue(WritePolicy.mayApprove([0x10, 0x01], pro: false))
        XCTAssertTrue(WritePolicy.mayApprove([0x10, 0x04], pro: true), "another session stays a Pro-mode approval")
        XCTAssertFalse(WritePolicy.mayApprove([0x10, 0x04], pro: false))
        XCTAssertFalse(WritePolicy.isProgrammingSession([0x10, 0x03]))
        XCTAssertFalse(WritePolicy.isProgrammingSession([0x10]))
    }

    /// Only the default and the extended diagnostic session are read sessions. Every other `10 xx` needs
    /// Pro mode and the user's approval of that very request — except the programming session, which is
    /// never sent at all.
    func testOnlyTheTwoReadSessionsGoWithoutApproval() {
        for sub in 0...0xFF {
            let payload: [UInt8] = [0x10, UInt8(sub)]
            let readSession = sub == 0x01 || sub == 0x03
            XCTAssertEqual(WritePolicy.isAllowedWithoutApproval(payload), readSession, "10 \(String(sub, radix: 16))")
            XCTAssertEqual(WritePolicy.permits(payload, pro: true, approved: false), readSession)
            XCTAssertEqual(WritePolicy.permits(payload, pro: false, approved: true), readSession)
            XCTAssertEqual(WritePolicy.permits(payload, pro: true, approved: true), sub & 0x7F != 0x02,
                           "10 \(String(sub, radix: 16))")
        }
        XCTAssertFalse(WritePolicy.permits([0x10, 0x02], pro: true, approved: true), "10 02 never, in any mode")
        XCTAssertFalse(WritePolicy.permits([0x10, 0x02], pro: false, approved: true), "10 02 never without Pro mode")
        XCTAssertFalse(WritePolicy.permits([0x10, 0x02], pro: true, approved: false), "10 02 never without approval")
        XCTAssertFalse(WritePolicy.permits([0x10, 0x82], pro: false, approved: true), "nor with the suppress bit")
        // Not a session request at all: no sub-function, or trailing bytes on a read session.
        XCTAssertFalse(WritePolicy.isAllowedWithoutApproval([0x10]))
        XCTAssertFalse(WritePolicy.isAllowedWithoutApproval([0x10, 0x03, 0x00]))
        XCTAssertFalse(WritePolicy.permits([0x10], pro: true, approved: true))
    }

    /// ReadMemoryByAddress is a read by name only: it can copy keys out of an ECU.
    func testReadMemoryByAddressIsNotARead() {
        XCTAssertEqual(WritePolicy.classify(0x23), .writePro)
        XCTAssertFalse(WritePolicy.isAllowedWithoutApproval([0x23, 0x14, 0x00, 0x00, 0x00, 0x00, 0x10]))
        XCTAssertFalse(WritePolicy.permits([0x23, 0x14, 0x00, 0x00, 0x00, 0x00, 0x10], pro: false, approved: true))
        XCTAssertFalse(WritePolicy.permits([0x23, 0x14, 0x00, 0x00, 0x00, 0x00, 0x10], pro: true, approved: false))
    }

    /// Every service of `uds/services.json`, with every sub-function value: whatever the package does not
    /// class as a read is never sent without the user's approval, and never without Pro mode — with the
    /// two stated exceptions and no other: the read sessions 10 01 / 10 03 (no approval), and Mode 04
    /// (approval, no Pro mode).
    func testEveryNonReadServiceOfThePackageIsGated() throws {
        let services = TestData.package.services.values.sorted { $0.sid < $1.sid }
        XCTAssertEqual(services.count, 54)
        var gated = 0
        for service in services {
            for sub in 0...0xFF {
                let subfunction = UInt8(sub)
                // One byte for the OBD modes without a parameter, otherwise service + one byte + filler.
                let shapes: [[UInt8]] = [[service.sid], [service.sid, subfunction], [service.sid, subfunction, 0x00, 0x00]]
                let access = service.hasSubfunction ? service.access(subfunction: subfunction & 0x7F) : service.access
                for payload in shapes {
                    let tag = "\(Bytes.hex(payload)) (\(access))"
                    if access == "read" {
                        // A read in the package is a read here or not sent at all — never something to approve.
                        XCTAssertNotEqual(WritePolicy.classify(service.sid), .writePro, tag)
                        continue
                    }
                    if WritePolicy.isReadSession(payload) {
                        XCTAssertEqual(access, "session", tag)
                        continue
                    }
                    gated += 1
                    XCTAssertFalse(WritePolicy.isAllowedWithoutApproval(payload), tag)
                    XCTAssertFalse(WritePolicy.permits(payload, pro: true, approved: false), "\(tag): sent without approval")
                    XCTAssertFalse(WritePolicy.permits(payload, pro: false, approved: false), tag)
                    if WritePolicy.confirmOnlyServices.contains(service.sid) {
                        XCTAssertEqual(access, "clear", tag)
                    } else {
                        XCTAssertFalse(WritePolicy.permits(payload, pro: false, approved: true), "\(tag): approvable without Pro mode")
                        XCTAssertFalse(WritePolicy.mayApprove(payload, pro: false), tag)
                    }
                }
            }
        }
        XCTAssertGreaterThan(gated, 20_000)
        XCTAssertEqual(WritePolicy.confirmOnlyServices, [0x04])
        // The other direction: everything this policy calls a read is a read in the package.
        for sid in WritePolicy.readServices {
            XCTAssertEqual(TestData.package.service(sid)?.access, "read", String(sid, radix: 16))
        }
        // And the sub-function classes the package states.
        let session = try XCTUnwrap(TestData.package.service(0x10))
        XCTAssertEqual(session.access(subfunction: 0x02), "flash")
        XCTAssertEqual(session.access(subfunction: 0x03), "session")
    }


    func testProhibitedNeverApprovable() {
        XCTAssertFalse(WritePolicy.mayApprove([0x28, 0x00], pro: true))
        XCTAssertFalse(WritePolicy.mayApprove([0x85, 0x02], pro: true))
        XCTAssertFalse(WritePolicy.mayApprove([], pro: true))
    }

    /// AUD-25: a speed that is not known is not a speed of zero.
    func testUnknownSpeedIsNotStandingStill() {
        XCTAssertEqual(Stationary.verdict([]), .unknown)
        XCTAssertEqual(Stationary.verdict([EcuResponse(source: "7E8", payload: [0x7F, 0x01, 0x12])]), .unknown)
        XCTAssertEqual(Stationary.verdict([EcuResponse(source: "7E8", payload: [0x41, 0x0C, 0x00, 0x00])]), .unknown)
        XCTAssertEqual(Stationary.verdict([EcuResponse(source: "7E8", payload: [0x41, 0x0D, 0x00])]), .stationary)
        XCTAssertEqual(Stationary.verdict([EcuResponse(source: "7E8", payload: [0x41, 0x0D, 0x00]),
                                           EcuResponse(source: "7E9", payload: [0x41, 0x0D, 0x05])]), .moving(5))
        XCTAssertFalse(Stationary.Verdict.unknown.allowsWrites)
        XCTAssertFalse(Stationary.Verdict.moving(3).allowsWrites)
        let now = Date()
        XCTAssertEqual(Stationary.verdict(speed: nil, takenAt: nil, now: now), .unknown)
        XCTAssertEqual(Stationary.verdict(speed: 0, takenAt: now.addingTimeInterval(-1), now: now), .stationary)
        XCTAssertEqual(Stationary.verdict(speed: 0, takenAt: now.addingTimeInterval(-30), now: now), .unknown, "an old zero is not a zero")
        XCTAssertEqual(Stationary.verdict(speed: 12, takenAt: now, now: now), .moving(12))
    }

    /// The desktop's list (`services/while_driving.py`).
    func testWhatMayBeWrittenWhileDriving() {
        for (id, family) in [("773", .vag), ("70e", .vag), ("6F1:63", .bmw), ("6F1:40", .bmw), ("745", .renault), ("745", nil)] as [(String, ScanFamily?)] {
            XCTAssertTrue(Stationary.Verdict.moving(90).allowsWrite(to: id, family: family), id)
            XCTAssertFalse(Stationary.Verdict.unknown.allowsWrite(to: id, family: family), id)
        }
        for (id, family) in [("7E0", .vag), ("713", .vag), ("712", .vag), ("715", .vag), ("710", .vag), ("7A1", .vag), ("773", nil), ("773", .other),
                             ("6F1:12", .bmw), ("6F1:29", .bmw), ("6F1:30", .bmw), ("6F1:01", .bmw), ("63", .bmw)] as [(String, ScanFamily?)] {
            XCTAssertFalse(Stationary.Verdict.moving(5).allowsWrite(to: id, family: family), id)
            XCTAssertTrue(Stationary.Verdict.stationary.allowsWrite(to: id, family: family), id)
        }
    }

    func testObdClearNeedsOnlyConfirmation() {
        XCTAssertTrue(WritePolicy.mayApprove([0x04], pro: false))     // Mode 04, after the user confirmed it
        XCTAssertFalse(WritePolicy.mayApprove([0x04, 0x01], pro: true))
        XCTAssertFalse(WritePolicy.isAllowedWithoutApproval([0x04]))  // never sent without that confirmation
        XCTAssertFalse(WritePolicy.mayApprove([0x08, 0x01], pro: true))  // Mode 08 stays prohibited
        XCTAssertFalse(WritePolicy.mayApprove([0x14, 0xff, 0xff, 0xff], pro: false))  // module clear needs Pro
    }

    func testIdsMustFitTheBus() {
        XCTAssertTrue(Elm327Adapter.idFits("7E0", headerLen: 3))
        XCTAssertTrue(Elm327Adapter.idFits("6F1:12", headerLen: 3))
        XCTAssertFalse(Elm327Adapter.idFits("18DA10F1", headerLen: 3))
        XCTAssertTrue(Elm327Adapter.idFits("18DA10F1", headerLen: 8))
        XCTAssertFalse(Elm327Adapter.idFits("7E0", headerLen: 8))
    }
}
