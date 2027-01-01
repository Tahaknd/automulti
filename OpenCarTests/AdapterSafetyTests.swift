import XCTest
@testable import OpenCar

/// What reaches the wire when things go wrong on the line: an adapter that restarts in the middle of a
/// session, answers that arrive late or belong to another request, a vehicle that is moving. Every test
/// drives the real `Elm327Adapter` over the scripted byte stream and asserts on what was written to it.
final class AdapterSafetyTests: XCTestCase {
    @MainActor
    private func adapter(_ stream: ScriptedStream) -> Elm327Adapter {
        _ = TestData.package
        return Elm327Adapter(stream: stream, log: TrafficLog())
    }

    private func ok(_ lines: String...) -> [ScriptedStream.Reply] { [.text(lines.joined(separator: "\r") + "\r\r>")] }

    /// A standing car, a module at 713/77D holding AA in DID 0600 and accepting BB.
    private func writeScript(_ stream: ScriptedStream, write: String = "77D 03 6E 06 00", readback: String = "77D 04 62 06 00 BB") {
        stream.script["010D"] = ok("7E8 03 41 0D 00")
        stream.script["1003"] = ok("77D 02 50 03")
        stream.script["220600"] = [.text("77D 04 62 06 00 AA\r\r>"), .text(readback + "\r\r>")]
        stream.script["2E0600BB"] = ok(write)
    }

    @MainActor
    private func write(_ a: Elm327Adapter) async throws -> CodingWrite.Result {
        try await a.writeDID(request: "713", reply: "77D", did: 0x0600, value: [0xBB], expectOld: [0xAA],
                             loginCode: nil, pro: true, confirmed: true, onBackup: { _ in })
    }

    /// The last `ATSH…` written before the first occurrence of `request`.
    private func header(before request: String, in sent: [String]) -> String? {
        guard let at = sent.firstIndex(of: request) else { return nil }
        return sent[..<at].last { $0.hasPrefix("ATSH") }
    }

    // MARK: - A. The adapter restarts in the middle of a session

    /// The banner arrives by itself after the backup was read. The adapter is back on its defaults —
    /// functional header 7DF, no filter. The approved write must not leave.
    @MainActor
    func testABannerBeforeTheWriteStopsTheWrite() async {
        let stream = ScriptedStream()
        writeScript(stream)
        stream.unsolicitedAfter["220600"] = "\r\rELM327 v1.5\r\r>"
        let a = adapter(stream)
        do { _ = try await write(a); XCTFail("the write went through an adapter that had restarted") } catch {
            XCTAssertFalse(error is CodingWrite.Refusal, "not the module's refusal: \(error)")
        }
        XCTAssertFalse(stream.requests.contains("2E0600BB"), "\(stream.sent)")
        // Everything is sent again, and the adapter is not asked to repeat anything.
        for setting in ["ATE0", "ATL0", "ATS0", "ATH1", "ATSH7DF", "ATAR"] { XCTAssertTrue(stream.sent.contains(setting), setting) }
        XCTAssertFalse(stream.sent.contains("<bare CR>"))
        let state = await a.addressing
        XCTAssertEqual(state, .broadcast)
    }

    /// `LV RESET` in the answer to the session request: same thing, seen one request earlier.
    @MainActor
    func testAResetBeforeTheWriteStopsTheWrite() async {
        for sign in ["LV RESET", "ELM327 v2.1", "ERR94", "LP ALERT"] {
            let stream = ScriptedStream()
            writeScript(stream)
            stream.script["1003"] = ok(sign)
            do { _ = try await write(adapter(stream)); XCTFail("\(sign): written") } catch {}
            XCTAssertFalse(stream.requests.contains("2E0600BB"), sign)
            XCTAssertFalse(stream.requests.contains("220600"), "\(sign): nothing more goes to the module")
        }
    }

    /// A reset sign in the answer to an adapter command (the header being set) is seen too.
    @MainActor
    func testAResetWhileTheHeaderIsSetStopsTheWrite() async {
        let stream = ScriptedStream()
        writeScript(stream)
        // First ATSH713 is the set-up, the second the one immediately before the write.
        stream.script["ATSH713"] = [.text("OK\r\r>"), .text("LV RESET\r\r>")]
        do { _ = try await write(adapter(stream)); XCTFail("written") } catch {}
        XCTAssertFalse(stream.requests.contains("2E0600BB"))
    }

    /// The write itself was in flight when the adapter restarted: sent once, outcome unknown, never a
    /// refusal and never sent again.
    @MainActor
    func testAResetDuringTheWriteIsAnUnknownOutcome() async {
        let stream = ScriptedStream()
        writeScript(stream, write: "LV RESET")
        do {
            _ = try await write(adapter(stream))
            XCTFail("expected an unknown outcome")
        } catch let refusal as CodingWrite.Refusal {
            XCTAssertEqual(refusal, .outcomeUnknown(readback: nil))
        } catch { XCTFail("\(error)") }
        XCTAssertEqual(stream.requests.filter { $0 == "2E0600BB" }.count, 1)
        XCTAssertEqual(stream.requests.last, "2E0600BB", "nothing is sent to the vehicle through an adapter in an unknown state")
    }

    /// The header, the filter and the flow control are set again immediately before the write, and the
    /// adapter must say OK to each. One `?` and the write stays here.
    @MainActor
    func testTheTargetIsSetAgainImmediatelyBeforeTheWrite() async throws {
        let stream = ScriptedStream()
        writeScript(stream)
        _ = try await write(adapter(stream))
        let sent = stream.sent
        let backup = try XCTUnwrap(sent.firstIndex(of: "220600"))
        let written = try XCTUnwrap(sent.firstIndex(of: "2E0600BB"))
        let between = Array(sent[(backup + 1)..<written])
        for setting in ["ATSH713", "ATCRA77D", "ATFCSH713", "ATFCSD300000", "ATFCSM1"] {
            XCTAssertTrue(between.contains(setting), "\(setting) not sent between the backup and the write: \(between)")
        }
        XCTAssertEqual(header(before: "2E0600BB", in: sent), "ATSH713")
        XCTAssertEqual(header(before: "010D", in: sent), "ATSH7DF", "the speed is asked on the broadcast address")

        for refused in ["ATSH713", "ATCRA77D", "ATFCSH713"] {
            let stream = ScriptedStream()
            writeScript(stream)
            stream.script[refused] = [.text("OK\r\r>"), .text("?\r\r>")]
            do { _ = try await write(adapter(stream)); XCTFail("written although the adapter refused \(refused)") } catch {}
            XCTAssertFalse(stream.requests.contains("2E0600BB"), refused)
        }
    }

