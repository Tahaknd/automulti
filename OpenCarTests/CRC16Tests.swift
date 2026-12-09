import XCTest
@testable import OpenCar

/// CRC-16 vectors shared with the desktop engine (automulti.com/docs/vag-coding-knowledge.json).
/// Also verified outside Xcode with `swiftc` on the pure source (Xcode not installed in the authoring env).
final class CRC16Tests: XCTestCase {
    func testCcittFalseDatasetVectors() {
        XCTAssertEqual(CRC16.ccittFalse([0x00]), 0xE1F0)
        XCTAssertEqual(CRC16.ccittFalse([0x02]), 0xC1B2)
        XCTAssertEqual(CRC16.ccittFalse([0x05]), 0xB155)
        XCTAssertEqual(CRC16.ccittFalse([0x07]), 0x9117)
        XCTAssertEqual(CRC16.ccittFalseBytes([0x00]), [0xE1, 0xF0])
    }

    func testXmodemStandardCheck() {
        XCTAssertEqual(CRC16.xmodem(Array("123456789".utf8)), 0x31C3)
    }
}
