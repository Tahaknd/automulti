import XCTest
@testable import OpenCar

/// The package's ELM327 reply vectors and response-pending sequences against `ElmReply` and
/// `ResponsePending`.
final class ElmReplyTests: XCTestCase {
    private var pack: DataPackage { TestData.package }

    private func settings(_ json: [String: Any]) -> ElmReply.Settings {
        var s = ElmReply.Settings()
        s.headers = json["headers"] as? Bool ?? true
        s.can = json["can"] as? Bool ?? true
        s.idBits = json["id_bits"] as? Int ?? 11
        return s
    }

    /// Every vector of `vectors/elm_responses.json`: messages, sender, order, error key and partial flag.
    func testElmResponseVectors() throws {
        let vectors = try TestData.vectors("elm_responses")
        XCTAssertEqual(vectors.count, 85)
        XCTAssertEqual(pack.elmErrors.count, 28)
        for v in vectors {
            let name = v["name"] as? String ?? "?"
            let expect = try XCTUnwrap(v["expect"] as? [String: Any], name)
            let parsed = ElmReply.parse(try XCTUnwrap(v["raw"] as? String), request: v["request"] as? String,
                                        settings: settings(v["settings"] as? [String: Any] ?? [:]), errors: pack.elmErrors)
            if let want = expect["messages"] as? [[String: Any]] {
                XCTAssertEqual(parsed.messages.map { Bytes.hex($0.payload).replacingOccurrences(of: " ", with: "") }, want.map { $0["data"] as? String ?? "" }, name)
                XCTAssertEqual(parsed.messages.map(\.source), want.map { $0["ecu"] as? String ?? "" }, name)
                XCTAssertEqual(parsed.partial, expect["partial"] as? Bool ?? false, "\(name): partial")
                if expect.keys.contains("error") {
                    XCTAssertEqual(parsed.error.flatMap { $0.isStatus ? nil : $0.key }, expect["error"] as? String, "\(name): error")
                }
            } else {
                XCTAssertEqual(parsed.messages, [], name)
                XCTAssertEqual(parsed.error?.key, expect["error"] as? String, name)
            }
        }
    }