    /// A restart seen during a read (a poll): the settings are sent again, and the next thing that is not
    /// a read is refused once — it was decided on before the restart. Asked again, it goes.
    @MainActor
    func testTheNextWriteAfterARestartIsRefusedOnce() async throws {
        let stream = ScriptedStream()
        stream.script["010C"] = ok("LV RESET")
        stream.script["010D"] = ok("7E8 03 41 0D 00")
        stream.script["04"] = ok("7E8 01 44")
        let a = adapter(stream)
        _ = try? await a.exchange([0x01, 0x0C])
        do { _ = try await a.clearEmissionCodes(confirmed: true); XCTFail("cleared straight after a restart") } catch {}
        XCTAssertFalse(stream.requests.contains("04"))
        XCTAssertTrue(stream.sent.contains("ATH1"))
        let cleared = try await a.clearEmissionCodes(confirmed: true)
        XCTAssertEqual(cleared.map(\.payload), [[0x44]])
        XCTAssertEqual(stream.requests.filter { $0 == "04" }.count, 1)
    }

    /// A module read that meets a restart is abandoned: its remaining requests would go out on 7DF.
    @MainActor
    func testAScanIsAbandonedWhenTheAdapterRestarts() async {
        let stream = ScriptedStream()
        stream.script["22F190"] = ok("LV RESET")
        let a = adapter(stream)
        do {
            _ = try await a.scanModule(request: "713", reply: "77D", reads: [[0x22, 0xF1, 0x90], [0x22, 0xF1, 0x91], [0x22, 0xF1, 0x92]])
            XCTFail("the scan went on")
        } catch {}
        XCTAssertEqual(stream.requests, ["22F190"])
    }

    // MARK: - B. Answers that are not the answer

    /// A speed of zero that nobody asked for arrives after a poll. The clear that follows asks for the
    /// speed itself and gets 80 km/h: the stray zero must not stand in for it.
    @MainActor
    func testAStraySpeedAnswerDoesNotApproveAClear() async throws {
        let stream = ScriptedStream()
        stream.script["010C"] = ok("7E8 04 41 0C 0B B8")
        stream.unsolicitedAfter["010C"] = "7E8 03 41 0D 00\r\r>"
        stream.script["010D"] = ok("7E8 03 41 0D 50")
        stream.script["04"] = ok("7E8 01 44")
        let a = adapter(stream)
        _ = try await a.exchange([0x01, 0x0C])
        do { _ = try await a.clearModuleFaults(request: "713", reply: "77D", pro: true, confirmed: true); XCTFail("cleared while moving") } catch let blocked as Elm327Adapter.NotStationary {
            XCTAssertEqual(blocked.verdict, .moving(80))
        } catch { XCTFail("\(error)") }
        XCTAssertFalse(stream.requests.contains("14FFFFFF"))
        XCTAssertEqual(stream.unread, "", "the stray answer was taken off the line")
        // Back in step with a harmless adapter command; a bare CR would repeat the last command.
        XCTAssertTrue(stream.sent.contains("ATRV"))
        XCTAssertFalse(stream.sent.contains("<bare CR>"))
    }

    /// The line is one answer behind: the answer read after `01 0D` is the one to `01 0C`. It is not a
    /// speed. Nor is a refusal of another service, a speed from the UDS dialect, or silence.
    @MainActor
    func testOnlyAnAnswerToTheSpeedRequestIsASpeed() async throws {
        for stale in ["7E8 04 41 0C 00 00", "7E8 03 7F 22 31", "7E8 04 62 F4 0D 00", "7E8 02 41 0D", "NO DATA", "7E8 03 7F 01 12"] {
            let stream = ScriptedStream()
            stream.script["010D"] = ok(stale)
            stream.script["04"] = ok("7E8 01 44")
            do { _ = try await adapter(stream).clearModuleFaults(request: "713", reply: "77D", pro: true, confirmed: true); XCTFail("\(stale): cleared") } catch let blocked as Elm327Adapter.NotStationary {
                XCTAssertEqual(blocked.verdict, .unknown, stale)
            } catch { XCTFail("\(stale): \(error)") }
            XCTAssertEqual(stream.requests, ["010D"], stale)
        }
        // One ECU says zero and another says 12 km/h: moving.
        let stream = ScriptedStream()
        stream.script["010D"] = ok("7E8 03 41 0D 00", "7E9 03 41 0D 0C")
        do { _ = try await adapter(stream).clearModuleFaults(request: "713", reply: "77D", pro: true, confirmed: true); XCTFail("cleared") } catch {}
        XCTAssertEqual(stream.requests, ["010D"])
    }

    /// Mode 04 is the one write without Pro mode, and the one that does not depend on the speed.
    @MainActor
    func testModeFourGoesOutAtAnySpeed() async throws {
        let stream = ScriptedStream()
        stream.script["010D"] = ok("7E8 03 41 0D 5A")
        stream.script["04"] = ok("7E8 01 44")
        _ = try await adapter(stream).clearEmissionCodes(confirmed: true)
        XCTAssertEqual(stream.requests, ["04"])
        XCTAssertEqual(header(before: "04", in: stream.sent), "ATSH7DF")
    }

