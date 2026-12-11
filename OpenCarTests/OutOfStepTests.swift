import XCTest
@testable import OpenCar

/// Every adapter command waits for its own prompt, and an answer that belongs to another command is
/// noticed (Audi A3 8Y, 2026-12-11: an `ATAR` whose answer was never read put every later answer one
/// behind — `22 F197` was "answered" with `OK`, and its real answer arrived during the next command).
final class OutOfStepTests: XCTestCase {
    @MainActor
    private func adapter(_ stream: ScriptedStream) -> Elm327Adapter {
        _ = TestData.package
        return Elm327Adapter(stream: stream, log: TrafficLog(), minInterval: 0)
    }

    private func ok(_ lines: String...) -> [ScriptedStream.Reply] { [.text(lines.joined(separator: "\r") + "\r\r>")] }

    /// "GW High" as a gateway would name itself (`62 F1 97 …`), in ISO-TP frames from 77A.
    private static let gatewayName: [UInt8] = [0x62, 0xF1, 0x97] + Array("GW High".utf8)

    // MARK: - The trace

    /// The sequence of the session: a module read ends, the restore's last command (`ATAR`) is written
    /// and its write "fails" before the answer is read, and the next module is the gateway. The gateway's
    /// name must be read, nothing may be asked of the vehicle twice, and the adapter must have been
    /// brought back to a known prompt before the next header was set.
    @MainActor
    func testAnUnansweredATARDoesNotCostTheNextModule() async throws {
        let stream = ScriptedStream()
        stream.script["19022D"] = ok("7E9 03 7F 19 78", "7E9 03 59 02 FF")
        stream.script["22F197"] = ok(SessionTests.isotp("77A", Self.gatewayName))
        stream.writeFailsAfterSending["ATAR"] = TransportError.timeout("Writing to the adapter did not finish within 5 s")
        let a = adapter(stream)

        let gearbox = try await a.scanModule(request: "7E1", reply: "7E9", reads: [[0x19, 0x02, 0x2D]])
        XCTAssertEqual(gearbox[0].map(\.payload), [[0x59, 0x02, 0xFF]])
        let afterRestore = stream.sent.count
        XCTAssertEqual(stream.sent.last, "ATAR")

        let gateway = try await a.scanModule(request: "710", reply: "77A", reads: [[0x22, 0xF1, 0x97]])
        XCTAssertEqual(gateway[0].map(\.payload), [Self.gatewayName], "the gateway is read, not dropped")
        XCTAssertEqual(stream.requests, ["19022D", "22F197"], "each request to the vehicle once")
        let next = Array(stream.sent[afterRestore...])
        XCTAssertEqual(next.first, "ATRV", "the line is brought back in step before the next header: \(next)")
        XCTAssertLessThan(try XCTUnwrap(next.lastIndex(of: "ATRV")), try XCTUnwrap(next.firstIndex(of: "ATSH710")))
        XCTAssertFalse(stream.sent.contains("<bare CR>"))
        let state = await a.addressing
        XCTAssertEqual(state, .broadcast, "and the adapter ends pointed at the broadcast address")
    }

    /// A lost link is not "out of step": nothing is sent after it.
    @MainActor
    func testALostLinkIsNotResynchronised() async {
        let stream = ScriptedStream()
        let a = adapter(stream)
        stream.lost = true
        do { _ = try await a.exchange([0x01, 0x0C]); XCTFail("expected a failure") } catch {}
        XCTAssertEqual(stream.sent, [], "no resynchronisation over a link that is gone")
        XCTAssertTrue(Elm327Adapter.isLinkLost(TransportError.linkLost("gone")))
        XCTAssertFalse(Elm327Adapter.isLinkLost(TransportError.timeout("late")))
    }

    // MARK: - Detection

