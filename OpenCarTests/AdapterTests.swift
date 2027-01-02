import XCTest
@testable import OpenCar

/// A scripted adapter on the other end of the byte stream: every command the app sends is recorded, and
/// answered from a script. Tests look at what went out on the wire, not at what a function returned.
final class ScriptedStream: ByteStream {
    enum Reply {
        /// The text up to the prompt.
        case text(String)
        /// The adapter is still waiting when the app's timeout expires: `partial` has arrived, and the
        /// rest (with the prompt) arrives on the next read.
        case late(partial: String, rest: String)
    }

    var streamDescription: String { "scripted" }
    /// Whether this link is one iOS keeps working behind the lock screen (Bluetooth LE) or not (Wi-Fi).
    var background = false
    var runsInBackground: Bool { background }
    var details: [String: String] { [:] }
    /// Everything written, without the trailing CR, in order.
    private(set) var sent: [String] = []
    /// The timeout each command's answer was first waited for with, by command (the last time it was sent).
    private(set) var waited: [String: TimeInterval] = [:]
    private var awaitingFirstRead = false
    /// Command → replies, used in order; the last one repeats.
    var script: [String: [Reply]] = [:]
    private var used: [String: Int] = [:]
    private var pendingRead: [String] = []
    private var partial = ""
    /// Bytes that arrived without being asked for and have not been read: what `discardBuffered` finds.
    private(set) var unread = ""
    /// Command → text the adapter prints by itself once that command has been answered (a restart banner,
    /// a late answer, a second prompt). Used once.
    var unsolicitedAfter: [String: String] = [:]

    /// Answers a request the script has no entry for (nil = `NO DATA`). For walking thousands of rows.
    var responder: ((String) -> String?)?
    /// The CAN id the adapter was last told to listen to (`ATCRA`).
    var listeningTo: String? { sent.last { $0.hasPrefix("ATCRA") }.map { String($0.dropFirst(5)) } }

    /// Requests to the vehicle: everything that is not an adapter command.
    var requests: [String] { sent.filter { !$0.hasPrefix("AT") && !$0.hasPrefix("ST") && !$0.isEmpty } }

    func open() async throws {}
    func close() async {}

    // A Bluetooth LE adapter that is out of range: an `open` with patience waits for it to come back.
    var outOfRange = false
    var lostAt: Date?
    /// The patience each `open(patience:)` came with.
    private(set) var patience: [TimeInterval] = []
    private(set) var releases = 0
    private var waitCut = false

    func open(patience seconds: TimeInterval) async throws {
        patience.append(seconds)
        waitCut = false
        let end = Date().addingTimeInterval(max(seconds, 0.02))
        while outOfRange, !waitCut, releases == 0, Date() < end { try? await Task.sleep(nanoseconds: 5_000_000) }
        if outOfRange || releases > 0 { throw TransportError.failed("scripted: the adapter is not in range") }
    }
    func stopWaiting() { waitCut = true }
    func release() async { releases += 1 }

    /// The link is gone: every write fails with `linkLost`, and nothing is recorded as sent.
    var lost = false

    /// Whether ATFCSH / ATFCSD have been set since the last reset: a real ELM327 answers `?` to ATFCSM1
    /// without both, and to ATFCSM2 without the data (data sheet, "Altering Flow Control Messages").
    private var flowControlHeader = false
    private var flowControlData = false

    /// Command → the error its write ends with, once, although the bytes reached the adapter: the answer
    /// is on its way and nobody is reading. From then on the answers are one behind — each read gets the
    /// answer to the command before — until the app stops and throws away what has arrived (an answer
    /// "arrives" 30 ms after the last write, as on the Bluetooth link this is modelled on).
    var writeFailsAfterSending: [String: Error] = [:]
    private var shifted = false
    private var lastWrite = Date.distantPast
    static let arrival: TimeInterval = 0.03

    func write(_ data: [UInt8]) async throws {
        if lost { throw TransportError.linkLost("scripted: the link is gone") }
        let command = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        sent.append(command)
        let carried = shifted ? pendingRead : []
        defer {
            if shifted { pendingRead = carried + pendingRead.filter { !$0.isEmpty } }
            lastWrite = Date()
        }
        awaitingFirstRead = true
        partial = ""
        // A bare CR makes an idle ELM327 repeat its last command. Nothing may ever send one.
        if command.isEmpty { sent[sent.count - 1] = "<bare CR>"; pendingRead = ["STOPPED\r>"]; return }
        if ["ATZ", "ATD", "ATWS"].contains(command) { flowControlHeader = false; flowControlData = false }
        if command.hasPrefix("ATFCSH") { flowControlHeader = true }
        if command.hasPrefix("ATFCSD") { flowControlData = true }
        let flowControlRefused = (command == "ATFCSM1" && !(flowControlHeader && flowControlData))
            || (command == "ATFCSM2" && !flowControlData)
        let fallback = command == "ATRV" ? "12.6V\r\r>" : flowControlRefused ? "?\r\r>"
            : command.hasPrefix("AT") || command.hasPrefix("ST") ? "OK\r\r>"
            : (responder?(command)).map { $0 + "\r\r>" } ?? "NO DATA\r\r>"
        let replies = script[command] ?? [.text(fallback)]
        let index = min(used[command, default: 0], replies.count - 1)
        used[command, default: 0] += 1
        switch replies[index] {
        case .text(let text): pendingRead = [text]
        case .late(let first, let rest): partial = first; pendingRead = ["", first + rest]
        }
        if let error = writeFailsAfterSending.removeValue(forKey: command) {
            shifted = true
            throw error
        }
    }

    /// What has arrived unread while the answers are one behind.
    private var arrived: String {
        shifted && Date().timeIntervalSince(lastWrite) >= Self.arrival ? pendingRead.joined() : ""
    }

    func readUntil(_ terminator: UInt8, timeout: TimeInterval) async throws -> [UInt8] {
        if awaitingFirstRead, let last = sent.last { waited[last] = timeout; awaitingFirstRead = false }
        guard !pendingRead.isEmpty else { throw TransportError.timeout("nothing scripted") }
        let next = pendingRead.removeFirst()
        if next.isEmpty { throw TransportError.timeout("scripted: no prompt yet") }
        partial = ""
        if pendingRead.isEmpty, let last = sent.last, let extra = unsolicitedAfter.removeValue(forKey: last) { unread += extra }
        return Array(next.utf8)
    }

    func buffered() -> [UInt8] { Array((unread + partial + arrived).utf8) }

    func discardBuffered() -> [UInt8] {
        let late = arrived
        if !late.isEmpty { pendingRead = []; shifted = false }
        defer { unread = ""; partial = "" }
        return Array((unread + partial + late).utf8)
    }
}

/// What actually leaves the phone, through the real `Elm327Adapter`.
final class AdapterTests: XCTestCase {
    @MainActor
    private func adapter(_ stream: ScriptedStream, paced: Bool = true) -> Elm327Adapter {
        _ = TestData.package
        return Elm327Adapter(stream: stream, log: TrafficLog(), minInterval: paced ? Elm327Adapter.defaultMinInterval : 0)
    }

    func ok(_ lines: String...) -> [ScriptedStream.Reply] { [.text(lines.joined(separator: "\r") + "\r\r>")] }

    // MARK: - The one send path

    /// Nothing that is not a read reaches the wire without the confirmation — and, except Mode 04, Pro mode.
    @MainActor
    func testNoWriteLeavesWithoutApprovalAndProMode() async {
        let stream = ScriptedStream()
        let a = adapter(stream)
        for payload: [UInt8] in [[0x2E, 0xF1, 0x90, 0x00], [0x10, 0x02], [0x27, 0x01], [0x23, 0x14, 0x00, 0x00, 0x00, 0x00, 0x10], [0x04], [0x14, 0xFF, 0xFF, 0xFF], [0x31, 0x01, 0x02, 0x03]] {
            do { _ = try await a.exchange(payload); XCTFail("\(payload) went out through exchange") } catch {}
            do { _ = try await a.exchangeTargeted(payload, to: "7E0", from: "7E8"); XCTFail("\(payload) went out targeted") } catch {}
            do { _ = try await a.scanModule(request: "713", reply: "77D", reads: [payload]); XCTFail("\(payload) went out through the scan") } catch {}
            do { _ = try await a.sweepExtended(txID: "6F1", addresses: [0x12], probe: payload); XCTFail("\(payload) went out as a probe") } catch {}
        }
        do { _ = try await a.clearEmissionCodes(confirmed: false); XCTFail("Mode 04 without confirmation") } catch {}
        do { _ = try await a.clearModuleFaults(request: "713", reply: "77D", pro: false, confirmed: true); XCTFail("14 without Pro") } catch {}
        do { _ = try await a.clearModuleFaults(request: "713", reply: "77D", pro: true, confirmed: false); XCTFail("14 without confirmation") } catch {}
        do {
            _ = try await a.writeDID(request: "713", reply: "77D", did: 0x0600, value: [1], expectOld: nil, loginCode: nil,
                                     pro: false, confirmed: true, onBackup: { _ in })
            XCTFail("2E without Pro")
        } catch {}
        do {
            _ = try await a.writeDID(request: "713", reply: "77D", did: 0x0600, value: [1], expectOld: nil, loginCode: nil,
                                     pro: true, confirmed: false, onBackup: { _ in })
            XCTFail("2E without confirmation")
        } catch {}
        XCTAssertEqual(stream.requests, [], "not one request to the vehicle")
        XCTAssertEqual(stream.sent, [], "and not even an adapter command")
    }