    /// A frame that does not answer the request is dropped, and the adapter is brought back in step at
    /// once instead of staying one answer behind: the read is asked once more after that, and no more.
    @MainActor
    func testAFrameForAnotherRequestIsDiscardedAndTheLineResynchronised() async throws {
        let stream = ScriptedStream()
        stream.script["22F190"] = ok("7E8 04 62 F1 87 31")
        stream.script["22F187"] = ok("7E8 04 62 F1 87 32")
        let a = adapter(stream)
        do { _ = try await a.exchange([0x22, 0xF1, 0x90]); XCTFail("another identifier's answer was accepted") } catch {}
        XCTAssertEqual(stream.requests, ["22F190", "22F190"], "asked once more, not a third time")
        let first = try XCTUnwrap(stream.sent.firstIndex(of: "22F190"))
        XCTAssertEqual(stream.sent[first + 1], "ATRV", "resynchronised before it is asked again")
        let answer = try await a.exchange([0x22, 0xF1, 0x87])
        XCTAssertEqual(answer.map(\.payload), [[0x62, 0xF1, 0x87, 0x32]])
        let resync = try XCTUnwrap(stream.sent.lastIndex(of: "ATRV"))
        XCTAssertLessThan(resync, try XCTUnwrap(stream.sent.firstIndex(of: "22F187")))
    }

    func testWhatAnswersWhat() {
        XCTAssertTrue(ElmReply.answers([0x41, 0x0D, 0x00], to: [0x01, 0x0D]))
        XCTAssertFalse(ElmReply.answers([0x41, 0x0C, 0x00, 0x00], to: [0x01, 0x0D]))
        XCTAssertTrue(ElmReply.answers([0x41, 0x0C, 0x00, 0x00, 0x0D, 0x00], to: [0x01, 0x0D, 0x0C]), "several PIDs, any order")
        XCTAssertTrue(ElmReply.answers([0x7F, 0x01, 0x12], to: [0x01, 0x0D]))
        XCTAssertFalse(ElmReply.answers([0x7F, 0x22, 0x31], to: [0x01, 0x0D]))
        XCTAssertFalse(ElmReply.answers([0x7F, 0x01], to: [0x01, 0x0D]))
        XCTAssertTrue(ElmReply.answers([0x62, 0xF1, 0x90, 0x41], to: [0x22, 0xF1, 0x90]))
        XCTAssertFalse(ElmReply.answers([0x62, 0xF1, 0x91, 0x41], to: [0x22, 0xF1, 0x90]))
        XCTAssertFalse(ElmReply.answers([0x62, 0xF1], to: [0x22, 0xF1, 0x90]))
        XCTAssertTrue(ElmReply.answers([0x6E, 0x06, 0x00], to: [0x2E, 0x06, 0x00, 0xBB]))
        XCTAssertFalse(ElmReply.answers([0x6E, 0x06, 0x01], to: [0x2E, 0x06, 0x00, 0xBB]))
        XCTAssertTrue(ElmReply.answers([0x50, 0x03, 0x00, 0x32], to: [0x10, 0x03]))
        XCTAssertFalse(ElmReply.answers([0x50, 0x01], to: [0x10, 0x03]))
        XCTAssertTrue(ElmReply.answers([0x54], to: [0x14, 0xFF, 0xFF, 0xFF]))
        XCTAssertTrue(ElmReply.answers([0x44], to: [0x04]))
        XCTAssertTrue(ElmReply.answers([0x43, 0x01, 0x01, 0x33], to: [0x03]))
        XCTAssertTrue(ElmReply.answers([0x59, 0x02, 0xFF], to: [0x19, 0x02, 0x2D]))
        XCTAssertFalse(ElmReply.answers([], to: [0x01, 0x0D]))
        XCTAssertFalse(ElmReply.answers([0x41], to: []))
        XCTAssertFalse(ElmReply.answers([0x00], to: [0xC0]), "no overflow on a service byte above BF")
        XCTAssertFalse(ElmReply.answers([0x3F], to: [0xFF]))
    }

    // MARK: - After a timeout

    /// The adapter is late. It gets a harmless adapter command — never a bare carriage return, which an
    /// idle ELM327 takes as "repeat the last command" — and the request is not sent again.
    @MainActor
    func testATimeoutNeverMakesTheAdapterRepeatAWrite() async {
        let stream = ScriptedStream()
        writeScript(stream, readback: "77D 04 62 06 00 AA")
        stream.script["2E0600BB"] = [.late(partial: "", rest: "77D 03 6E 06 00\r\r>")]
        do {
            _ = try await write(adapter(stream))
            XCTFail("expected an unknown outcome")
        } catch let refusal as CodingWrite.Refusal {
            XCTAssertEqual(refusal, .outcomeUnknown(readback: [0xAA]), "a write nobody answered is unknown, not refused")
        } catch { XCTFail("\(error)") }
        XCTAssertFalse(stream.sent.contains("<bare CR>"), "\(stream.sent)")
        XCTAssertEqual(stream.requests.filter { $0 == "2E0600BB" }.count, 1)
        let written = stream.sent.firstIndex(of: "2E0600BB") ?? 0
        XCTAssertEqual(stream.sent[written + 1], "ATRV", "the first thing after the lost write is the resynchronisation")
        XCTAssertEqual(stream.requests.last, "1001", "and the session is closed")
    }

    /// An adapter that answers `STOPPED` (it was busy) is asked again until its answer is its answer.
    @MainActor
    func testResyncWaitsForItsOwnAnswer() async throws {
        let stream = ScriptedStream()
        stream.script["22F190"] = [.late(partial: "", rest: ""), .text("7E8 04 62 F1 90 31\r\r>")]
        stream.script["ATRV"] = [.text("STOPPED\r\r>"), .text("?\r\r>"), .text("12.4V\r\r>")]
        let a = adapter(stream)
        do { _ = try await a.exchange([0x22, 0xF1, 0x90]); XCTFail("expected the timeout") } catch TransportError.timeout {} catch { XCTFail("\(error)") }
        XCTAssertEqual(stream.sent.filter { $0 == "ATRV" }.count, 3)
        XCTAssertEqual(stream.requests, ["22F190"])
    }

    /// The adapter never comes back: that is the link, and the error says so instead of "timeout".
    @MainActor
    func testADeadAdapterDuringTheProtocolSearchIsNamed() async {
        let stream = ScriptedStream()
        stream.script["0100"] = [.late(partial: "", rest: "")]
        stream.script["ATRV"] = [.late(partial: "", rest: "")]
        do { try await adapter(stream).detectVehicle(); XCTFail("expected a failure") } catch TransportError.failed(let message) {
            XCTAssertTrue(message.contains("stopped answering"), message)
        } catch { XCTFail("\(error)") }
        XCTAssertEqual(stream.requests, ["0100"], "the search does not go on through a dead adapter")
    }

