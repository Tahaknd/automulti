import XCTest
@testable import OpenCar

/// Contact that never became a session (share v3), and the pieces it shares with a session: the reason it ended,
/// the write journal and the traffic, all without the VIN's serial or the adapter's address.
///
/// Xcode is not installed in the authoring environment, so the same assertions were also compiled with `swiftc` and
/// run from a scratch program; see the PR notes.
final class ShareAttemptTests: XCTestCase {
    private let vin = "VF1HJD20X12345678"
    private let client = SharePayload.Client(appVersion: "1.5", osVersion: "26.1", locale: "tr-TR")

    private func capture(host: String? = "192.168.0.10", vin: String? = nil,
                         writes: [WriteJournal.Entry] = []) -> ShareCapture {
        ShareCapture(
            sessionID: "11111111-2222-4333-8444-555555555555",
            lines: [
                .init(at: Date(timeIntervalSince1970: 1), dir: "tx", text: "0902"),
                .init(at: Date(timeIntervalSince1970: 2), dir: "rx", text: "49 02 01 56 46"),
                .init(at: Date(timeIntervalSince1970: 3), dir: "error",
                      text: "192.168.0.10:35000 refused; peripheral 0F0E0D0C-1111-2222-3333-444455556666"),
                .init(at: Date(timeIntervalSince1970: 4), dir: "tx", text: "0100"),
                .init(at: Date(timeIntervalSince1970: 5), dir: "rx", text: "41 00 BE"),
            ],
            marks: [], identity: ["elm_version": "ELM327 v1.5"], vin: vin, calibrationID: nil,
            calibrationVerification: nil, respondingECUs: [], supportedPids: [], supportedMids: [], modules: [],
            moduleScanRan: false, startedAt: Date(timeIntervalSince1970: 0),
            endReason: "no answer from 192.168.0.10", host: host, attempt: "connect_failed", transport: "wifi",
            writes: writes)
    }

    func testFailedConnection() throws {
        let p = try XCTUnwrap(try ShareBuilder.build(capture(), installID: "i", client: client))
        XCTAssertEqual(p.record, "attempt")
        XCTAssertEqual(p.shareVersion, 3)
        XCTAssertEqual(p.attempt, .init(event: "connect_failed", detail: "no answer from [host]"))
        XCTAssertEqual(p.session.transport, "wifi")
        XCTAssertEqual(p.adapter.identity, "ELM327 v1.5")
        XCTAssertEqual(p.traffic.map(\.text),
                       ["0902", VINRedaction.redacted, "[host]:35000 refused; peripheral [address]", "0100", "41 00 BE"])
        let json = String(decoding: try ShareEncoding.encoder().encode(p), as: UTF8.self)
        XCTAssertTrue(json.contains("\"record\":\"attempt\"") && json.contains("\"share_version\":3"))
        XCTAssertFalse(json.contains("\"modules\"") || json.contains("192.168"))
    }

    func testFakeAdapterIsNeverSent() throws {
        XCTAssertNil(try ShareBuilder.build(capture(host: "127.0.0.1"), installID: "i", client: client))
        XCTAssertNil(try ShareBuilder.build(capture(vin: "VF1TESTVAN1234567"), installID: "i", client: client))
    }

    func testWritesCarryNoVIN() {
        var coding = WriteJournal.Entry(vin: vin, req: "710", resp: "77A", module: "BCM", did: "0600",
                                        oldHex: "01 33 34 35 36 37 38", newHex: "02")
        coding.outcome = .refused
        let record = WriteJournal.Entry(vin: vin, req: "710", resp: "77A", module: "BCM", did: "F190",
                                        oldHex: "AA", newHex: "BB")
        let w = ShareBuilder.writePayload([coding, record], vin: vin, otherVIN: nil)
        XCTAssertEqual(w.map(\.state), ["refused", "pending"])
        XCTAssertEqual(w[0].oldHex, "01 XX XX XX XX XX XX")
        XCTAssertEqual(w[1].newHex, VINRedaction.redacted)
    }

    /// A payload an earlier version left in the queue has none of the new keys and must still be sent.
    func testPayloadQueuedByAnEarlierVersionStillDecodes() throws {
        let p = try XCTUnwrap(try ShareBuilder.build(capture(), installID: "i", client: client))
        var d = try XCTUnwrap(JSONSerialization.jsonObject(with: ShareEncoding.encoder().encode(p)) as? [String: Any])
        for k in ["record", "attempt", "writes", "dtc_reads", "share_version"] { d[k] = nil }
        let old = try JSONDecoder().decode(SharePayload.self, from: JSONSerialization.data(withJSONObject: d))
        XCTAssertNil(old.record)
        XCTAssertEqual(old.traffic, p.traffic)
    }
}