    /// The compiled-in table is only for a package that cannot be read; it has to classify like the file.
    func testFallbackTableAgreesWithThePackage() throws {
        let byKey = Dictionary(pack.elmErrors.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        for entry in ElmReply.fallbackErrors {
            let real = try XCTUnwrap(byKey[entry.key], entry.key)
            XCTAssertEqual([entry.match, entry.pattern, entry.action], [real.match, real.pattern, real.action], entry.key)
        }
        let order = pack.elmErrors.map(\.key)
        let positions = ElmReply.fallbackErrors.compactMap { order.firstIndex(of: $0.key) }
        XCTAssertEqual(positions, positions.sorted(), "same order: first match wins")
    }

    func testWhatTheCallerGets() throws {
        let errors = pack.elmErrors
        func responses(_ raw: String) throws -> [EcuResponse] { try ElmReply.parse(raw, errors: errors).responses() }
        XCTAssertThrowsError(try responses("NO DATA\r\r>")) { XCTAssertNotNil($0 as? ElmError); if case ElmError.noData = $0 {} else { XCTFail("\($0)") } }
        XCTAssertThrowsError(try responses("\r>")) { if case ElmError.noData = $0 {} else { XCTFail("\($0)") } }
        XCTAssertThrowsError(try responses("SEARCHING...\rUNABLE TO CONNECT\r\r>")) {
            guard case ElmError.reported(let fault) = $0 else { return XCTFail("\($0)") }
            XCTAssertEqual(fault.key, "unable_to_connect")
        }
        XCTAssertThrowsError(try responses("LP ALERT\r>")) {
            guard case ElmError.reported(let fault) = $0 else { return XCTFail("\($0)") }
            XCTAssertTrue(fault.needsReinit)
        }
        // A first frame and nothing after it: an answer was lost, which is not the same as silence.
        XCTAssertThrowsError(try responses("7E8 10 14 49 02 01 57 56 57\r\r>")) { if case ElmError.adapter = $0 {} else { XCTFail("\($0)") } }
        // One ECU's bad line does not cost the other ECU's answer.
        XCTAssertEqual(try responses("7E8 06 41 00 BE 1F A8 13\r7E9 06 41 00 <DATA ERROR\r\r>").map(\.source), ["7E8"])
        // BMW extended addressing: the address byte is dropped before the PCI.
        var ext = ElmReply.Settings(); ext.extRx = 0xF1
        XCTAssertEqual(ElmReply.parse("612F1037F2231\r>", settings: ext, errors: errors).messages.first?.payload, [0x7F, 0x22, 0x31])
        // A reserved frame type (PCI 4–F) is ignored without a word: the answer beside it is whole.
        let reserved = ElmReply.parse("7E8 06 41 00 BE 1F A8 13\r7E8 40 11 22 33\r7E9 F0 00\r\r>", errors: errors)
        XCTAssertEqual(reserved.messages.map(\.source), ["7E8"])
        XCTAssertFalse(reserved.partial)
    }

    /// The five `sequences` of `vectors/uds_nrc.json`.
    func testResponsePendingSequences() throws {
        let sequences = try TestData.vectors("uds_nrc", list: "sequences")
        XCTAssertEqual(sequences.count, 5)
        for s in sequences {
            let frames = try XCTUnwrap(s["frames"] as? [String]).map { TestData.bytes($0) }
            let tag = "\(s["frames"] ?? "")"
            if let after = s["retry_after"] as? String {
                // The first frame asks for a repeat; the rest answers the request sent again.
                let index = try XCTUnwrap(frames.firstIndex(of: TestData.bytes(after)))
                XCTAssertEqual(ResponsePending.run(Array(frames[...index])), .retry(after: TestData.bytes(after), pendingCount: 0), tag)
                XCTAssertEqual(ResponsePending.run(Array(frames[(index + 1)...])), .final(frames[index + 1], pendingCount: 0), tag)
                continue
            }
            let pending = try XCTUnwrap(s["pending_count"] as? Int, tag)
            if let final = s["final"] as? String {
                XCTAssertEqual(ResponsePending.run(frames), .final(TestData.bytes(final), pendingCount: pending), tag)
                if let nrc = s["nrc"] as? String {
                    XCTAssertEqual(TestData.bytes(final).last, TestData.bytes(nrc).first, tag)
                    XCTAssertEqual(pack.nrc(TestData.bytes(nrc)[0])?.action, s["action"] as? String, tag)
                }
            } else {
                XCTAssertNotNil(s["timeout"], tag)
                XCTAssertEqual(ResponsePending.run(frames), .timedOut(pendingCount: pending), "\(tag): a timeout, not the 0x78")
            }
        }
        XCTAssertEqual(ResponsePending.extraWait(pendingSeen: 0), 0)
        XCTAssertGreaterThan(ResponsePending.extraWait(pendingSeen: 1), ResponsePending.p2Star)
        XCTAssertEqual(ResponsePending.extraWait(pendingSeen: ResponsePending.maxPending + 1), 0, "bounded")
    }

    /// What the adapter looks at after a timeout to decide whether to keep waiting.
    func testPendingCountOnAnUnfinishedBlock() {
        XCTAssertEqual(ElmReply.pendingCount("7E8 03 7F 22 78\r"), 1)
        XCTAssertEqual(ElmReply.pendingCount("7E8037F2278\r7E8037F2278\r"), 2)
        XCTAssertEqual(ElmReply.pendingCount("7E8 03 7F 22 31\r"), 0, "a refusal is not pending")
        XCTAssertEqual(ElmReply.pendingCount("7E8 10 14 62 F1 90 41 42 43\r7E8 21 7F 22 78 00 00 00 00\r"), 0, "data that looks like it is not")
        XCTAssertEqual(ElmReply.pendingCount(""), 0)
        var wide = ElmReply.Settings(); wide.idBits = 29
        XCTAssertEqual(ElmReply.pendingCount("18 DA F1 10 03 7F 22 78\r", settings: wide), 1)
        var ext = ElmReply.Settings(); ext.extRx = 0xF1
        XCTAssertEqual(ElmReply.pendingCount("612 F1 03 7F 22 78\r", settings: ext), 1)
        var kline = ElmReply.Settings(); kline.can = false
        XCTAssertEqual(ElmReply.pendingCount("83 F1 10 7F 21 78 9C\r", settings: kline), 1)
    }

    /// In one block the parser hides a pending frame only when that ECU's answer follows.
    func testPendingFramesInABlock() {
        let errors = pack.elmErrors
        let done = ElmReply.parse("7E8 03 7F 22 78\r7E8 03 7F 22 78\r7E8 04 62 F1 87 31\r\r>", errors: errors)
        XCTAssertEqual(done.messages.map(\.payload), [[0x62, 0xF1, 0x87, 0x31]])
        let waiting = ElmReply.parse("7E8 03 7F 22 78\r7E8 03 7F 22 78\r\r>", errors: errors)
        XCTAssertEqual(waiting.messages.map(\.payload), [[0x7F, 0x22, 0x78]])
        let two = ElmReply.parse("7E8 03 7F 22 78\r7E9 04 62 F1 87 31\r\r>", errors: errors)
        XCTAssertEqual(two.messages.map(\.source), ["7E8", "7E9"], "another ECU's answer does not finish this one")
    }
}

/// ISO 15765-4 §11: on legislated OBD every diagnostic frame has DLC 8 and a receiver ignores shorter ones.
final class ElmReplyDLCTests: XCTestCase {
    private var obd: ElmReply.Settings { var s = ElmReply.Settings(); s.dlc8 = true; return s }