    // MARK: - C. Response pending

    /// Only `7F <this service> 78` extends the wait. A pending frame for another request does not.
    @MainActor
    func testPendingForAnotherServiceDoesNotExtendTheWait() async {
        let stream = ScriptedStream()
        stream.script["22F190"] = [.late(partial: "7E8 03 7F 19 78\r", rest: "7E8 04 62 F1 90 31\r\r>")]
        do { _ = try await adapter(stream).exchange([0x22, 0xF1, 0x90]); XCTFail("expected the timeout") } catch TransportError.timeout {} catch { XCTFail("\(error)") }
        XCTAssertEqual(stream.requests, ["22F190"])
        XCTAssertEqual(ElmReply.pendingCount("7E8 03 7F 22 78\r7E8 03 7F 19 78\r", service: 0x22), 1)
        var bmw = ElmReply.Settings()
        bmw.extRx = 0xF1
        XCTAssertEqual(ElmReply.pendingCount("612 F1 03 7F 22 78\r", settings: bmw, service: 0x22), 1)
    }

    /// What arrived without a prompt before the line was brought back in step is kept as traffic: a
    /// 30 s pending wait on a BMW DME left a hole in a recorded session (2026-12-20).
    @MainActor
    func testWhatArrivedWithoutAPromptIsKeptAsTraffic() async throws {
        let stream = ScriptedStream()
        stream.script["22F190"] = [.late(partial: "7E8 03 7F 19 78\r", rest: "7E8 04 62 F1 90 31\r\r>")]
        let log = TrafficLog()
        _ = TestData.package
        do { _ = try await Elm327Adapter(stream: stream, log: log).exchange([0x22, 0xF1, 0x90]) } catch {}
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(log.archived.contains { $0.direction == .rx && $0.text.contains("7F 19 78") },
                      log.archived.map { "\($0.direction) \($0.text)" }.joined(separator: "\n"))
        XCTAssertEqual(Elm327Adapter.unpromptedText("\r\n \u{0}"), "")
        XCTAssertEqual(Elm327Adapter.unpromptedText("7E8 03 7F 01 78\r7E8 03 7F 01 78\r"), "7E8 03 7F 01 78 7E8 03 7F 01 78")
    }

    /// After `7F 2E 78`, what counts is the module's final answer to the write. A positive answer from
    /// another ECU, or a refusal of another service, settles nothing: the value read back does.
    @MainActor
    func testOnlyTheModulesAnswerToTheWriteSettlesIt() async {
        for other in ["7E8 03 6E 06 00", "77D 03 7F 22 31", "77D 03 6E 06 01", "77D 04 62 06 00 AA"] {
            let stream = ScriptedStream()
            writeScript(stream, write: "77D 03 7F 2E 78\r" + other, readback: "77D 04 62 06 00 AA")
            do {
                _ = try await write(adapter(stream))
                XCTFail("\(other): expected an unknown outcome")
            } catch let refusal as CodingWrite.Refusal {
                XCTAssertEqual(refusal, .outcomeUnknown(readback: [0xAA]), other)
            } catch { XCTFail("\(other): \(error)") }
            XCTAssertEqual(stream.requests.filter { $0 == "2E0600BB" }.count, 1, other)
        }
    }

    /// A module clear whose final answer never came is "unknown", not "not cleared".
    @MainActor
    func testAClearWithoutAFinalAnswerIsUnknown() async throws {
        for (answer, expected): (String, Elm327Adapter.ClearOutcome) in [
            ("77D 03 7F 14 78", .unknown), ("NO DATA", .unknown), ("7E8 01 54", .unknown), ("77D 03 7F 19 31", .unknown),
            ("77D 03 7F 14 78\r77D 01 54", .cleared), ("77D 03 7F 14 22", .refused(0x22)),
        ] {
            let stream = ScriptedStream()
            stream.script["010D"] = ok("7E8 03 41 0D 00")
            stream.script["1003"] = ok("77D 02 50 03")
            stream.script["14FFFFFF"] = ok(answer)
            let outcome = try await adapter(stream).clearModuleFaults(request: "713", reply: "77D", pro: true, confirmed: true)
            XCTAssertEqual(outcome, expected, answer)
            XCTAssertEqual(stream.requests, ["010D", "1003", "14FFFFFF", "1001"], answer)
            XCTAssertEqual(header(before: "14FFFFFF", in: stream.sent), "ATSH713")
        }
        // Moving, or no speed: nothing is sent to the module at all.
        for speed in ["7E8 03 41 0D 05", "NO DATA"] {
            let stream = ScriptedStream()
            stream.script["010D"] = ok(speed)
            do { _ = try await adapter(stream).clearModuleFaults(request: "713", reply: "77D", pro: true, confirmed: true); XCTFail("cleared") } catch {}
            XCTAssertEqual(stream.requests, ["010D"], speed)
        }
    }

    /// A write to a moving car, or one that does not give its speed, stops at the adapter.
    @MainActor
    func testAWriteNeedsAStandingVehicleAtTheAdapter() async {
        for speed in ["7E8 03 41 0D 01", "NO DATA", "7E8 03 41 0C 00"] {
            let stream = ScriptedStream()
            writeScript(stream)
            stream.script["010D"] = ok(speed)
            do { _ = try await write(adapter(stream)); XCTFail("written") } catch is Elm327Adapter.NotStationary {} catch { XCTFail("\(error)") }
            XCTAssertEqual(stream.requests, ["010D"], speed)
        }
    }

    /// While driving an infotainment write goes out; brakes, an unknown make and an unknown speed do not.
    @MainActor
    func testWhileDrivingOnlyListedUnitsAreWritten() async throws {
        for (request, family, speed, sent): (String, ScanFamily?, String, Bool) in [
            ("773", .vag, "7E8 03 41 0D 5A", true), ("713", .vag, "7E8 03 41 0D 5A", false),
            ("773", nil, "7E8 03 41 0D 5A", false), ("773", .vag, "NO DATA", false),
        ] {
            let reply = request == "773" ? "7DD" : "77D"
            let stream = ScriptedStream()
            stream.script["010D"] = ok(speed)
            stream.script["1003"] = ok("\(reply) 02 50 03")
            stream.script["14FFFFFF"] = ok("\(reply) 01 54")
            let outcome = try? await adapter(stream).clearModuleFaults(request: request, reply: reply, family: family, pro: true, confirmed: true)
            XCTAssertEqual(outcome, sent ? .cleared : nil, "\(request) \(speed)")
            XCTAssertEqual(stream.requests, sent ? ["010D", "1003", "14FFFFFF", "1001"] : ["010D"], "\(request) \(speed)")
        }
    }