    /// Mode 04 goes out on the confirmation alone; a module clear needs Pro mode as well.
    @MainActor
    func testConfirmedClearsAreSent() async throws {
        let stream = ScriptedStream()
        stream.script["010D"] = ok("7E8 03 41 0D 00")
        stream.script["04"] = ok("7E8 01 44")
        stream.script["1003"] = ok("77D 02 50 03")
        stream.script["14FFFFFF"] = ok("77D 01 54")
        let a = adapter(stream)
        let cleared = try await a.clearEmissionCodes(confirmed: true)
        XCTAssertEqual(cleared.map(\.payload), [[0x44]])
        let module = try await a.clearModuleFaults(request: "713", reply: "77D", pro: true, confirmed: true)
        XCTAssertEqual(module, .cleared)
        // Each of the two is preceded by its own speed check.
        XCTAssertEqual(stream.requests, ["010D", "04", "010D", "1003", "14FFFFFF", "1001"])
    }

    // MARK: - Response pending

    /// ELM 2.1 and later keep waiting after `7F 22 78`: so does the app, and it never asks twice.
    @MainActor
    func testPendingExtendsTheWaitAndNeverResends() async throws {
        let stream = ScriptedStream()
        stream.script["22F190"] = [.late(partial: "7E8 03 7F 22 78\r", rest: "7E8 03 7F 22 78\r7E8 05 62 F1 90 41 42\r\r>")]
        let a = adapter(stream)
        let answer = try await a.exchange([0x22, 0xF1, 0x90])
        XCTAssertEqual(answer.map(\.payload), [[0x62, 0xF1, 0x90, 0x41, 0x42]])
        XCTAssertEqual(stream.requests, ["22F190"])
    }

    /// A clone returns to its prompt with only the pending frame. A read may be asked twice: it is, once,
    /// with the adapter's long wait — and when that brings nothing better either, the app says so by
    /// handing back the pending frame. There is no third try.
    @MainActor
    func testPendingOnlyReadIsAskedOnceMoreAndNoMore() async throws {
        let stream = ScriptedStream()
        stream.script["22F190"] = ok("7E8 03 7F 22 78")
        let a = adapter(stream)
        // Pending both times, the second with the adapter's longest wait: said as what it is, an ECU too
        // slow for this adapter — not a refusal, not silence, and not asked a third time.
        do {
            _ = try await a.exchange([0x22, 0xF1, 0x90])
            XCTFail("expected the read to fail as too slow")
        } catch let error as ElmError {
            XCTAssertEqual(error.errorDescription, Elm327Adapter.tooSlow(["7E8"]).errorDescription)
            XCTAssertEqual(error.adapterMessage, String(format: String(localized: "ECU_TOO_SLOW"), "7E8"), "shown, not swallowed as silence")
        } catch { XCTFail("\(error)") }
        XCTAssertEqual(stream.requests, ["22F190", "22F190"])
        XCTAssertEqual(stream.sent.filter { $0 == "ATSTFF" }.count, 1)
        XCTAssertEqual(stream.sent.last { $0.hasPrefix("ATST") }, "ATST32", "the adapter's normal wait is back")

        // Another ECU's final answer is not lost to the slow one.
        let two = ScriptedStream()
        two.script["22F190"] = ok("7E8 03 7F 22 78", "7E9 04 62 F1 90 41")
        let b = adapter(two)
        let answers = try await b.exchange([0x22, 0xF1, 0x90])
        XCTAssertEqual(answers.map(\.payload), [[0x7F, 0x22, 0x78], [0x62, 0xF1, 0x90, 0x41]])
    }

    /// A short frame on a functional request is read and noted with the connection, never dropped — the
    /// A3 8Y's gearbox answers every request that way while its engine pads (shibby/opencar#27).
    @MainActor
    func testShortFramesOnFunctionalRepliesAreReadAndNoted() async throws {
        let stream = ScriptedStream()
        stream.script["0100"] = ok("7E8 06 41 00 BE 3F A8 13 00", "7E9 06 41 00 80 00 00 01")
        stream.script["010C0D11"] = ok("7E906410C0E7C0D00", "7E81008410C0E7E0D00", "7E8211122AAAAAAAAAA")
        let a = adapter(stream)
        let first = try await a.exchange([0x01, 0x00])
        XCTAssertEqual(first.map(\.source), ["7E8", "7E9"])
        let identity = await a.currentIdentity()
        XCTAssertEqual(identity["short_dlc"], "7E9")
        XCTAssertNil(identity["short_dlc_ignored"])
        let multi = try await a.exchange([0x01, 0x0C, 0x0D, 0x11])
        XCTAssertEqual(multi.map(\.payload), [[0x41, 0x0C, 0x0E, 0x7C, 0x0D, 0x00], [0x41, 0x0C, 0x0E, 0x7E, 0x0D, 0x00, 0x11, 0x22]])
    }

    /// A timeout with nothing pending is a timeout.
    @MainActor
    func testATimeoutWithoutPendingIsATimeout() async {
        let stream = ScriptedStream()
        stream.script["22F190"] = [.late(partial: "7E8 10 14 62 F1 90 41 42 43\r", rest: "\r>")]
        let a = adapter(stream)
        do {
            _ = try await a.exchange([0x22, 0xF1, 0x90])
            XCTFail("expected a timeout")
        } catch TransportError.timeout {
        } catch { XCTFail("\(error)") }
        XCTAssertEqual(stream.requests, ["22F190"])
    }

    /// `7F xx 21` (busy, repeat request): a read is asked again, at most five more times.
    @MainActor
    func testBusyRepeatRequestIsRetriedAtMostFiveTimes() async throws {
        let stream = ScriptedStream()
        stream.script["22F187"] = [.text("7E8 03 7F 22 21\r\r>"), .text("7E8 04 62 F1 87 31\r\r>")]
        let a = adapter(stream)
        let answer = try await a.exchange([0x22, 0xF1, 0x87])
        XCTAssertEqual(answer.map(\.payload), [[0x62, 0xF1, 0x87, 0x31]])
        XCTAssertEqual(stream.requests, ["22F187", "22F187"])

        let busy = ScriptedStream()
        busy.script["22F187"] = ok("7E8 03 7F 22 21")
        let b = adapter(busy)
        let still = try await b.exchange([0x22, 0xF1, 0x87])
        XCTAssertEqual(still.map(\.payload), [[0x7F, 0x22, 0x21]])
        XCTAssertEqual(busy.requests.count, 1 + ResponsePending.busyRepeats)
    }

    // MARK: - A write whose answer is pending

    func writeScript(_ stream: ScriptedStream, write: String, readback: String) {
        stream.script["010D"] = ok("7E8 03 41 0D 00")
        stream.script["1003"] = ok("77D 02 50 03")
        stream.script["220600"] = [.text("77D 04 62 06 00 AA\r\r>"), .text(readback + "\r\r>")]
        stream.script["2E0600BB"] = ok(write)
    }

    @MainActor
    private func write(_ stream: ScriptedStream) async throws -> CodingWrite.Result {
        try await adapter(stream).writeDID(request: "713", reply: "77D", did: 0x0600, value: [0xBB], expectOld: [0xAA],
                                           loginCode: nil, pro: true, confirmed: true, onBackup: { _ in })
    }

    /// Pending and then nothing, but the value reads back as written: written, verified, sent once.
    @MainActor
    func testWriteWithPendingAnswerIsSettledByReadingBack() async throws {
        let stream = ScriptedStream()
        writeScript(stream, write: "77D 03 7F 2E 78", readback: "77D 04 62 06 00 BB")
        let result = try await write(stream)
        XCTAssertTrue(result.verified)
        XCTAssertEqual(stream.requests.filter { $0 == "2E0600BB" }.count, 1, "a write is never sent twice")
        XCTAssertEqual(stream.requests.last, "1001")
    }

    /// Pending and then nothing, and the old value still reads back: unknown — not "refused".
    @MainActor
    func testWriteWithPendingAnswerIsNotRecordedAsRefused() async {
        let stream = ScriptedStream()
        writeScript(stream, write: "77D 03 7F 2E 78", readback: "77D 04 62 06 00 AA")
        do {
            _ = try await write(stream)
            XCTFail("expected an unknown outcome")
        } catch let refusal as CodingWrite.Refusal {
            XCTAssertEqual(refusal, .outcomeUnknown(readback: [0xAA]))
        } catch { XCTFail("\(error)") }
        XCTAssertEqual(stream.requests.filter { $0 == "2E0600BB" }.count, 1)
    }