    /// One ECU pads (an eight-byte frame carrying less than it could), another sends a short frame: the
    /// padded one proves the bus is conformant, so the short answer is not legislated OBD and is dropped.
    func testAShortFrameIsDroppedWhenAnotherECUVisiblyPads() {
        let block = "7E8 06 41 00 BE 3F A8 13 00\r7E9 06 41 00 80 00 00 01\r\r>"
        let parsed = ElmReply.parse(block, request: "0100", settings: obd)
        XCTAssertEqual(parsed.messages.map(\.source), ["7E8"])
        XCTAssertEqual(parsed.shortIgnored, ["7E9"])
        XCTAssertFalse(parsed.shortDLC)
        XCTAssertTrue(parsed.partial, "something was discarded")
        // Not asked for (a request to one module): both are read, nothing is flagged.
        let plain = ElmReply.parse(block, request: "0100")
        XCTAssertEqual(plain.messages.map(\.source), ["7E8", "7E9"])
        XCTAssertEqual(plain.shortIgnored, [])
    }

    /// Nobody pads: not conformant, but it is the only answer there is. Read, and flagged.
    func testShortFramesAreReadAndFlaggedWhenNobodyPads() {
        let parsed = ElmReply.parse("7E8 06 41 00 BE 3F A8 13\r7E9 06 41 00 80 00 00 01\r\r>", request: "0100", settings: obd)
        XCTAssertEqual(parsed.messages.map(\.source), ["7E8", "7E9"])
        XCTAssertTrue(parsed.shortDLC)
        XCTAssertEqual(parsed.shortIgnored, [])
        XCTAssertFalse(parsed.partial)
    }

    /// A full frame alone proves nothing: seven payload bytes fill it without padding. So a short frame
    /// beside it is still read.
    func testAFullUnpaddedFrameIsNotProofOfPadding() {
        let parsed = ElmReply.parse("7E8 07 41 00 BE 3F A8 13 00\r7E9 03 41 0D 00\r\r>", settings: obd)
        XCTAssertEqual(parsed.messages.map(\.source), ["7E8", "7E9"])
        XCTAssertTrue(parsed.shortDLC)
    }

    /// Multi-frame: a last consecutive frame padded past the announced length counts as padding; a short
    /// last consecutive frame makes its sender short.
    func testMultiFrameAnswers() {
        let padded = "7E8 10 0A 49 02 01 41 42 43\r7E8 21 44 45 46 47 AA AA AA\r"
        let short = "7E9 10 0A 49 02 01 41 42 43\r7E9 21 44 45 46 47\r"
        let both = ElmReply.parse(padded + short + "\r>", settings: obd)
        XCTAssertEqual(both.messages.map(\.source), ["7E8"])
        XCTAssertEqual(both.shortIgnored, ["7E9"])
        let alone = ElmReply.parse(short + "\r>", settings: obd)
        XCTAssertEqual(alone.messages.map(\.payload), [[0x49, 0x02, 0x01, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47]])
        XCTAssertTrue(alone.shortDLC)
    }

    /// All conformant: nothing to say.
    func testConformantRepliesAreUntouched() {
        let parsed = ElmReply.parse("7E8 06 41 00 BE 3F A8 13 00\r7E9 06 41 00 80 00 00 01 55\r\r>", settings: obd)
        XCTAssertEqual(parsed.messages.count, 2)
        XCTAssertFalse(parsed.shortDLC)
        XCTAssertEqual(parsed.shortIgnored, [])
    }
}