    // MARK: - D. Brand rows that need the extended session

    private func brandPlan() -> BrandRead.ECUPlan {
        var plan = BrandRead.ECUPlan(ecu: "e", tx: "7E0", rx: "7E8")
        plan.steps = [.init(parameter: "a", request: [0x22, 0xF1, 0x90])]
        plan.extendedSteps = [.init(parameter: "x", request: [0x22, 0xF1, 0x91]), .init(parameter: "y", request: [0x22, 0xF1, 0x92])]
        return plan
    }

    /// `10 03` follows a `01 0D` asked just before it, on the broadcast address; the session request then
    /// goes to the module.
    @MainActor
    func testTheExtendedSessionFollowsASpeedCheck() async throws {
        let stream = ScriptedStream()
        stream.script["22F190"] = ok("7E8 04 62 F1 90 31")
        stream.script["010D"] = ok("7E8 03 41 0D 00")
        stream.script["1003"] = ok("7E8 02 50 03")
        stream.script["22F191"] = ok("7E8 04 62 F1 91 32")
        let answers = try await adapter(stream).readBrand(brandPlan())
        XCTAssertEqual(stream.requests, ["22F190", "010D", "1003", "22F191", "22F192", "1001"])
        XCTAssertNil(answers.sessionBlocked)
        XCTAssertEqual(answers.answers["x"], [0x62, 0xF1, 0x91, 0x32])
        XCTAssertEqual(header(before: "010D", in: stream.sent), "ATSH7DF")
        XCTAssertEqual(header(before: "1003", in: stream.sent), "ATSH7E0")
        XCTAssertEqual(stream.sent.last { $0.hasPrefix("ATSH") }, "ATSH7DF", "and the adapter is left on the broadcast address")
    }

    /// Moving, or a speed that is not known: no session request, and the rows say why.
    @MainActor
    func testNoExtendedSessionWhileMovingOrWithoutASpeed() async throws {
        for (speed, verdict): (String, Stationary.Verdict) in [
            ("7E8 03 41 0D 28", .moving(40)), ("NO DATA", .unknown), ("7E8 04 41 0C 00 00", .unknown), ("7E8 03 7F 01 11", .unknown),
        ] {
            let stream = ScriptedStream()
            stream.script["22F190"] = ok("7E8 04 62 F1 90 31")
            stream.script["010D"] = ok(speed)
            stream.script["1003"] = ok("7E8 02 50 03")
            let answers = try await adapter(stream).readBrand(brandPlan())
            XCTAssertEqual(stream.requests, ["22F190", "010D"], speed)
            XCTAssertEqual(answers.sessionBlocked, verdict, speed)
            XCTAssertFalse(answers.sessionRefused)
            XCTAssertNil(answers.answers["x"] ?? nil)
            XCTAssertEqual(answers.answers["a"], [0x62, 0xF1, 0x90, 0x31], "the default-session rows are still read")
        }
    }

    /// The speed is asked again while the rows are read. When the car starts to move the session is closed
    /// and the remaining rows are not asked.
    @MainActor
    func testTheSpeedIsCheckedAgainDuringTheExtendedRows() async throws {
        let stream = ScriptedStream()
        stream.script["22F190"] = ok("7E8 04 62 F1 90 31")
        stream.script["010D"] = [.text("7E8 03 41 0D 00\r\r>"), .text("7E8 03 41 0D 00\r\r>"), .text("7E8 03 41 0D 09\r\r>")]
        stream.script["1003"] = ok("7E8 02 50 03")
        stream.script["22F191"] = ok("7E8 04 62 F1 91 32")
        stream.script["22F192"] = ok("7E8 04 62 F1 92 33")
        let answers = try await adapter(stream).readBrand(brandPlan(), recheckEvery: 0)
        XCTAssertEqual(stream.requests, ["22F190", "010D", "1003", "010D", "22F191", "010D", "1001"])
        XCTAssertEqual(answers.sessionBlocked, .moving(9))
        XCTAssertEqual(answers.answers["x"], [0x62, 0xF1, 0x91, 0x32])
        XCTAssertNil(answers.answers["y"] ?? nil)
        // 10 01 goes to the module, not to everybody.
        let closing = try XCTUnwrap(stream.sent.lastIndex(of: "1001"))
        XCTAssertEqual(stream.sent[..<closing].last { $0.hasPrefix("ATSH") }, "ATSH7E0")
    }

