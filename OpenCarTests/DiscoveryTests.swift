import XCTest
@testable import OpenCar

/// The support-bitmap walk: per ECU, every range, and the same fingerprint set as before.
final class DiscoveryTests: XCTestCase {
    /// A scripted vehicle: request bytes → the frames that come back, in arrival order.
    private func car(_ replies: [[UInt8]: [(String, [UInt8])]]) -> (asked: () -> [[UInt8]], ask: ([UInt8]) async throws -> [EcuResponse]) {
        final class Log { var asked: [[UInt8]] = [] }
        let log = Log()
        return ({ log.asked }, { request in
            log.asked.append(request)
            guard let frames = replies[request] else { throw ElmError.noData("NO DATA") }
            return frames.map { EcuResponse(source: $0.0, payload: $0.1) }
        })
    }

    /// AUD-01. The misfire monitors are A2-AD. Reading only bases 00 and 20 never saw them.
    func testMode06WalkReachesTheMisfireMonitors() async {
        let (asked, ask) = car([
            [0x06, 0x00]: [("7E8", [0x46, 0x00, 0xC0, 0x00, 0x00, 0x01])],   // 01, 02, and "20 exists"
            [0x06, 0x20]: [("7E8", [0x46, 0x20, 0x80, 0x00, 0x00, 0x01])],   // 21, "40 exists"
            [0x06, 0x40]: [("7E8", [0x46, 0x40, 0x00, 0x00, 0x00, 0x01])],
            [0x06, 0x60]: [("7E8", [0x46, 0x60, 0x00, 0x00, 0x00, 0x01])],
            [0x06, 0x80]: [("7E8", [0x46, 0x80, 0x00, 0x00, 0x00, 0x01])],
            [0x06, 0xA0]: [("7E8", [0x46, 0xA0, 0x78, 0x00, 0x00, 0x00])],   // A2, A3, A4, A5; nothing after
        ])
        let result = await Discovery.walk(service: 0x06, ask: ask)
        XCTAssertEqual(asked().map { $0[1] }, [0x00, 0x20, 0x40, 0x60, 0x80, 0xA0], "stops when the last bit is clear")
        for mid in [UInt8(0xA2), 0xA3, 0xA4, 0xA5] {
            XCTAssertTrue(result.support.all.contains(mid), "misfire monitor \(String(format: "%02X", mid))")
        }
        XCTAssertTrue(result.support.all.contains(0x01))
        XCTAssertFalse(result.support.all.contains(0xA1))
    }

    func testWalkStopsWhenNoBitmapAnnouncesTheNext() async {
        let (asked, ask) = car([
            [0x06, 0x00]: [("7E8", [0x46, 0x00, 0xC0, 0x00, 0x00, 0x00])],
            [0x06, 0x20]: [("7E8", [0x46, 0x20, 0xFF, 0xFF, 0xFF, 0xFF])],   // must never be asked
        ])
        let result = await Discovery.walk(service: 0x06, ask: ask)
        XCTAssertEqual(asked(), [[0x06, 0x00]])
        XCTAssertEqual(result.support.all, [0x01, 0x02])
    }

    func testWalkAsksC0AndE0OnlyWhenAnnounced() async {
        var replies: [[UInt8]: [(String, [UInt8])]] = [:]
        for base in [UInt8(0x00), 0x20, 0x40, 0x60, 0x80, 0xA0, 0xC0] {
            replies[[0x01, base]] = [("7E8", [0x41, base, 0x00, 0x00, 0x00, 0x01])]
        }
        replies[[0x01, 0xE0]] = [("7E8", [0x41, 0xE0, 0x80, 0x00, 0x00, 0x01])]   // E1; the last bit has no next
        let (asked, ask) = car(replies)
        let result = await Discovery.walk(service: 0x01, ask: ask)
        XCTAssertEqual(asked().map { $0[1] }, Discovery.bases)
        XCTAssertTrue(result.support.all.contains(0xE1))
        // The old walk stopped at A0; the fingerprint set must not gain what it never had.
        XCTAssertFalse(result.firstResponder.contains(0xE1))
        XCTAssertEqual(result.firstResponder, [0x20, 0x40, 0x60, 0x80, 0xA0, 0xC0])
    }