    func testWhatIsNoAnswerToARequest() {
        XCTAssertTrue(ElmReply.isOutOfStep("OK\r\r>"))
        XCTAssertTrue(ElmReply.isOutOfStep("\r>"))
        XCTAssertTrue(ElmReply.isOutOfStep(">"))
        XCTAssertTrue(ElmReply.isOutOfStep("STOPPED\r\r>"))
        XCTAssertTrue(ElmReply.isOutOfStep("77A 10 10 62 F1 97 47 57 32\rSTOPPED\r\r>"))
        XCTAssertFalse(ElmReply.isOutOfStep("NO DATA\r\r>"))
        XCTAssertFalse(ElmReply.isOutOfStep("7E8 03 41 0D 00\r\r>"))
        XCTAssertFalse(ElmReply.isOutOfStep("SEARCHING...\r7E8 06 41 00 BE 3E A8 13\r\r>"))
        XCTAssertFalse(ElmReply.isOutOfStep("BUS INIT: OK\r48 6B 10 41 00 BE 3E A8 13 5B\r\r>"))
        XCTAssertFalse(ElmReply.isOutOfStep("?\r\r>"))
        XCTAssertFalse(ElmReply.isOutOfStep("CAN ERROR\r\r>"))
    }

    /// `OK`, `STOPPED` or a bare prompt in answer to a read: the adapter is resynchronised and the read is
    /// asked once more — once.
    @MainActor
    func testAReadAnsweredWithAnotherCommandsAnswerIsRepeatedOnce() async throws {
        for stray in ["OK\r\r>", "STOPPED\r\r>", "\r>", "77A 03 7F 22 31\rSTOPPED\r\r>"] {
            let stream = ScriptedStream()
            stream.script["010C"] = [.text(stray), .text("7E8 04 41 0C 0E 7E\r\r>")]
            let a = adapter(stream)
            let answer = try await a.exchange([0x01, 0x0C])
            XCTAssertEqual(answer.map(\.payload), [[0x41, 0x0C, 0x0E, 0x7E]], stray)
            XCTAssertEqual(stream.requests, ["010C", "010C"], stray)
            let first = try XCTUnwrap(stream.sent.firstIndex(of: "010C"))
            XCTAssertEqual(stream.sent[first + 1], "ATRV", "resynchronised before it is asked again: \(stream.sent)")
        }
        // Still out of step the second time: reported, not asked a third time.
        let stream = ScriptedStream()
        stream.script["010C"] = [.text("OK\r\r>")]
        do { _ = try await adapter(stream).exchange([0x01, 0x0C]); XCTFail("an OK was taken for an answer") } catch {}
        XCTAssertEqual(stream.requests, ["010C", "010C"])
    }

    /// The same answer to something that is not a read: the line is resynchronised, the request is not
    /// sent a second time, and the outcome is reported as unknown.
    @MainActor
    func testAWriteAnsweredWithAnotherCommandsAnswerIsNeverRepeated() async {
        for stray in ["OK\r\r>", "STOPPED\r\r>", "\r>"] {
            let stream = ScriptedStream()
            stream.script["010D"] = [.text("7E8 03 41 0D 00\r\r>")]
            stream.script["1003"] = [.text("77D 02 50 03\r\r>")]
            stream.script["220600"] = [.text("77D 04 62 06 00 AA\r\r>")]
            stream.script["2E0600BB"] = [.text(stray)]
            let a = adapter(stream)
            do {
                _ = try await a.writeDID(request: "713", reply: "77D", did: 0x0600, value: [0xBB], expectOld: [0xAA],
                                         loginCode: nil, pro: true, confirmed: true, onBackup: { _ in })
                XCTFail("a write nobody answered was reported as done (\(stray))")
            } catch {}
            XCTAssertEqual(stream.requests.filter { $0 == "2E0600BB" }.count, 1, "\(stray): \(stream.sent)")
            let written = stream.sent.firstIndex(of: "2E0600BB") ?? 0
            XCTAssertEqual(stream.sent[written + 1], "ATRV", "\(stray): resynchronised first: \(stream.sent)")
            XCTAssertFalse(stream.sent.contains("<bare CR>"))
        }
    }

    /// A setting answered with frames instead of `OK` is another command's answer too.
    @MainActor
    func testASettingAnsweredWithFramesResynchronises() async throws {
        let stream = ScriptedStream()
        stream.script["ATSH713"] = [.text("7E8 03 41 0D 00\r\r>"), .text("OK\r\r>")]
        stream.script["22F197"] = ok(SessionTests.isotp("77D", [0x62, 0xF1, 0x97] + Array("ESC".utf8)))
        let a = adapter(stream)
        do { _ = try await a.scanModule(request: "713", reply: "77D", reads: [[0x22, 0xF1, 0x97]]); XCTFail("expected the failed set-up") } catch {}
        XCTAssertEqual(stream.requests, [], "nothing is asked through a header the adapter did not confirm")
        let answers = try await a.scanModule(request: "713", reply: "77D", reads: [[0x22, 0xF1, 0x97]])
        XCTAssertEqual(answers[0].count, 1)
        XCTAssertTrue(stream.sent.contains("ATRV"))
    }