    /// Pending and then the real answer in one block: the answer counts, whichever it is.
    @MainActor
    func testWriteAnswersAfterPending() async throws {
        let accepted = ScriptedStream()
        writeScript(accepted, write: "77D 03 7F 2E 78\r77D 03 6E 06 00", readback: "77D 04 62 06 00 BB")
        let result = try await write(accepted)
        XCTAssertTrue(result.verified)

        let refused = ScriptedStream()
        writeScript(refused, write: "77D 03 7F 2E 78\r77D 03 7F 2E 22", readback: "77D 04 62 06 00 AA")
        do {
            _ = try await write(refused)
            XCTFail("expected a refusal")
        } catch let refusal as CodingWrite.Refusal {
            XCTAssertEqual(refusal, .writeRefused(0x22))
        } catch { XCTFail("\(error)") }
        XCTAssertEqual(refused.requests.filter { $0 == "220600" }.count, 1, "a refused write is not read back as if it might have happened")
    }

    func testJournalKeepsRefusedAndUnknownApart() throws {
        var journal = WriteJournal(url: nil)
        let refused = WriteJournal.Entry(req: "713", resp: "77D", module: "m", did: "0600", oldHex: "AA", newHex: "BB")
        let unknown = WriteJournal.Entry(req: "713", resp: "77D", module: "m", did: "0600", oldHex: "AA", newHex: "BB")
        try journal.begin(refused)
        try journal.begin(unknown)
        journal.finish(refused.id, verified: false, outcome: .refused)
        journal.finish(unknown.id, verified: false, outcome: .unknown)
        XCTAssertEqual(journal.entries.first { $0.id == refused.id }?.outcome, .refused)
        XCTAssertEqual(journal.entries.first { $0.id == unknown.id }?.outcome, .unknown)
        // An entry written before the field existed still loads.
        let old = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","date":0,"req":"713","resp":"77D","module":"m","did":"0600","oldHex":"AA","newHex":"BB","verified":true,"undone":false}]"#
        let decoded = try JSONDecoder().decode([WriteJournal.Entry].self, from: Data(old.utf8))
        XCTAssertNil(decoded.first?.outcome)
        XCTAssertEqual(decoded.first?.verified, true)
    }

    // MARK: - Protocol detection through the adapter

    @MainActor
    func testDetectsClassic29BitCAN() async throws {
        let stream = ScriptedStream()
        stream.script["0100"] = ok("SEARCHING...", "18 DA F1 10 06 41 00 BE 1F A8 13")
        stream.script["ATDPN"] = ok("A7")
        let a = adapter(stream)
        try await a.detectVehicle()
        let identity = await a.currentIdentity()
        XCTAssertEqual(identity["protocol_id"], "7")
        XCTAssertEqual(identity["obd_dialect"], "classic")
        XCTAssertTrue(identity["protocol"]?.contains("29 bit") ?? false)
        let headerLen = await a.headerLen
        XCTAssertEqual(headerLen, 8)
    }

    /// The adapter's search fails on a car that only speaks OBD on UDS; the sweep finds the bus and the
    /// probe finds the dialect. After that a classic request is asked through UDS and answered in the
    /// classic shape.
    @MainActor
    func testDetectsObdOnUdsAndReadsThroughIt() async throws {
        let stream = ScriptedStream()
        stream.script["0100"] = [.text("SEARCHING...\rUNABLE TO CONNECT\r\r>"), .text("NO DATA\r\r>")]
        stream.script["ATDPN"] = ok("0")
        stream.script["22F810"] = ok("7E8 04 62 F8 10 01")
        stream.script["22F40C"] = ok("7E8 05 62 F4 0C 1A F8")
        stream.script["1942330802"] = ok("7E8 10 10 59 42 33 5C 1E 04 02", "7E8 21 20 3D 00 2F 02 04 20", "7E8 22 00 24 00 00 00 00 00")
        stream.script["22F802"] = ok("7E8 10 14 62 F8 02 57 56 57", "7E8 21 5A 5A 5A 31 4B 5A 41", "7E8 22 57 31 32 33 34 35 36")
        let a = adapter(stream)
        try await a.detectVehicle()
        let identity = await a.currentIdentity()
        XCTAssertEqual(identity["protocol_id"], "6")
        XCTAssertEqual(identity["obd_dialect"], "obd_on_uds")
        XCTAssertEqual(identity["protocol_search"], "manual sweep")

        let rpm = try await a.exchange([0x01, 0x0C])
        XCTAssertEqual(rpm.map(\.payload), [[0x41, 0x0C, 0x1A, 0xF8]])
        let stored = OBD.faultRead(try await a.exchange([0x03]), kind: .stored)
        XCTAssertEqual(stored.codes, ["P203D"], "the second record's status has no confirmed bit and is filtered out")
        let vinAnswer = try await a.exchangeFirst([0x09, 0x02])
        let vin = try OBD.vehicleInfoText(try XCTUnwrap(vinAnswer).payload, infoType: 0x02)
        XCTAssertEqual(vin, "WVWZZZ1KZAW123456")
        // Mode 02 has no classic shape on UDS (freeze frames are `19 04`): not sent at all.
        let before = stream.requests.count
        do { _ = try await a.exchange([0x02, 0x02, 0x00]); XCTFail("02 over UDS") } catch ElmError.noData {} catch { XCTFail("\(error)") }
        XCTAssertEqual(stream.requests.count, before)
        // Everything that went to the car was a read; Mode 04 never goes out on a UDS car.
        XCTAssertFalse(stream.requests.contains("04"))
        XCTAssertTrue(stream.requests.allSatisfy { WritePolicy.isAllowedWithoutApproval(TestData.bytes($0)) })
    }

    // MARK: - Scripted OBD-on-UDS and ZEV cars (SAE J1979-2 / J1979-3)

