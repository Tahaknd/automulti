import XCTest
@testable import OpenCar

/// OBDeleven wire codec — vectors from Bitwerk VAGKit / obd11-re, the same as the desktop engine's
/// tests/test_obdeleven.py. Also run outside Xcode with `swiftc` and an XCTest shim.
final class ObdElevenCodecTests: XCTestCase {
    func testWrapEscapes() {
        XCTAssertEqual(ObdElevenCodec.wrap([0x01, 0x04, 0x05, 0x0F]), [0x0F, 0x01, 0x05, 0x04, 0x05, 0x05, 0x05, 0x0F, 0x04])
    }

    func testKeyRotationAndFirstByte() {
        XCTAssertEqual(ObdElevenCodec.ror(0x81), 0xC0)
        XCTAssertEqual(ObdElevenCodec.ror(0x01), 0x80)
        XCTAssertEqual(ObdElevenCodec.scramble([0x00, 0x00], key: 0x81), [0x81, 0x81, 0xC0])
    }

    func testRoundTripChunked() throws {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let payload = (0..<Int.random(in: 1...80, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
            for scrambled in [true, false] {
                let wire = ObdElevenCodec.encode(payload, scrambled: scrambled)
                var d = ObdElevenDeframer()
                var frames: [[UInt8]] = []
                var i = 0
                while i < wire.count {
                    let n = min(Int.random(in: 1...20, using: &rng), wire.count - i)
                    frames += d.feed(Array(wire[i..<(i + n)]))
                    i += n
                }
                XCTAssertEqual(frames.count, 1)
                XCTAssertTrue(ObdElevenCodec.crcIsValid(frameBody: frames[0]))
                if scrambled || payload[0] & 0x80 == 0 {
                    XCTAssertEqual(ObdElevenCodec.decode(frameBody: frames[0]), payload)
                }
            }
        }
    }

    func testDeframerGarbageAndTwoFrames() {
        let a = ObdElevenCodec.encode([0x21, 0x00], key: 0x9A)
        let b = ObdElevenCodec.encode([0x21, 0x00, 0x03, 0x00, 0x62, 0xF1, 0x90], key: 0xC4)
        var d = ObdElevenDeframer()
        let frames = d.feed([0xAA, 0xBB] + a + b)
        XCTAssertEqual(frames.compactMap { ObdElevenCodec.decode(frameBody: $0) },
                       [[0x21, 0x00], [0x21, 0x00, 0x03, 0x00, 0x62, 0xF1, 0x90]])
        XCTAssertEqual(d.discarded, 2)
    }

    func testReplies() {
        XCTAssertEqual(ObdElevenReply([0x21, 0x00]), .accepted)
        XCTAssertEqual(ObdElevenReply([0x21, 0x01]), .failed(status: 0x01))
        XCTAssertEqual(ObdElevenReply([0x21, 0x00, 0x02, 0x00, 0x50, 0x03]), .response(status: 0, data: [0x50, 0x03]))
        XCTAssertEqual(ObdElevenReply([0x20, 0x00]), .protocolSelected(status: 0))
        XCTAssertEqual(ObdElevenReply([0x08, 0x00, 0x03]), .device(opcode: 0x08, status: 0, data: [0x03]))
    }

    func testCommandsAndSafeOpcodes() {
        XCTAssertEqual(ObdElevenCodec.setReceiveID(0x77E), [0x22, 0x00, 0x7E, 0x07, 0x00, 0x00])
        XCTAssertEqual(ObdElevenCodec.setTransmitID(0x18DA10F1, extended: true), [0x22, 0x01, 0xF1, 0x10, 0xDA, 0x98])
        XCTAssertEqual(ObdElevenCodec.request([0x10, 0x03]), [0x21, 0x02, 0x00, 0x10, 0x03])
        XCTAssertEqual(ObdElevenCodec.selectProtocol(.tp20), [0x20, 0x03])
        XCTAssertNil(ObdElevenCodec.deviceQuery(0x14), "adapter password write must never be built")
        XCTAssertNil(ObdElevenCodec.deviceQuery(0x16), "adapter voltage write must never be built")
        XCTAssertEqual(ObdElevenCodec.deviceQuery(0x15), [0x15])
        XCTAssertTrue(ObdElevenCodec.isResponsePending([0x7F, 0x22, 0x78]))
    }
}