    // MARK: - The Bluetooth write wait (the cause)

    /// The watchdog of a wait that is over must not end the next wait of the same name.
    func testAStaleWatchdogDoesNotEndTheNextWait() async throws {
        let gate = PhaseGate()
        try await gate.wait("Writing to the adapter", timeout: 5) { gate.finish("Writing to the adapter", .success(())) }
        let first = gate.currentGeneration
        let second = Task { try await gate.wait("Writing to the adapter", timeout: 5) {} }
        while gate.current == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        // What the cancelled watchdog of the first wait used to do, a moment after the second began.
        gate.expire("Writing to the adapter", generation: first, timeout: 5)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(gate.current, "Writing to the adapter", "the second wait is still waiting")
        gate.finish("Writing to the adapter", .success(()))
        try await second.value
        XCTAssertNil(gate.current)
    }

    func testAWaitStillTimesOutAndACallbackForAnotherStepIsIgnored() async {
        let gate = PhaseGate()
        let started = Date()
        do {
            try await gate.wait("Connecting", timeout: 0.05) { gate.finish("Writing to the adapter", .success(())) }
            XCTFail("expected the timeout")
        } catch TransportError.timeout(let message) {
            XCTAssertTrue(message.contains("Connecting"), message)
        } catch { XCTFail("\(error)") }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.04)
        // Many waits in a row, each finished at once: none is failed by the watchdog of the one before.
        for _ in 0..<300 {
            do { try await gate.wait("Writing to the adapter", timeout: 5) { gate.finish("Writing to the adapter", .success(())) } }
            catch { XCTFail("\(error)"); break }
        }
    }

    // MARK: - The read buffer

    /// A reader is woken by the bytes, returns up to the prompt, and leaves the rest.
    func testTheReaderIsWokenByTheBytes() async throws {
        let buffer = ReadBuffer()
        let started = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { buffer.append(Array("41 0C".utf8)) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.10) { buffer.append(Array(" 0E 7E\r>OK".utf8)) }
        let text = String(decoding: try await buffer.readUntil(elmPrompt, timeout: 5), as: UTF8.self)
        XCTAssertEqual(text, "41 0C 0E 7E\r>")
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0)
        XCTAssertEqual(String(decoding: buffer.peek(), as: UTF8.self), "OK")
    }

    func testTheReaderTimesOutAndALostLinkEndsIt() async {
        let buffer = ReadBuffer()
        buffer.append(Array("41".utf8))
        let started = Date()
        do { _ = try await buffer.readUntil(elmPrompt, timeout: 0.1); XCTFail("expected the timeout") } catch TransportError.timeout(let message) {
            XCTAssertTrue(message.contains("2 bytes"), message)
        } catch { XCTFail("\(error)") }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.09)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { buffer.fail("Bluetooth disconnected") }
        do { _ = try await buffer.readUntil(elmPrompt, timeout: 5); XCTFail("expected the lost link") } catch let error as TransportError {
            XCTAssertTrue(error.isLinkLost)
        } catch { XCTFail("\(error)") }
    }

    /// Cancelling the task that waits does not end the read: the answer of a command that was written is
    /// read, so it cannot be taken for the next command's.
    func testACancelledTaskStillReadsItsAnswer() async throws {
        let buffer = ReadBuffer()
        let reader = Task { try await buffer.readUntil(elmPrompt, timeout: 5) }
        try await Task.sleep(nanoseconds: 20_000_000)
        reader.cancel()
        try await Task.sleep(nanoseconds: 20_000_000)
        buffer.append(Array("OK\r>".utf8))
        let text = String(decoding: try await reader.value, as: UTF8.self)
        XCTAssertEqual(text, "OK\r>")
        XCTAssertEqual(buffer.peek(), [])
    }
}