    /// AUD-02. The transmission ECU answers first; the engine's PIDs must not be lost.
    func testBitmapsAreKeptPerECUAndUnited() async {
        let (_, ask) = car([
            [0x01, 0x00]: [
                ("7E9", [0x41, 0x00, 0x80, 0x00, 0x00, 0x00]),               // transmission: PID 01 only
                ("7E8", [0x41, 0x00, 0xBE, 0x1F, 0xA8, 0x13]),               // engine: 16 PIDs + "20 exists"
            ],
            [0x01, 0x20]: [("7E8", [0x41, 0x20, 0x80, 0x00, 0x00, 0x00])],   // 21
        ])
        let result = await Discovery.walk(service: 0x01, ask: ask)
        XCTAssertEqual(result.support.byECU["7E9"], [0x01])
        XCTAssertTrue(result.support.byECU["7E8"]?.contains(0x0C) ?? false)
        XCTAssertTrue(result.support.all.contains(0x0C), "the engine's RPM survives a transmission ECU answering first")
        XCTAssertTrue(result.support.all.contains(0x21), "the walk went on because one ECU announced the next range")
        XCTAssertEqual(result.support.primary, "7E8", "the ECU with the most PIDs")
        XCTAssertEqual(result.support.ecus(supporting: 0x01), ["7E8", "7E9"])
        XCTAssertEqual(result.support.ecus(supporting: 0x0C), ["7E8"])
        XCTAssertEqual(result.responders, ["7E8", "7E9"])
        // What earlier versions would have stored for this car: the first answer, and nothing more.
        XCTAssertEqual(result.firstResponder, [0x01])
    }

    func testAnswersThatAreNotBitmapsAreIgnored() async {
        let (_, ask) = car([
            [0x01, 0x00]: [
                ("7EA", [0x7F, 0x01, 0x11]),                                 // negative response
                ("7E9", [0x41, 0x20, 0xFF, 0xFF, 0xFF, 0xFF]),               // another identifier
                ("7E8", [0x41, 0x00, 0x08, 0x00, 0x00, 0x00]),               // PID 05
            ],
        ])
        let result = await Discovery.walk(service: 0x01, ask: ask)
        XCTAssertEqual(result.support.all, [0x05])
        XCTAssertEqual(result.responders, ["7E8", "7E9", "7EA"])
        XCTAssertEqual(result.firstResponder, [], "the old walk gave up on an undecodable first frame")
    }

    func testNoAnswerGivesAnEmptyMap() async {
        let (_, ask) = car([:])
        let result = await Discovery.walk(service: 0x06, ask: ask)
        XCTAssertTrue(result.support.isEmpty)
        XCTAssertNil(result.support.primary)
    }

    /// The value shown comes from an ECU that announced the PID, not from the first frame.
    func testAnswerIsTakenFromAnECUThatAnnouncedThePID() {
        var map = SupportMap()
        map.add(ecu: "7E8", [0x04, 0x05, 0x0C, 0x0D])
        map.add(ecu: "7E9", [0x0D, 0xA4])
        let both = [EcuResponse(source: "7E9", payload: [0x41, 0x0D, 0x20]), EcuResponse(source: "7E8", payload: [0x41, 0x0D, 0x21])]
        XCTAssertEqual(map.choose(both, for: 0x0D)?.source, "7E8", "both announced it: the primary ECU")
        XCTAssertEqual(map.choose(both, for: 0xA4)?.source, "7E9", "only the transmission announced the gear")
        XCTAssertEqual(map.choose(both, for: 0x0C)?.source, "7E8")
        XCTAssertEqual(map.choose(both, for: 0x5C)?.source, "7E9", "nobody announced it: fall back to the first answer")
        XCTAssertEqual(map.choose([both[0]], for: 0x0C)?.source, "7E9", "the announcing ECU stayed silent")
        XCTAssertNil(map.choose([], for: 0x0C))
        XCTAssertEqual(SupportMap().choose(both, for: 0x0C)?.source, "7E9", "no map: the first answer, as before")
    }

    func testPrimaryIgnoresBitmapIdentifiersAndBreaksTiesByAddress() {
        var map = SupportMap()
        map.add(ecu: "7E9", [0x01, 0x20, 0x40, 0x60])
        map.add(ecu: "7E8", [0x01, 0x0C])
        XCTAssertEqual(map.primary, "7E8", "two data PIDs beat one data PID and three 'next bitmap' bits")
        map.add(ecu: "7E9", [0x0D])
        XCTAssertEqual(map.primary, "7E8", "a tie goes to the lower address")
    }
}