    /// Without Pro mode no session request goes to the airbag control unit: its extended rows are left
    /// out with that reason. The package's own files are held to it.
    func testNoSessionRequestToTheAirbagUnitWithoutProMode() throws {
        let file = #"""
        {"schema":1,"kind":"brand_module","brand":"test","status":"community","makes":[],"wmi":[],
         "ecus":[{"key":"srs_784","name":"Airbag control unit","tx":"784","rx":"78C","bus":"obd_can"},
                 {"key":"gateway","name":"Gateway","name_tr":"Hava Yastığı","tx":"710","rx":"77A","bus":"obd_can"},
                 {"key":"vacuum_pump","name":"Brake vacuum pump (crossroads)","tx":"7E0","rx":"7E8","bus":"obd_can"}],
         "parameters":[
          {"key":"plain","name":"p","ecu":"srs_784","service":"22","request":"22F190","fields":[]},
          {"key":"deep","name":"d","ecu":"srs_784","service":"22","request":"22F191","session":"extended","fields":[]},
          {"key":"tr","name":"t","ecu":"gateway","service":"22","request":"22F191","session":"extended","fields":[]},
          {"key":"other","name":"o","ecu":"vacuum_pump","service":"22","request":"22F191","session":"extended","fields":[]}
         ]}
        """#
        let module = BrandModule(path: "brands/test/srs.json", file: try JSONDecoder().decode(BrandFile.self, from: Data(file.utf8)))
        let plan = BrandRead.plan(module, headerLen: 3, extendedSessionPermitted: true)
        XCTAssertEqual(plan.skipped["deep"], .restraintECU)
        XCTAssertEqual(plan.skipped["tr"], .restraintECU)
        XCTAssertNil(plan.skipped["plain"])
        XCTAssertNil(plan.skipped["other"], "'crossroads' and 'vacuum' are not the airbag")
        XCTAssertEqual(plan.ecus.first { $0.ecu == "srs_784" }?.extendedSteps.count, 0)
        XCTAssertEqual(plan.ecus.first { $0.ecu == "srs_784" }?.steps.count, 1)
        let pro = BrandRead.plan(module, headerLen: 3, extendedSessionPermitted: true, pro: true)
        XCTAssertEqual(pro.ecus.first { $0.ecu == "srs_784" }?.extendedSteps.count, 1)

        var restraintUnits = 0
        for module in TestData.brandModules {
            let restraint = Set(module.ecus.filter(BrandRead.isRestraint).map(\.key))
            restraintUnits += restraint.count
            for headerLen in [3, 8] {
                let plan = BrandRead.plan(module, headerLen: headerLen, extendedSessionPermitted: true)
                for ecu in plan.ecus where restraint.contains(ecu.ecu) {
                    XCTAssertTrue(ecu.extendedSteps.isEmpty, "\(module.id) \(ecu.ecu)")
                }
            }
        }
        XCTAssertGreaterThan(restraintUnits, 0, "the package names airbag units; the rule is not vacuous")
    }

    // MARK: - F. ISO-TP

    func testFirstFrameLengths() {
        // FF_DL 0 (a 32-bit length follows), and lengths that fit a single frame: not accepted.
        for bad in ["7E8 10 00 62 F1 90 41 42 43", "7E8 10 06 62 F1 90 41 42 43", "7E8 10 07 62 F1 90 41 42 43", "7E8 10"] {
            let parsed = ElmReply.parse(bad + "\r7E8 21 44 45 46 47 48 49 4A\r\r>")
            XCTAssertEqual(parsed.messages, [], bad)
            XCTAssertTrue(parsed.partial, bad)
        }
        let eight = ElmReply.parse("7E8 10 08 62 F1 90 41 42 43\r7E8 21 44 45 AA AA AA AA AA\r\r>")
        XCTAssertEqual(eight.messages.map(\.payload), [[0x62, 0xF1, 0x90, 0x41, 0x42, 0x43, 0x44, 0x45]])
        // With extended addressing a single frame carries six bytes, so seven is a real first frame:
        // one stored fault from a BMW module is exactly that.
        var bmw = ElmReply.Settings()
        bmw.extRx = 0xF1
        let seven = ElmReply.parse("612 F1 10 07 59 02 FF 12 34\r612 F1 21 56 2F AA AA AA AA\r\r>", settings: bmw)
        XCTAssertEqual(seven.messages.map(\.payload), [[0x59, 0x02, 0xFF, 0x12, 0x34, 0x56, 0x2F]])
        XCTAssertEqual(ElmReply.parse("612 F1 10 06 59 02 FF 12 34\r612 F1 21 56 AA AA AA AA AA\r\r>", settings: bmw).messages, [])
    }

    func testSequenceGapsAndRepeatsCostOnlyThatAnswer() {
        let gap = ElmReply.parse("7E8 10 14 49 02 01 57 56 57\r7E8 22 5A 5A 5A 31 4B 5A 41\r7E8 23 4D 30 36 30 31 37 33\r7E9 03 41 0D 00\r\r>")
        XCTAssertEqual(gap.messages.map(\.source), ["7E9"])
        XCTAssertTrue(gap.partial)
        let twice = ElmReply.parse("7E8 10 14 49 02 01 57 56 57\r7E8 21 5A 5A 5A 31 4B 5A 41\r7E8 21 5A 5A 5A 31 4B 5A 41\r7E8 22 4D 30 36 30 31 37 33\r\r>")
        XCTAssertEqual(twice.messages, [])
        let orphan = ElmReply.parse("7E8 21 5A 5A 5A 31 4B 5A 41\r\r>")
        XCTAssertEqual(orphan.messages, [])
    }

    /// Ten thousand lines of "response pending", and a first frame that announces more than ever comes:
    /// parsed in linear time and without trapping.
    func testALongAnswerIsParsedInLinearTime() {
        let pending = String(repeating: "7E8 03 7F 22 78\r", count: 10_000) + "7E8 04 62 F1 90 31\r\r>"
        let started = Date()
        let parsed = ElmReply.parse(pending)
        XCTAssertEqual(parsed.messages.map(\.payload), [[0x62, 0xF1, 0x90, 0x31]])
        XCTAssertEqual(ElmReply.pendingCount(pending, service: 0x22), 10_000)
        let alternating = (0..<5_000).map { "7E\($0 % 8) 03 7F 22 78\r" }.joined() + "\r>"
        XCTAssertEqual(ElmReply.parse(alternating).messages.count, 8, "one last pending frame per sender")
        var frames = "7E8 1F FF 62 F1 90 41 42 43\r"
        for n in 1...4_000 { frames += "7E8 2\(String(n % 16, radix: 16)) 01 02 03 04 05 06 07\r" }
        XCTAssertEqual(ElmReply.parse(frames + "\r>").messages.first?.payload.count, 4095)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5.0)
    }

    // MARK: - G. Adapter commands built from data

    func testIdsAreNothingButIds() {
        for good in ["7E0", "000", "7FF", "6F1:12", "7e0", "6f1:f1"] { XCTAssertTrue(Elm327Adapter.idFits(good, headerLen: 3), good) }
        for good in ["18DA10F1", "1FFFFFFF", "18db33f1"] { XCTAssertTrue(Elm327Adapter.idFits(good, headerLen: 8), good) }
        for bad in ["", "7E", "7E00", "800", "FFF", "7E0\r", "7E0 ", " 7E0", "7E0\rATMA", "6F1:12\rATZ", "6F1:1", "6F1:123", "6F1:12:34",
                    "6F1:", ":12", "7E0:", "7G0", "７E0", "+E0", "-10", "0x7", "7E0\n", "7.0"] {
            XCTAssertFalse(Elm327Adapter.idFits(bad, headerLen: 3), bad.debugDescription)
        }
        for bad in ["", "18DA10F", "18DA10F1F", "20000000", "FFFFFFFF", "18DA10F1:12", "18DA10F1\r", "18DA 0F1", "+8DA10F1"] {
            XCTAssertFalse(Elm327Adapter.idFits(bad, headerLen: 8), bad.debugDescription)
        }
        for good in ["ATZ", "ATSH7DF", "ATFCSD300000", "STI", "ATCRA18DAF110"] { XCTAssertTrue(Elm327Adapter.isPlainCommand(good), good) }
        for bad in ["", "ATSH7E0\rATMA", "AT SH", "ATSH7E0;", "ATSH\u{0}", "ATSHÉ", String(repeating: "A", count: 25)] {
            XCTAssertFalse(Elm327Adapter.isPlainCommand(bad), bad.debugDescription)
        }
    }

    /// An id that carries a second command reaches no entry point's wire.
    @MainActor
    func testAnIdCannotCarryAnAdapterCommand() async {
        let stream = ScriptedStream()
        let a = adapter(stream)
        for (tx, rx) in [("713\rATMA", "77D"), ("713", "77D\rATPP2ASV00"), ("6F1:12\rATZ", "612:F1"), ("6F1:12", "612:F1\rATZ"), ("FFF", "77D"), ("713 ", "77D")] {
            do { _ = try await a.scanModule(request: tx, reply: rx, reads: [[0x22, 0xF1, 0x90]]); XCTFail("scan \(tx.debugDescription)") } catch {}
            do { _ = try await a.exchangeTargeted([0x22, 0xF1, 0x90], to: tx, from: rx); XCTFail("targeted \(tx.debugDescription)") } catch {}
            do { _ = try await a.clearModuleFaults(request: tx, reply: rx, pro: true, confirmed: true); XCTFail("clear \(tx.debugDescription)") } catch {}
            do {
                _ = try await a.writeDID(request: tx, reply: rx, did: 0x0600, value: [1], expectOld: nil, loginCode: nil,
                                         pro: true, confirmed: true, onBackup: { _ in })
                XCTFail("write \(tx.debugDescription)")
            } catch {}
            do { _ = try await a.readBrand(BrandRead.ECUPlan(ecu: "e", tx: tx, rx: rx, steps: [.init(parameter: "p", request: [0x22, 0xF1, 0x90])])); XCTFail("brand \(tx.debugDescription)") } catch {}
        }
        do { _ = try await a.sweepExtended(txID: "6F1\rATMA", addresses: [0x12], probe: [0x22, 0xF1, 0x90]); XCTFail("sweep") } catch {}
        XCTAssertEqual(stream.sent, [], "nothing at all was written")
    }

    // MARK: - Requests longer than one CAN frame (AUD-11) and the write session (AUD-26)

    /// An adapter that answers `STI` with its STN name, or `?` like an ELM327 clone.
    @MainActor
    private func opened(stn: Bool) async throws -> (ScriptedStream, Elm327Adapter) {
        let stream = ScriptedStream()
        stream.script["ATZ"] = ok("ELM327 v1.5")
        stream.script["STI"] = ok(stn ? "STN2120 v5.6.19" : "?")
        let a = adapter(stream)
        try await a.openAdapter()
        return (stream, a)
    }

    /// On a plain ELM327 a coding write longer than one frame is refused before anything reaches the
    /// vehicle: no speed check, no session, no backup read, no write.
    @MainActor
    func testALongWriteIsRefusedOnAnAdapterThatCannotSegment() async throws {
        let (stream, a) = try await opened(stn: false)
        let segments = await a.segmentsLongRequests
        XCTAssertFalse(segments)
        writeScript(stream)
        let value: [UInt8] = [0x01, 0x02, 0x03, 0x04, 0x05]  // 2E 06 00 + 5 = 8 bytes
        stream.script["220600"] = ok("77D 08 62 06 00 00 00 00 00 00")
        do {
            _ = try await a.writeDID(request: "713", reply: "77D", did: 0x0600, value: value, expectOld: nil,
                                     loginCode: nil, pro: true, confirmed: true, onBackup: { _ in })
            XCTFail("an 8-byte write went ahead on an ELM327")
        } catch {
            guard case TransportError.failed = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(stream.requests, [], "nothing reached the vehicle")
        // A read of the same length is refused by the same rule, at the one send path.
        do {
            _ = try await a.exchangeTargeted([0x22, 0xF1, 0x90, 0xF1, 0x91, 0xF1, 0x92, 0xF1], to: "713", from: "77D")
            XCTFail("an 8-byte request left an ELM327")
        } catch {}
        XCTAssertEqual(stream.requests, [])
        // Seven bytes fit one frame, and a short write still goes through as before.
        let seven = await a.fitsOneRequest(7, extended: false)
        let sevenExtended = await a.fitsOneRequest(7, extended: true)
        XCTAssertTrue(seven)
        XCTAssertFalse(sevenExtended, "extended addressing leaves 6")
        XCTAssertEqual(Elm327Adapter.singleFrameLimit(extended: false), 7)
        writeScript(stream)
        let short = try await write(a)
        XCTAssertTrue(short.verified)
        XCTAssertEqual(stream.requests.filter { $0 == "2E0600BB" }.count, 1)
    }

    /// An STN chip splits a long request itself: the same write goes out whole.
    @MainActor
    func testALongWriteLeavesThroughAnSTNChip() async throws {
        let (stream, a) = try await opened(stn: true)
        let segments = await a.segmentsLongRequests
        XCTAssertTrue(segments)
        stream.script["010D"] = ok("7E8 03 41 0D 00")
        stream.script["1003"] = ok("77D 02 50 03")
        stream.script["220600"] = [.text("77D 07 62 06 00 00 00 00 00\r\r>"), .text("77D 07 62 06 00 01 02 03 04 05\r\r>")]
        stream.script["2E06000102030405"] = ok("77D 03 6E 06 00")
        stream.script["220600"] = [.text("77D 08 62 06 00 00 00 00 00 00\r\r>"), .text("77D 08 62 06 00 01 02 03 04 05\r\r>")]
        let result = try await a.writeDID(request: "713", reply: "77D", did: 0x0600, value: [1, 2, 3, 4, 5],
                                          expectOld: nil, loginCode: nil, pro: true, confirmed: true, onBackup: { _ in })
        XCTAssertTrue(result.verified)
        XCTAssertEqual(stream.requests.filter { $0 == "2E06000102030405" }.count, 1)
        // On the wire: segmentation switched on immediately before the long request and off after it;
        // the short requests around it go out with it off.
        let sent = stream.sent
        let long = try XCTUnwrap(sent.firstIndex(of: "2E06000102030405"))
        XCTAssertEqual(sent[long - 1], "STCSEGT1")
        XCTAssertEqual(sent[long + 1], "STCSEGT0")
        XCTAssertEqual(sent.filter { $0 == "STCSEGT1" }.count, 1, "\(sent)")

        // A long functional (broadcast) request is refused even here: it must be one single frame.
        let before = stream.sent.count
        do {
            _ = try await a.exchange([0x22, 0xF1, 0x90, 0xF1, 0x91, 0xF1, 0x92, 0xF1])
            XCTFail("an 8-byte functional request left")
        } catch {}
        XCTAssertFalse(stream.sent[before...].contains { !$0.hasPrefix("AT") && !$0.hasPrefix("ST") }, "nothing reached the vehicle")
        XCTAssertFalse(stream.sent[before...].contains("STCSEGT1"))
    }

    /// The write is made in the extended session, 10 03, and the session request is that constant.
    @MainActor
    func testTheWriteSessionIsTheExtendedSession() async throws {
        XCTAssertEqual(CodingWrite.session, [0x10, 0x03])
        let stream = ScriptedStream()
        writeScript(stream)
        _ = try await write(adapter(stream))
        let sessions = stream.requests.filter { $0.hasPrefix("10") }
        XCTAssertEqual(sessions, ["1003", "1001"])
    }


    /// The BMW D-CAN sweep sets the flow-control header and data before switching user flow control on:
    /// an ELM327 refuses ATFCSM1 until both are set, and the sweep used to stop there after every connect.
    @MainActor
    func testTheBMWSweepSetsFlowControlDataBeforeModeOne() async throws {
        let stream = ScriptedStream()
        stream.script["22F190"] = ok("612 F1 03 7F 22 31")
        let a = adapter(stream)
        let found = try await a.sweepExtended(txID: "6F1", addresses: [0x12, 0x40], probe: [0x22, 0xF1, 0x90])
        XCTAssertNotNil(found[0x12])
        let sent = stream.sent
        let mode = try XCTUnwrap(sent.firstIndex(of: "ATFCSM1"), "\(sent)")
        XCTAssertNotNil(sent[..<mode].firstIndex(of: "ATFCSH6F1"))
        XCTAssertNotNil(sent[..<mode].firstIndex(of: "ATFCSD12300000"))
        XCTAssertEqual(sent.filter { $0 == "ATFCSM1" }.count, 1, "switched on once for the batch")
        XCTAssertLessThan(mode, try XCTUnwrap(sent.firstIndex(of: "22F190")))

        // The fake refuses the old order, as the ELM does.
        let bare = ScriptedStream()
        try await bare.write(Array("ATFCSM1\r".utf8))
        let refused = try await bare.readUntil(0x3E, timeout: 1)
        XCTAssertEqual(String(decoding: refused, as: UTF8.self), "?\r\r>")
    }

    /// On the wire: a read some ECU answered busy is sent again after 200 ms, up to five times, while the
    /// ECU that answered keeps its answer; a read nobody answers busy goes out once.
    @MainActor
    func testABusyECUGetsTheReadRepeated() async throws {
        let stream = ScriptedStream()
        stream.script["0100"] = [.text("7E8 03 7F 01 21\r7E9 06 41 00 80 00 00 01\r\r>"), .text("7E8 03 7F 01 21\r\r>"),
                                 .text("NO DATA\r\r>"), .text("7E8 06 41 00 BE 1F A8 13\r\r>")]
        let a = adapter(stream)
        let started = Date()
        let answers = try await a.exchange([0x01, 0x00])
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 3 * ResponsePending.busyWait)
        XCTAssertEqual(stream.requests, ["0100", "0100", "0100", "0100"])
        XCTAssertEqual(answers.map(\.source), ["7E8", "7E9"])
        XCTAssertEqual(answers.first?.payload, [0x41, 0x00, 0xBE, 0x1F, 0xA8, 0x13])

        let stuck = ScriptedStream()
        stuck.script["0100"] = ok("7E8 03 7F 01 21")
        _ = try? await adapter(stuck).exchange([0x01, 0x00])
        XCTAssertEqual(stuck.requests.count, 1 + ResponsePending.busyRepeats)

        let calm = ScriptedStream()
        calm.script["0100"] = ok("7E8 06 41 00 BE 1F A8 13")
        _ = try await adapter(calm).exchange([0x01, 0x00])
        XCTAssertEqual(calm.requests, ["0100"])
    }

    /// On the wire, extended addressing: a frame from a module's id without the tester's address byte is
    /// not taken as its answer, however its bytes would read (`612 03 7F 22 31` is not 612's refusal).
    @MainActor
    func testAFrameWithoutTheAddressByteIsNotAnAnswer() async throws {
        let stream = ScriptedStream()
        stream.script["22F190"] = [.text("612 03 7F 22 31\r\r>"), .text("640 F1 03 7F 22 31\r\r>")]
        let found = try await adapter(stream).sweepExtended(txID: "6F1", addresses: [0x12, 0x40], probe: [0x22, 0xF1, 0x90])
        XCTAssertNil(found[0x12])
        XCTAssertNotNil(found[0x40])
        var ext = ElmReply.Settings(); ext.extRx = 0xF1
        XCTAssertEqual(ElmReply.parse("612 03 7F 22 31\r\r>", settings: ext).messages, [])
    }
}
