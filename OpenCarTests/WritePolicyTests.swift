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
        XCTAssertEqual(WritePolicy.classify(0x34), .writePro)
        XCTAssertEqual(WritePolicy.classify(0x28), .prohibited)
        XCTAssertEqual(WritePolicy.classify(0x85), .prohibited)
    }

    func testReadOnlyDefaultIsUnchanged() {
        XCTAssertTrue(WritePolicy.isAllowedWithoutApproval([0x22, 0xf1, 0x90]))
        XCTAssertTrue(WritePolicy.isAllowedWithoutApproval([0x10, 0x03]))
        XCTAssertFalse(WritePolicy.isAllowedWithoutApproval([0x2e, 0xf1, 0x90, 0x00]))
        XCTAssertFalse(WritePolicy.isAllowedWithoutApproval([0x14, 0xff, 0xff, 0xff]))
    }

    func testWritesNeedProMode() {
        for s: UInt8 in [0x14, 0x11, 0x2c, 0x2e, 0x2f, 0x31, 0x34, 0x35, 0x36, 0x37, 0x3d] {
            XCTAssertFalse(WritePolicy.mayApprove([s, 0x01, 0x02], pro: false), "service \(s) must need pro")
            XCTAssertTrue(WritePolicy.mayApprove([s, 0x01, 0x02], pro: true), "service \(s) approvable in pro")
        }
    }

    func testSecurityAccessIsSeedKeyTransportOnly() {
        XCTAssertFalse(WritePolicy.mayApprove([0x27, 0x00], pro: true))  // level 0 is not a request
        XCTAssertTrue(WritePolicy.mayApprove([0x27, 0x01], pro: true))   // real level, key supplied by owner
        XCTAssertFalse(WritePolicy.mayApprove([0x27, 0x01], pro: false))
    }

    func testProgrammingSessionGatedOnProMode() {
        XCTAssertFalse(WritePolicy.mayApprove([0x10, 0x02], pro: false))
        XCTAssertTrue(WritePolicy.mayApprove([0x10, 0x02], pro: true))
        XCTAssertTrue(WritePolicy.mayApprove([0x10, 0x03], pro: false))
    }

    func testProhibitedNeverApprovable() {
        XCTAssertFalse(WritePolicy.mayApprove([0x28, 0x00], pro: true))
        XCTAssertFalse(WritePolicy.mayApprove([0x85, 0x02], pro: true))
        XCTAssertFalse(WritePolicy.mayApprove([], pro: true))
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