    /// ISO-TP frames of `payload` from `source`, as the adapter prints them with headers on.
    private func isotp(_ source: String, _ hex: String) -> [String] {
        let p = TestData.bytes(hex.replacingOccurrences(of: " ", with: ""))
        func h(_ b: ArraySlice<UInt8>) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }
        if p.count <= 7 { return ["\(source) \(String(format: "%02X", p.count)) \(h(p[...]))"] }
        var lines = ["\(source) 1\(String(format: "%01X", p.count >> 8)) \(String(format: "%02X", p.count & 0xFF)) \(h(p.prefix(6)))"]
        var i = 6, sn = 1
        while i < p.count {
            lines.append("\(source) 2\(String(format: "%X", sn & 0xF)) \(h(p[i..<min(i + 7, p.count)]))")
            i += 7; sn += 1
        }
        return lines
    }

    private func reply(_ source: String, _ hex: String) -> [ScriptedStream.Reply] {
        [.text(isotp(source, hex).joined(separator: "\r") + "\r\r>")]
    }

    /// A combustion car that speaks only OBD on UDS (J1979-2), on 11-bit CAN, standing still.
    private func udsCar(speed: UInt8 = 0, requirement: UInt8 = 0x22) -> ScriptedStream {
        let stream = ScriptedStream()
        stream.script["0100"] = [.text("SEARCHING...\rUNABLE TO CONNECT\r\r>"), .text("NO DATA\r\r>")]
        stream.script["ATDPN"] = ok("0")
        // Still starting: busy twice, then the answer (J1979-2: up to five busy answers).
        stream.script["22F810"] = ok("7E8 03 7F 22 21") + ok("7E8 03 7F 22 21") + ok("7E8 04 62 F8 10 01")
        stream.script["22F41C"] = ok("7E8 04 62 F4 1C \(String(format: "%02X", requirement))")
        stream.script["22F40D"] = ok("7E8 04 62 F4 0D \(String(format: "%02X", speed))")
        stream.script["22F40C"] = ok("7E8 05 62 F4 0C 1A F8")
        stream.script["22F40CF40D"] = reply("7E8", "62F40C1AF8F40D\(String(format: "%02X", speed))")
        stream.script["1942330802"] = reply("7E8", "594233FF0204 02014211AF")
        stream.script["1942330C02"] = reply("7E8", "594233FF0204 02014211AF")
        stream.script["1904014211" + "00"] = reply("7E8", "59040142110900 03F40C2080F40528F40480")
        stream.script["1904014211" + "F0"] = ok("7E8 03 7F 19 31")
        stream.script["22F501"] = reply("7E8", "62F501 81 07 01 11 00 00")
        stream.script["22F600"] = reply("7E8", "62F600 80000000")
        stream.script["22F601"] = reply("7E8", "62F601 010A0BB00BB00BB0 0510004800000064 85240096004BFFFF")
        stream.script["14FFFF33"] = ok("7E8 01 54")
        return stream
    }

    // MARK: - Reset fallbacks, remembered protocol

    /// An adapter that does not know `ATZ` gets the warm start; one that knows neither gets `ATD`, whose
    /// version then comes from `ATI`. Each reset is sent once.
    @MainActor
    func testResetFallsBackFromATZToATWSToATD() async throws {
        let warm = ScriptedStream()
        warm.script["ATZ"] = ok("?")
        warm.script["ATWS"] = ok("ELM327 v1.5")
        let a = adapter(warm, paced: false)
        try await a.openAdapter()
        var identity = await a.currentIdentity()
        XCTAssertEqual(identity["reset"], "ATWS")
        XCTAssertEqual(identity["elm_version"], "ELM327 v1.5")
        XCTAssertEqual(warm.sent.filter { ["ATZ", "ATWS", "ATD"].contains($0) }, ["ATZ", "ATWS"])

        let defaults = ScriptedStream()
        defaults.script["ATZ"] = ok("?")
        defaults.script["ATWS"] = ok("?")
        defaults.script["ATD"] = ok("OK")
        defaults.script["ATI"] = ok("ELM327 v2.1")
        let b = adapter(defaults, paced: false)
        try await b.openAdapter()
        identity = await b.currentIdentity()
        XCTAssertEqual(identity["reset"], "ATD")
        XCTAssertEqual(identity["elm_version"], "ELM327 v2.1")
        XCTAssertEqual(defaults.sent.filter { ["ATZ", "ATWS", "ATD"].contains($0) }, ["ATZ", "ATWS", "ATD"])

        // The usual adapter: ATZ, and nothing else.
        let usual = ScriptedStream()
        usual.script["ATZ"] = ok("ELM327 v2.2")
        let c = adapter(usual, paced: false)
        try await c.openAdapter()
        identity = await c.currentIdentity()
        XCTAssertEqual(identity["reset"], "ATZ")
        XCTAssertEqual(usual.sent.filter { ["ATZ", "ATWS", "ATD"].contains($0) }, ["ATZ"])

        // Not an ELM327 at all: three commands, then an honest refusal.
        let none = ScriptedStream()
        for command in ["ATZ", "ATWS", "ATD"] { none.script[command] = ok("?") }
        let d = adapter(none, paced: false)
        do {
            try await d.openAdapter()
            XCTFail("an adapter that refuses every reset was taken")
        } catch {
            XCTAssertEqual((error as? LocalizedError)?.errorDescription, String(localized: "ADAPTER_REFUSED_RESET"))
        }
        XCTAssertEqual(none.sent.filter { ["ATZ", "ATWS", "ATD"].contains($0) }, ["ATZ", "ATWS", "ATD"])
    }

    /// An adapter that says nothing at all: the first reset gets the long reset timeout, the two after it
    /// the ordinary command timeout — a silent adapter is given up on sooner than three resets' worth.
    @MainActor
    func testASilentAdapterIsNotWaitedForThreeResetTimeouts() async {
        let silent = ScriptedStream()
        for command in ["ATZ", "ATWS", "ATD"] { silent.script[command] = [.late(partial: "", rest: "")] }
        let a = adapter(silent, paced: false)
        do {
            try await a.openAdapter()
            XCTFail("a silent adapter was taken")
        } catch {
            XCTAssertTrue(((error as? LocalizedError)?.errorDescription ?? "").hasPrefix(String(localized: "ADAPTER_SILENT")))
        }
        let timeouts = AdapterProfile.unprobed().timeouts
        XCTAssertEqual(silent.sent.filter { ["ATZ", "ATWS", "ATD"].contains($0) }, ["ATZ", "ATWS", "ATD"])
        XCTAssertEqual(silent.waited["ATZ"], timeouts.reset)
        XCTAssertEqual(silent.waited["ATWS"], timeouts.command)
        XCTAssertEqual(silent.waited["ATD"], timeouts.command)
        XCTAssertLessThan(timeouts.command, timeouts.reset)
        XCTAssertEqual(silent.requests, [], "nothing was sent to a vehicle")

        // An adapter that answers `?` to ATZ is there: its warm start still gets the long timeout.
        let refuses = ScriptedStream()
        refuses.script["ATZ"] = ok("?")
        refuses.script["ATWS"] = ok("ELM327 v1.5")
        try? await adapter(refuses, paced: false).openAdapter()
        XCTAssertEqual(refuses.waited["ATWS"], timeouts.reset)
    }

    /// The remembered protocol through the adapter: tried first with ATTP, and said in the identity.
    @MainActor
    func testTheRememberedProtocolIsSaidInTheIdentity() async throws {
        let stream = ScriptedStream()
        stream.script["ATZ"] = ok("ELM327 v2.2")
        stream.script["0100"] = ok("7E8 06 41 00 BE 3F A8 13")
        stream.script["ATDPN"] = ok("A6")
        let a = adapter(stream, paced: false)
        try await a.openAdapter()
        try await a.detectVehicle(remembered: "6")
        var identity = await a.currentIdentity()
        XCTAssertEqual(identity["protocol_search"], "remembered")
        XCTAssertEqual(identity["protocol_memory"], "hit")
        XCTAssertEqual(identity["protocol_id"], "6")
        XCTAssertTrue(stream.sent.contains("ATTP6"))
        XCTAssertFalse(stream.sent.contains("ATDPN"), "no search")

        let other = ScriptedStream()
        other.script["ATZ"] = ok("ELM327 v2.2")
        other.script["0100"] = [.text("NO DATA\r\r>"), .text("7E8 06 41 00 BE 3F A8 13\r\r>")]
        other.script["ATDPN"] = ok("A6")
        let b = adapter(other, paced: false)
        try await b.openAdapter()
        try await b.detectVehicle(remembered: "3")
        identity = await b.currentIdentity()
        XCTAssertEqual(identity["protocol_search"], "automatic")
        XCTAssertEqual(identity["protocol_memory"], "miss")
        XCTAssertEqual(identity["protocol_id"], "6")
        let tp = try XCTUnwrap(other.sent.firstIndex(of: "ATTP3"))
        XCTAssertEqual(other.sent[tp...].first { $0.hasPrefix("ATSP") }, "ATSP0", "back on automatic before the search")
    }

    /// J1979-2 multi-DID reads: a request refused as a whole (NRC 31, also 13 / 14) is asked again one
    /// DID at a time; what the ECU turns down is told apart from an ECU that is only busy.
    @MainActor
    func testMultiDIDReadFallsBackToSingleDIDsAndTellsBusyFromRefused() async throws {
        let stream = udsCar()
        stream.script["22F40CF40DF405"] = ok("7E8 03 7F 22 31")
        stream.script["22F405"] = ok("7E8 03 7F 22 31")
        stream.script["22F40CF40DF404"] = ok("7E8 03 7F 22 21")
        stream.script["22F40CF40DF411"] = ok("7E8 03 7F 22 13")
        stream.script["22F411"] = ok("7E8 04 62 F4 11 80")
        stream.script["22F40CF411"] = ok("7E8 03 7F 22 11")
        let a = adapter(stream, paced: false)
        try await a.detectVehicle()
        let per = await a.didsPerRequest
        XCTAssertEqual(per, 3, "a plain ELM327 sends one frame: three DIDs")

        let refused = await a.readDIDsDetailed([0xF40C, 0xF40D, 0xF405], ecu: "7E8")
        XCTAssertEqual(refused.data, [0xF40C: [0x1A, 0xF8], 0xF40D: [0x00]])
        XCTAssertEqual(refused.refused, [0xF405])
        XCTAssertFalse(refused.busy)
        XCTAssertEqual(Array(stream.requests.suffix(4)), ["22F40CF40DF405", "22F40C", "22F40D", "22F405"])

        // Wrong length for this ECU (13): one at a time, everything read.
        let short = await a.readDIDsDetailed([0xF40C, 0xF40D, 0xF411], ecu: "7E8")
        XCTAssertEqual(short.data.keys.sorted(), [0xF40C, 0xF40D, 0xF411])
        XCTAssertEqual(short.refused, [])

        // Busy: nothing is known about the DIDs, and they are not asked one by one.
        let count = stream.requests.count
        let busy = await a.readDIDsDetailed([0xF40C, 0xF40D, 0xF404], ecu: "7E8")
        XCTAssertTrue(busy.busy)
        XCTAssertEqual(busy.refused, [])
        XCTAssertEqual(busy.data, [:])
        XCTAssertEqual(Set(stream.requests[count...]), ["22F40CF40DF404"], "repeated as busy asks, never split")

        // Any other refusal of the group says nothing about its DIDs: each is asked alone, none is refused.
        let other = await a.readDIDsDetailed([0xF40C, 0xF411], ecu: "7E8")
        XCTAssertEqual(other.refused, [])
        XCTAssertEqual(other.data, [0xF40C: [0x1A, 0xF8], 0xF411: [0x80]])
        XCTAssertEqual(Array(stream.requests.suffix(3)), ["22F40CF411", "22F40C", "22F411"])
    }

    /// What counts against a DID is "request out of range" (31) and nothing else: "conditions not
    /// correct" (22, the engine is off) or a general reject is about the moment. An ECU that is silent,
    /// or whose link is gone, has not refused anything either.
    @MainActor
    func testOnlyOutOfRangeCountsAgainstADID() async throws {
        let stream = udsCar()
        stream.script["22F40CF40DF405"] = ok("7E8 03 7F 22 22")
        stream.script["22F40C"] = ok("7E8 03 7F 22 22")
        stream.script["22F405"] = ok("7E8 03 7F 22 10")
        stream.script["22F404"] = ok("NO DATA")
        let a = adapter(stream, paced: false)
        try await a.detectVehicle()

        let engineOff = await a.readDIDsDetailed([0xF40C, 0xF40D, 0xF405], ecu: "7E8")
        XCTAssertEqual(engineOff.data, [0xF40D: [0x00]], "the DID that can be read is read")
        XCTAssertEqual(engineOff.refused, [], "7F 22 22 and 7F 22 10 are not \"I do not have it\"")
        XCTAssertFalse(engineOff.busy)
        XCTAssertNil(engineOff.linkLost)

        let silent = await a.readDIDsDetailed([0xF404], ecu: "7E8")
        XCTAssertEqual(silent, Elm327Adapter.DIDRead(), "silence: no data, nothing refused, not busy")

        stream.script["22F405"] = ok("7E8 03 7F 22 31")
        let absent = await a.readDIDsDetailed([0xF405], ecu: "7E8")
        XCTAssertEqual(absent.refused, [0xF405])
        XCTAssertEqual(ObdOnUds.absentNRCs, [0x31])
    }

    /// A multi-DID answer is believed only when it splits into DIDs that were asked for. An ECU whose DID
    /// is longer than the package's table says would otherwise hand one value's bytes to the next.
    @MainActor
    func testAMultiDIDAnswerThatDoesNotSplitIntoWhatWasAskedIsReadOneByOne() async throws {
        let stream = udsCar()
        // F40D with two data bytes where the table says one: the split lands on "DID 2AF4" …
        stream.script["22F40DF411"] = reply("7E8", "62F40D002AF41180")
        // … or, with other bytes, on a DID the table does know and that was not asked for (F40C).
        stream.script["22F40DF405"] = reply("7E8", "62F40D00F40C1AF8")
        stream.script["22F411"] = ok("7E8 04 62 F4 11 80")
        stream.script["22F405"] = ok("7E8 04 62 F4 05 5A")
        let a = adapter(stream, paced: false)
        try await a.detectVehicle()

        let odd = await a.readDIDsDetailed([0xF40D, 0xF411], ecu: "7E8")
        XCTAssertEqual(odd.data, [0xF40D: [0x00], 0xF411: [0x80]])
        XCTAssertEqual(Array(stream.requests.suffix(3)), ["22F40DF411", "22F40D", "22F411"])

        let foreign = await a.readDIDsDetailed([0xF40D, 0xF405], ecu: "7E8")
        XCTAssertEqual(foreign.data, [0xF40D: [0x00], 0xF405: [0x5A]], "nothing taken from an answer that names another DID")
        XCTAssertEqual(foreign.refused, [], "and F405 is not held to be missing because of it")
        XCTAssertEqual(Array(stream.requests.suffix(3)), ["22F40DF405", "22F40D", "22F405"])
    }

    /// A link that goes away during a multi-DID read is said, and nothing more is asked through it.
    @MainActor
    func testALostLinkDuringAMultiDIDReadIsReported() async throws {
        let stream = udsCar()
        let a = adapter(stream, paced: false)
        try await a.detectVehicle()
        stream.lost = true
        let count = stream.sent.count
        let read = await a.readDIDsDetailed([0xF40C, 0xF40D, 0xF405, 0xF404], ecu: "7E8")
        XCTAssertNotNil(read.linkLost)
        XCTAssertEqual(read.data, [:])
        XCTAssertEqual(read.refused, [])
        XCTAssertEqual(stream.sent.count, count, "nothing reached the wire")
    }

    func testDIDBatches() {
        let lengths: [UInt16: Int] = [0xF40C: 2, 0xF40D: 1, 0xF405: 1, 0xF404: 1, 0xF400: 4, 0xF501: 6, 0xF601: 8]
        XCTAssertEqual(ObdOnUds.batches([0xF40C, 0xF400, 0xF40D, 0xF405, 0xF404, 0xF810, 0xF601], lengths: lengths, size: 3),
                       [[0xF40C, 0xF40D, 0xF405], [0xF404], [0xF400], [0xF810], [0xF601]])
        XCTAssertEqual(ObdOnUds.batches([0xF40C, 0xF40D], lengths: lengths), [[0xF40C, 0xF40D]])
        XCTAssertEqual(ObdOnUds.batches([], lengths: lengths), [])
    }

    @MainActor
    func testObdOnUdsCarReadsEverythingPhysically() async throws {
        let stream = udsCar()
        let a = adapter(stream, paced: false)
        try await a.detectVehicle()
        XCTAssertEqual(stream.requests.filter { $0 == "22F810" }.count, 3, "F810 repeated while busy, then answered")
        let responders = await a.udsResponders
        XCTAssertEqual(responders, ["7E8"])
        let requirement = await a.udsRequirements
        XCTAssertEqual(requirement, ["7E8": 0x22])
        let zev = await a.isZEV
        XCTAssertFalse(zev)
        // F41C went physically to the responder (J1979-3 6.6.1 step 3).
        let f41c = try XCTUnwrap(stream.sent.firstIndex(of: "22F41C"))
        XCTAssertEqual(stream.sent[..<f41c].last { $0.hasPrefix("ATSH") }, "ATSH7E0")
        XCTAssertEqual(stream.sent[..<f41c].last { $0.hasPrefix("ATCRA") }, "ATCRA7E8")

        // A classic read is asked of the ECU on its physical id, answered in the classic shape.
        let rpm = try await a.exchange([0x01, 0x0C])
        XCTAssertEqual(rpm.map(\.payload), [[0x41, 0x0C, 0x1A, 0xF8]])
        // Several DIDs in one physical request.
        let two = try await a.readDIDs([0xF40C, 0xF40D], ecu: "7E8")
        XCTAssertEqual(two[0xF40C], [0x1A, 0xF8])
        XCTAssertEqual(two[0xF40D], [0x00])
        XCTAssertTrue(stream.requests.contains("22F40CF40D"))

        // Mode 06 through F6xx: bitmap and results, in the classic records.
        let bitmap = try await a.exchange([0x06, 0x00])
        XCTAssertEqual(bitmap.first?.payload, [0x46, 0x00, 0x80, 0, 0, 0])
        let mid01 = try await a.exchange([0x06, 0x01])
        let tests = try Mode06.tests(try XCTUnwrap(mid01.first).payload, mid: 0x01)
        XCTAssertEqual(tests.map(\.tid), [0x01, 0x05, 0x85])

        // Readiness from F501.
        let readinessDIDs = try await a.readDIDs([ObdOnUds.readinessDID], ecu: "7E8")
        let f501 = try XCTUnwrap(readinessDIDs[ObdOnUds.readinessDID])
        let status = try MonitorStatus(f501: f501)
        XCTAssertEqual(status.milOn, true)
        XCTAssertEqual(status.storedFaultCount, 1)
        XCTAssertEqual(status.supported.map(\.key), ["MON_MISFIRE", "MON_FUEL_SYSTEM", "MON_COMPONENTS", "MON_CATALYST", "MON_EVAP"])
        XCTAssertEqual(status.incomplete.map(\.key), ["MON_EVAP"])

        // Freeze frame: stored DTCs, then 19 04 <DTC> 00 and F0; F0 is refused (31), 00 decodes.
        let frames = await FreezeFrame.readUDS(responders: ["7E8"]) { try await a.readUDS($0, ecu: $1) }
        XCTAssertEqual(frames.answered, ["7E8"])
        XCTAssertEqual(frames.frames.count, 1)
        XCTAssertEqual(frames.frames.first?.dtc, "P0142-11")
        XCTAssertEqual(frames.frames.first?.frame, 0)
        XCTAssertEqual(frames.frames.first?.items.first { $0.key == "rpm" }?.value.number, 2080)
        XCTAssertTrue(stream.requests.contains("190401421100"))
        XCTAssertTrue(stream.requests.contains("1904014211F0"))

        // Nothing so far was anything but a read.
        XCTAssertTrue(stream.requests.allSatisfy { WritePolicy.isAllowedWithoutApproval(TestData.bytes($0)) })
    }

    /// The UDS clear `14 FF FF 33`: never without the confirmation, never while moving, and when sent, only
    /// right after a fresh speed read in the same hold of the adapter.
    @MainActor
    func testObdOnUdsClearIsGatedLikeMode04() async throws {
        let stream = udsCar()
        let a = adapter(stream, paced: false)
        try await a.detectVehicle()

        do { _ = try await a.clearEmissionCodes(confirmed: false); XCTFail("clear without confirmation") } catch {}
        XCTAssertFalse(stream.requests.contains { $0.hasPrefix("14") })
        // An ungated path does not exist: exchange refuses it, and so does the targeted read.
        do { _ = try await a.exchange([0x14, 0xFF, 0xFF, 0x33]); XCTFail("14 through exchange") } catch {}
        do { _ = try await a.readUDS([0x14, 0xFF, 0xFF, 0x33], ecu: "7E8"); XCTFail("14 through readUDS") } catch {}
        XCTAssertFalse(stream.requests.contains { $0.hasPrefix("14") })

        let sentBefore = stream.requests.count
        let cleared = try await a.clearEmissionCodes(confirmed: true)
        XCTAssertEqual(cleared.map(\.payload), [[0x44]], "54 handed back as the classic 44")
        XCTAssertEqual(Array(stream.requests[sentBefore...]), ["22F40D", "14FFFF33"], "speed asked right before")
        // The clear itself went out functionally (7DF), not to one ECU.
        let clearAt = try XCTUnwrap(stream.sent.lastIndex(of: "14FFFF33"))
        XCTAssertEqual(stream.sent[..<clearAt].last { $0.hasPrefix("ATSH") }, "ATSH7DF")
        XCTAssertTrue(WritePolicy.mayApprove([0x14, 0xFF, 0xFF, 0x33], pro: false))
        XCTAssertFalse(WritePolicy.mayApprove([0x14, 0xFF, 0xFF, 0xFF], pro: false), "any other group stays Pro-only")
    }

    @MainActor
    func testObdOnUdsClearRefusedWhileMoving() async throws {
        let stream = udsCar(speed: 30)
        let a = adapter(stream, paced: false)
        try await a.detectVehicle()
        do { _ = try await a.clearEmissionCodes(confirmed: true); XCTFail("clear while moving") } catch {}
        XCTAssertTrue(stream.requests.contains("22F40D"))
        XCTAssertFalse(stream.requests.contains { $0.hasPrefix("14") })
    }

    /// A ZEV (J1979-3) on CAN: no answer to 01 00, F810 answers, F41C says light-duty ZEV.
    @MainActor
    func testZEVCarIsDetectedAndItsDIDsRead() async throws {
        let stream = udsCar(requirement: 51)
        stream.script["22F45BF4B6"] = reply("7E8", "62F45B80F4B6 01 1F40 0000 0000 0000 0000 0000 0000 0000 0000")
        let a = adapter(stream, paced: false)
        try await a.detectVehicle()
        let zev = await a.isZEV
        XCTAssertTrue(zev)
        let identity = await a.currentIdentity()
        XCTAssertEqual(identity["obd_requirement_7E8"], "51")

        let got = try await a.readDIDs([0xF45B, 0xF4B6], ecu: "7E8")
        let pack = TestData.package
        let voltageDef = try XCTUnwrap(pack.zevOnUds?.dids.items.first { $0.id == 0xF4B6 })
        let items = ZEVLive.items(voltageDef, try XCTUnwrap(got[0xF4B6]))
        let system = try XCTUnwrap(items.first { $0.key == "zev.hv_voltage_system" })
        XCTAssertEqual(system.value, 400, accuracy: 0.001)
        XCTAssertEqual(system.unit, "V")
        XCTAssertFalse(items.contains { $0.key.hasSuffix("_supported") })
        // A plain ELM327 sends one frame: three DIDs per request, so eight are three requests.
        let eight: [UInt16] = [0xF45B, 0xF4A6, 0xF4B2, 0xF4B3, 0xF4B5, 0xF4B6, 0xF4B7, 0xF4B9]
        _ = try await a.readDIDs(eight, ecu: "7E8")
        XCTAssertEqual(stream.requests.suffix(3), ["22F45BF4A6F4B2", "22F4B3F4B5F4B6", "22F4B7F4B9"])
    }

    /// On an STN the request is segmented, so six DIDs go in one request (J1979-2's maximum).
    @MainActor
    func testSixDIDsPerRequestOnAnSTN() async throws {
        let stream = udsCar(requirement: 51)
        stream.script["STI"] = ok("STN2120 r4.4.1")
        let a = adapter(stream, paced: false)
        try await a.openAdapter()
        try await a.detectVehicle()
        let per = await a.didsPerRequest
        XCTAssertEqual(per, 6)
        let eight: [UInt16] = [0xF45B, 0xF4A6, 0xF4B2, 0xF4B3, 0xF4B5, 0xF4B6, 0xF4B7, 0xF4B9]
        _ = try await a.readDIDs(eight, ecu: "7E8")
        XCTAssertEqual(stream.requests.suffix(2), ["22F45BF4A6F4B2F4B3F4B5F4B6", "22F4B7F4B9"])
        let seg = try XCTUnwrap(stream.sent.lastIndex(of: "22F45BF4A6F4B2F4B3F4B5F4B6"))
        XCTAssertEqual(stream.sent[seg - 1], "STCSEGT1")
    }

    func testZEVPlanAndRequirements() throws {
        let pack = TestData.package
        // The ZEV values of PID 1C are the package's ZEV labels.
        let labels = try XCTUnwrap(pack.pid(0x1C)?.fields.first?.labels)
        for v in ObdOnUds.zevRequirements { XCTAssertTrue(labels[String(v)]?.contains("ZEV") ?? false, "\(v)") }
        XCTAssertEqual(labels.filter { $0.value.contains("ZEV") }.count, ObdOnUds.zevRequirements.count)
        // Only DIDs with fields of their own, announced, and not already a classic signal.
        let plan = ZEVLive.plan(supported: [0x0D, 0x5B, 0xB6, 0xB9], classicPids: [0x0D, 0x5B], package: pack)
        XCTAssertEqual(plan.map(\.id), [0xF4B6, 0xF4B9])
        XCTAssertEqual(ZEVLive.interval("fast"), 1)
        XCTAssertNil(ZEVLive.interval("static"))
    }

    /// `MonitorStatus(f501:)` reads the monitors in the package's flag order for F501.
    func testF501MonitorsFollowThePackage() throws {
        let def = try XCTUnwrap(TestData.package.udsDID(ObdOnUds.readinessDID))
        let packageKeys = def.fields.filter { $0.key.hasPrefix("readiness_supported_") }.map { ($0.flags ?? []).map(\.key) }
        let ours = MonitorStatus.f501Monitors.map { $0.map { k -> String in
            let key = k.dropFirst(4).lowercased()
            return key == "engine_cooling" ? "cooling" : key
        } }
        XCTAssertEqual(ours, packageKeys)
    }

    @MainActor
    func testDetectsKLineBySweepAndReadsIt() async throws {
        let stream = ScriptedStream()
        // The search gives up; CAN protocols report a CAN error; ISO 9141-2 answers.
        stream.script["0100"] = [.text("SEARCHING...\rUNABLE TO CONNECT\r\r>"),
                                 .text("CAN ERROR\r\r>"), .text("CAN ERROR\r\r>"), .text("CAN ERROR\r\r>"), .text("CAN ERROR\r\r>"),
                                 .text("BUS INIT: OK\r48 6B 10 41 00 BE 1F B8 11 AA\r\r>")]
        stream.script["ATDPN"] = ok("0")
        stream.script["010C"] = ok("48 6B 10 41 0C 0B B8 E3")
        let a = adapter(stream)
        try await a.detectVehicle()
        let identity = await a.currentIdentity()
        XCTAssertEqual(identity["protocol_id"], "3")
        let isCAN = await a.isCAN
        XCTAssertFalse(isCAN)
        XCTAssertEqual(stream.sent.filter { $0.hasPrefix("ATTP") }, ["ATTP6", "ATTP7", "ATTP8", "ATTP9", "ATTP3"])
        let rpm = try await a.exchange([0x01, 0x0C])
        XCTAssertEqual(rpm, [EcuResponse(source: "10", payload: [0x41, 0x0C, 0x0B, 0xB8])])
        // Per-module addressing does not exist on K-line: refused before anything is sent.
        let before = stream.sent.count
        do { _ = try await a.scanModule(request: "713", reply: "77D", reads: [[0x22, 0xF1, 0x90]]); XCTFail("scan on K-line") } catch {}
        XCTAssertEqual(stream.sent.count, before)
    }

    @MainActor
    func testNothingAnswersAnywhere() async {
        let stream = ScriptedStream()
        stream.script["0100"] = ok("UNABLE TO CONNECT")
        stream.script["ATDPN"] = ok("0")
        let a = adapter(stream)
        do { try await a.detectVehicle(); XCTFail("expected a failure") } catch {}
        XCTAssertEqual(stream.requests.filter { $0 != "0100" }, [], "only the classic probe went out: no bus, no UDS probe")
    }

    /// `LP ALERT`: the adapter is about to sleep and will have forgotten its settings.
    @MainActor
    func testSettingsAreSentAgainAfterAnAdapterRestart() async throws {
        let stream = ScriptedStream()
        stream.script["010C"] = [.text("LP ALERT\r\r>"), .text("7E8 04 41 0C 0B B8\r\r>")]
        let a = adapter(stream)
        do { _ = try await a.exchange([0x01, 0x0C]); XCTFail("expected the adapter error") } catch ElmError.reported(let fault) {
            XCTAssertEqual(fault.key, "lp_alert")
        } catch { XCTFail("\(error)") }
        let again = try await a.exchange([0x01, 0x0C])
        XCTAssertEqual(again.map(\.payload), [[0x41, 0x0C, 0x0B, 0xB8]])
        // Everything the adapter held is sent again: echo, line feeds, spaces, headers, the forgotten
        // events, the timeout, and the broadcast addressing. (The first three commands are this test's
        // adapter being pointed at the broadcast address for the first time: it was never opened.)
        XCTAssertEqual(stream.sent, ["ATFCSM0", "ATSH7DF", "ATAR", "010C",
                                     "ATE0", "ATL0", "ATS0", "ATH1", "ATFE", "ATST32", "ATFCSM0", "ATSH7DF", "ATAR", "010C"])
    }

    // MARK: - Brand modules

    private func module(_ json: String) throws -> BrandModule {
        BrandModule(path: "brands/test/doctored.json", file: try JSONDecoder().decode(BrandFile.self, from: Data(json.utf8)))
    }

    /// A brand file is data. Whatever it says, only 01 / 21 / 22 / 1A requests leave, byte for byte.
    @MainActor
    func testABrandFileCannotCauseAnotherServiceToBeSent() async throws {
        let doctored = try module(#"""
        {"schema":1,"kind":"brand_module","brand":"test","status":"community","makes":[],"wmi":[],
         "ecus":[{"key":"e","name":"E","tx":"7E0","rx":"7E8","bus":"obd_can"}],
         "parameters":[
          {"key":"good","name":"g","ecu":"e","service":"22","request":"22F190","fields":[]},
          {"key":"kwp","name":"k","ecu":"e","service":"21","request":"2101","fields":[]},
          {"key":"write","name":"w","ecu":"e","service":"2E","request":"2EF19000","fields":[]},
          {"key":"lying","name":"l","ecu":"e","service":"22","request":"2EF19000","fields":[]},
          {"key":"routine","name":"r","ecu":"e","service":"31","request":"310102","fields":[]},
          {"key":"session","name":"s","ecu":"e","service":"10","request":"1002","fields":[]},
          {"key":"clear","name":"c","ecu":"e","service":"22","request":"14FFFFFF","fields":[]},
          {"key":"junk","name":"j","ecu":"e","service":"22","request":"22F1ZZ","fields":[]},
          {"key":"long","name":"x","ecu":"e","service":"22","request":"22F190F191F192F193","fields":[]},
          {"key":"bare","name":"b","ecu":"e","service":"22","request":"22","fields":[]},
          {"key":"ext","name":"e","ecu":"e","service":"22","request":"22F191","session":"extended","fields":[]}
         ]}
        """#)
        let plan = BrandRead.plan(doctored, headerLen: 3, extendedSessionPermitted: true)
        XCTAssertEqual(plan.ecus.count, 1)
        XCTAssertEqual(plan.ecus[0].steps.map(\.parameter), ["good", "kwp"])
        XCTAssertEqual(plan.ecus[0].extendedSteps.map(\.parameter), ["ext"])
        for key in ["write", "lying", "routine", "session", "clear", "junk", "long", "bare"] {
            guard case .invalidRequest = plan.skipped[key] else { XCTFail("\(key): \(String(describing: plan.skipped[key]))"); continue }
        }
        XCTAssertEqual(BrandRead.plan(doctored, headerLen: 3, extendedSessionPermitted: false).skipped["ext"], .sessionNotPermitted)

        let stream = ScriptedStream()
        stream.script["22F190"] = ok("7E8 05 62 F1 90 41 42")
        stream.script["010D"] = ok("7E8 03 41 0D 00")
        stream.script["1003"] = ok("7E8 02 50 03")
        let a = adapter(stream)
        let answers = try await a.readBrand(plan.ecus[0])
        XCTAssertEqual(stream.requests, ["22F190", "2101", "010D", "1003", "22F191", "1001"])
        XCTAssertFalse(answers.sessionRefused)
        XCTAssertEqual(answers.answers["good"], [0x62, 0xF1, 0x90, 0x41, 0x42])
        XCTAssertEqual(answers.answers["kwp"], .some(nil))

        // A plan built by hand around the planner is stopped by the adapter before anything is sent.
        let forged = ScriptedStream()
        let b = adapter(forged)
        for bad: [UInt8] in [[0x2E, 0xF1, 0x90, 0x00], [0x10, 0x02], [0x27, 0x01], [0x14, 0xFF, 0xFF, 0xFF], [0x31, 0x01, 0x02, 0x03], [0x11, 0x01], [0x3E, 0x00], [0x19, 0x02, 0xFF]] {
            for extended in [false, true] {
                var forgedPlan = BrandRead.ECUPlan(ecu: "e", tx: "7E0", rx: "7E8")
                let step = BrandRead.Step(parameter: "p", request: bad)
                if extended { forgedPlan.extendedSteps = [step] } else { forgedPlan.steps = [.init(parameter: "ok", request: [0x22, 0xF1, 0x90]), step] }
                do { _ = try await b.readBrand(forgedPlan); XCTFail("\(bad) was accepted") } catch {}
            }
        }
        XCTAssertEqual(forged.sent, [])
    }

    /// Every brand file of the package through the real adapter, on an 11-bit and on a 29-bit connection:
    /// what reaches the wire is the four read services, and the read session around the rows that ask for it.
    ///
    /// Twice. With a vehicle that answers nothing, each ECU is given up after three silent rows. With one
    /// that answers every row, all of them are sent — the 7,092 rows of the share-alike packs included —
    /// and what was sent is held against the files byte for byte: nothing but the planned requests, each
    /// exactly as its file writes it, plus `10 03` / `10 01` around the rows that ask for the session
    /// and the speed checks.
    @MainActor
    func testEveryPackageBrandModuleSendsOnlyReads() async throws {
        let modules = TestData.brandModules
        XCTAssertEqual(modules.map(\.path), TestData.manifestBrandFiles, "every brand file of the manifest is walked")
        let started = Date()
        var sentRequests = 0
        var planned = 0, skipped = 0, walked = 0
        for answering in [false, true] {
            for wide in [false, true] {
                let stream = ScriptedStream()
                stream.script["1003"] = ok(wide ? "18DAF110 02 50 03" : "7E8 02 50 03")
                stream.script["010D"] = ok(wide ? "18DAF110 03 41 0D 00" : "7E8 03 41 0D 00")
                // Unpaced: sixteen thousand scripted requests at the app's 10 per second would take half
                // an hour. The pacing itself is the app's default, checked below.
                let a = adapter(stream, paced: false)
                if wide {
                    stream.script["0100"] = ok("18 DA F1 10 06 41 00 BE 1F A8 13")
                    stream.script["ATDPN"] = ok("A7")
                    try await a.detectVehicle()
                }
                if answering {
                    // The ECU the adapter listens to gives a positive answer with one data byte.
                    stream.responder = { [unowned stream] request in
                        guard let rx = stream.listeningTo, let bytes = Bytes.fromHex(request), bytes.count <= 6 else { return nil }
                        let answer = [bytes[0] &+ 0x40] + bytes.dropFirst() + [0x00]
                        return "\(rx) \(Bytes.hx(answer.count)) " + answer.map { Bytes.hx(Int($0)) }.joined(separator: " ")
                    }
                }
                var expected: [String] = []
                for module in modules {
                    let plan = BrandRead.plan(module, headerLen: wide ? 8 : 3, extendedSessionPermitted: true)
                    let steps = plan.ecus.flatMap { $0.steps + $0.extendedSteps }
                    XCTAssertEqual(steps.count + plan.skipped.count, module.parameters.count, module.id)
                    planned += steps.count
                    skipped += plan.skipped.count
                    for step in steps {
                        // Byte for byte what the file says, and one of the four read services.
                        XCTAssertEqual(Bytes.hex(step.request), module.parameter(step.parameter)?.request, "\(module.id) \(step.parameter)")
                        XCTAssertTrue(BrandRead.isPermitted(step.request), "\(module.id) \(step.parameter)")
                    }
                    for ecu in plan.ecus {
                        // The scripted ECU answers 10 03 only on its own id; give every ECU that answer.
                        stream.script["1003"] = ok("\(ecu.rx) 02 50 03")
                        // A long recheck interval: the speed is still asked before every session, and this
                        // walk is about the rows (the recheck has its own test).
                        let answers = try await a.readBrand(ecu, timeout: 0.1, recheckEvery: 3600)
                        guard answering else { continue }
                        for step in ecu.steps + ecu.extendedSteps {
                            expected.append(Bytes.hex(step.request))
                            // Six request bytes and the data byte make a single frame; a seventh does not fit one.
                            guard step.request.count <= 6 else { continue }
                            XCTAssertEqual(answers.answers[step.parameter] ?? nil,
                                           [step.request[0] &+ 0x40] + step.request.dropFirst() + [0x00], "\(module.id) \(step.parameter)")
                        }
                    }
                }
                let requests = stream.requests.filter { $0 != "0100" && $0 != "010D" }
                sentRequests += requests.count
                for request in requests {
                    let bytes = TestData.bytes(request)
                    XCTAssertTrue(BrandRead.allowedServices.contains(bytes[0]) || bytes == BrandRead.extendedSession || bytes == BrandRead.defaultSession, request)
                    XCTAssertTrue(WritePolicy.isAllowedWithoutApproval(bytes), request)
                }
                if answering {
                    // Everything that went out besides the session and the speed is a planned row, as written.
                    let rows = requests.filter { $0 != "1003" && $0 != "1001" }
                    walked += rows.count
                    XCTAssertEqual(Set(rows).subtracting(expected), [], "sent without being a row of a file")
                    XCTAssertEqual(rows.sorted(), expected.sorted(), "every planned row once, and nothing else")
                }
            }
        }
        // Silent pass: three rows per ECU. Answering pass: every planned row.
        XCTAssertGreaterThan(sentRequests, 100)
        XCTAssertEqual(planned + skipped, 4 * modules.map(\.parameters.count).reduce(0, +))
        let raw = TestData.manifestBrandFiles.map(TestData.rawBrandFile)
        XCTAssertEqual(modules.map(\.parameters.count).reduce(0, +), raw.map(\.rows).reduce(0, +), "no row lost by the decoder")
        XCTAssertEqual(modules.filter { $0.file.license == "CC-BY-SA-4.0" }.map(\.parameters.count).reduce(0, +),
                       raw.filter { $0.license == "CC-BY-SA-4.0" }.map(\.rows).reduce(0, +))
        XCTAssertGreaterThanOrEqual(raw.filter { $0.license == "CC-BY-SA-4.0" }.map(\.rows).reduce(0, +), 7092)
        XCTAssertGreaterThan(walked, 7000, "the rows of the large files reached the wire")
        XCTAssertLessThan(Date().timeIntervalSince(started), 120, "the walk stays quick enough to run every time")
        XCTAssertEqual(Elm327Adapter.defaultMinInterval, 0.1, "the app still asks at most ten requests a second")
    }

    /// A run over a large module is cut to the cap before it reaches the adapter: forty rows of a
    /// thousand go out, and the rest only with the next run.
    @MainActor
    func testARunOverALargeModuleSendsNoMoreThanTheCap() async throws {
        let module = try XCTUnwrap(TestData.brandModules.first { $0.id == "vag/obdb_vag_engine" })
        XCTAssertGreaterThan(module.parameters.count, 1000)
        let stream = ScriptedStream()
        stream.script["010D"] = ok("7E8 03 41 0D 00")
        stream.script["1003"] = ok("7E8 02 50 03")
        stream.responder = { request in
            guard let bytes = Bytes.fromHex(request), bytes.count == 3 else { return nil }
            // Every fourth identifier is one this ECU does not have.
            if bytes[2] % 4 == 0 { return "7E8 03 7F \(Bytes.hx(Int(bytes[0]))) 31" }
            return "7E8 04 \(Bytes.hx(Int(bytes[0] &+ 0x40))) \(Bytes.hx(Int(bytes[1]))) \(Bytes.hx(Int(bytes[2]))) 00"
        }
        let a = adapter(stream)
        let full = BrandRead.plan(module, headerLen: 3, extendedSessionPermitted: true)
        var memory = BrandRun.Memory()
        var result = BrandRun.Result()
        var wanted = full.ecus.flatMap { $0.steps + $0.extendedSteps }.map(\.parameter)
        var runs = 0
        var refused: Set<String> = []
        while !wanted.isEmpty && runs < 3 {
            runs += 1
            let before = stream.requests.count
            let (now, later) = BrandRun.take(BrandRead.plan(module, headerLen: 3, extendedSessionPermitted: true, only: Set(wanted)),
                                             module: module.id, memory: memory)
            XCTAssertEqual(now.ecus.map { $0.steps.count + $0.extendedSteps.count }.reduce(0, +), BrandRun.cap)
            var left: [String] = []
            for ecu in now.ecus {
                let answers = try await a.readBrand(ecu, timeout: 0.1)
                left += BrandRun.fold(ecu, answers: answers.answers, sessionRefused: answers.sessionRefused,
                                      blocked: answers.sessionBlocked, cancelled: false, module: module, result: &result, memory: &memory)
            }
            XCTAssertEqual(left, [])
            let rows = stream.requests[before...].filter { !["010D", "1003", "1001"].contains($0) }
            XCTAssertEqual(rows.count, BrandRun.cap, "run \(runs)")
            wanted = later
            refused = memory.notOnVehicle[module.id] ?? []
        }
        XCTAssertEqual(runs, 3)
        XCTAssertEqual(result.outcomes.count, 3 * BrandRun.cap)
        XCTAssertFalse(refused.isEmpty)
        // Asked for again, the rows the vehicle refused with 7F 22 31 are not sent a second time.
        let again = BrandRun.take(BrandRead.plan(module, headerLen: 3, extendedSessionPermitted: true, only: Set(result.outcomes.keys)),
                                  module: module.id, memory: memory)
        let asked = Set(again.now.ecus.flatMap { $0.steps + $0.extendedSteps }.map(\.parameter))
        XCTAssertTrue(asked.isDisjoint(with: refused))
        XCTAssertEqual(Set(again.now.skipped.filter { $0.value == .notOnThisVehicle }.keys), refused)
    }

    // MARK: - Bus width (AUD-27, AUD-28)

    /// Single-ECU pairs follow the width of the bus: the standard 7E0-7E7 range on 11-bit, the ECUs that
    /// answered on 29-bit (18DAF1xx → 18DAxxF1), never an 11-bit id on a 29-bit bus.
    func testPhysicalPairsFollowTheBusWidth() {
        let narrow = UDS.physicalPairs(responders: ["7E8"], headerLen: 3)
        XCTAssertEqual(narrow.map(\.request), ["7E0", "7E1", "7E2", "7E3", "7E4", "7E5", "7E6", "7E7"])
        XCTAssertEqual(narrow.map(\.reply).first, "7E8")
        let wide = UDS.physicalPairs(responders: ["18DAF118", "18 DA F1 10", "18DAF110", "7E8", "18DAF1F1"], headerLen: 8)
        XCTAssertEqual(wide.map(\.request), ["18DA10F1", "18DA18F1"])
        XCTAssertEqual(wide.map(\.reply), ["18DAF110", "18DAF118"])
        XCTAssertEqual(UDS.physicalPairs(responders: [], headerLen: 8).map(\.request).first, "18DA10F1")
        XCTAssertEqual(UDS.physicalPairs(responders: [], headerLen: 8).count, 8)
        for pair in wide + UDS.physicalPairs(responders: [], headerLen: 8) {
            XCTAssertTrue(Elm327Adapter.idFits(pair.request, headerLen: 8))
            XCTAssertTrue(Elm327Adapter.idFits(pair.reply, headerLen: 8))
        }
    }

    /// The adapter check's single-ECU test on a 29-bit car addresses an ECU that answered there.
    @MainActor
    func testTheAdapterCheckAddressesAnECUOnA29BitBus() async throws {
        let stream = ScriptedStream()
        stream.script["0100"] = ok("18 DA F1 10 06 41 00 BE 1F A8 13")
        stream.script["ATDPN"] = ok("A7")
        let a = adapter(stream, paced: false)
        try await a.detectVehicle()
        let check = await a.check(samples: 2)
        XCTAssertTrue(check.targeted.ok, check.targeted.detail)
        XCTAssertTrue(stream.sent.contains { $0.hasPrefix("ATSH") && $0.contains("DA10F1") }, "\(stream.sent)")
        XCTAssertFalse(stream.sent.contains { $0.contains("7E0") })
    }


    // MARK: - Kinds, not words (AUD-53)

    /// A lost link is a kind of error; the bus width comes from the protocol number.
    @MainActor
    func testALostLinkAndTheBusWidthAreTyped() async {
        let buffer = ReadBuffer()
        buffer.fail("Bluetooth disconnected: gone")
        do {
            _ = try await buffer.readUntil(0x3E, timeout: 0.1)
            XCTFail("a failed link read something")
        } catch let error as TransportError {
            XCTAssertTrue(error.isLinkLost)
            guard case .linkLost = error else { return XCTFail("\(error)") }
        } catch {
            XCTFail("\(error)")
        }
        XCTAssertFalse(TransportError.timeout("x").isLinkLost)
        XCTAssertFalse(TransportError.failed("the link was closed, says the text").isLinkLost, "words do not decide")

        XCTAssertEqual(VehicleSession.canIDBits(["protocol_id": "6"]), 11)
        XCTAssertEqual(VehicleSession.canIDBits(["protocol_id": "9", "protocol": "something else"]), 29)
        XCTAssertNil(VehicleSession.canIDBits(["protocol_id": "3"]), "K-line")
        XCTAssertNil(VehicleSession.canIDBits(["protocol_id": "A"]), "user CAN is not ISO 15765-4")
        XCTAssertEqual(VehicleSession.canIDBits(["protocol": "ISO 15765-4 CAN (29 bit, 500 kbaud)"]), 29, "an older identity")
        XCTAssertNil(VehicleSession.canIDBits([:]))
    }

}
