import XCTest
@testable import OpenCar

/// The adapter's class and what follows from it: timeouts, the adapter's own wait around requests an ECU
/// answers with "response pending", and the protocol walk's escape hatch. All through the real
/// `Elm327Adapter` against a scripted adapter; what is checked is what went out on the wire.
final class AdapterProfileTests: XCTestCase {
    private var pack: DataPackage { TestData.package }

    @MainActor
    private func adapter(_ stream: ScriptedStream) -> Elm327Adapter {
        _ = TestData.package
        return Elm327Adapter(stream: stream, log: TrafficLog())
    }

    private func ok(_ lines: String...) -> [ScriptedStream.Reply] { [.text(lines.joined(separator: "\r") + "\r\r>")] }

    /// The timing commands and the requests, in the order they went out.
    private func timing(_ stream: ScriptedStream) -> [String] {
        stream.sent.filter { $0.hasPrefix("ATST") || $0.hasPrefix("ATAT") || (!$0.hasPrefix("AT") && !$0.hasPrefix("ST")) }
    }

    // MARK: - The class

    func testTheReleasedVersionsAndTheStatedTimeoutsComeFromThePackage() throws {
        let releases = AdapterProfile.releases(pack.elmCloneProbes)
        XCTAssertFalse(pack.elmCloneProbes.isEmpty, "elm327/adapters.json clone_probes did not load")
        XCTAssertEqual(releases, AdapterProfile.fallbackReleases, "the compiled copy has drifted from the package")
        XCTAssertFalse(releases.contains("1.5"))
        XCTAssertFalse(releases.contains("1.4a"))

        let stated = AdapterProfile.stated(pack.elmInitSequence)
        XCTAssertEqual(stated["ATZ"], 5)
        XCTAssertEqual(stated["ATE0"], 2)
        XCTAssertEqual(stated["0100"], 15)
        // Every step of the sequence states one; a text that does not yields none rather than a guess.
        XCTAssertEqual(stated.count, pack.elmInitSequence.count)
        XCTAssertNil(ElmInitStep(cmd: "X", why: "No number here.").timeout)
        XCTAssertNil(ElmInitStep(cmd: "X", why: "Timeout soon.").timeout)
        XCTAssertEqual(ElmInitStep(cmd: "X", why: "Reset. Timeout 2.5 s. More.").timeout, 2.5)
    }

    func testClasses() {
        XCTAssertEqual(AdapterProfile.version(inBanner: "ELM327 v1.5"), "1.5")
        XCTAssertEqual(AdapterProfile.version(inBanner: "ELM327 v1.4b"), "1.4b")
        XCTAssertEqual(AdapterProfile.version(inBanner: "elm327 V2.2"), "2.2")
        XCTAssertNil(AdapterProfile.version(inBanner: "OK"))
        XCTAssertNil(AdapterProfile.version(inBanner: nil))

        let genuine = AdapterProfile.classify(banner: "ELM327 v2.2", sti: "?", atat1: true, atst32: true, package: pack)
        XCTAssertEqual(genuine.chip, .elm327)
        XCTAssertEqual(genuine.tells, [])
        XCTAssertFalse(genuine.trustsNoData, "only an STN's NO DATA is its own measurement")
        XCTAssertFalse(genuine.segmentsLongRequests)

        let stn = AdapterProfile.classify(banner: "ELM327 v1.4b", sti: "STN2120 v5.6.19", atat1: true, atst32: true, package: pack)
        XCTAssertEqual(stn.chip, .stn)
        XCTAssertTrue(stn.trustsNoData)
        XCTAssertTrue(stn.segmentsLongRequests)

        let v15 = AdapterProfile.classify(banner: "ELM327 v1.5", sti: "?", atat1: true, atst32: true, package: pack)
        XCTAssertEqual(v15.chip, .clone)
        XCTAssertEqual(v15.tells, ["version 1.5 was never released"])
        XCTAssertTrue(v15.setTimeout)

        let arm = AdapterProfile.classify(banner: "ELM327 v2.1", sti: "?", atat1: false, atst32: false, package: pack)
        XCTAssertEqual(arm.chip, .clone, "a released version with the real chip's commands missing")
        XCTAssertEqual(arm.tells, ["ATAT1 is missing", "ATST32 is missing"])
        XCTAssertFalse(arm.setTimeout)
        XCTAssertFalse(arm.adaptiveTiming)
    }

    func testTimeoutsPerClass() {
        let genuine = AdapterProfile.classify(banner: "ELM327 v2.2", sti: "?", atat1: true, atst32: true, package: pack)
        let clone = AdapterProfile.classify(banner: "ELM327 v1.5", sti: "?", atat1: true, atst32: false, package: pack)
        let before = AdapterProfile.unprobed(package: pack)
        // From the package's start-up sequence; twice that on a clone and before the adapter is known.
        XCTAssertEqual(genuine.timeouts.command, 2)
        XCTAssertEqual(genuine.timeouts.reset, 5)
        XCTAssertEqual(genuine.timeouts.search, 15)
        XCTAssertEqual(clone.timeouts.command, 4)
        XCTAssertEqual(clone.timeouts.reset, 10)
        XCTAssertEqual(before.timeouts.reset, 10, "ATZ is sent before anything is known")
        XCTAssertEqual(before.chip, .unprobed)
        XCTAssertGreaterThan(clone.timeouts.linkMargin, genuine.timeouts.linkMargin)

        // The adapter's own wait: what was asked for when it takes ATST, its default when it does not.
        XCTAssertEqual(AdapterProfile.stHex(1.0), "FA")
        XCTAssertEqual(AdapterProfile.stHex(9), "FF")
        XCTAssertEqual(AdapterProfile.stHex(0.01), "19")
        XCTAssertEqual(genuine.adapterWait(st: "FA"), 1.0, accuracy: 0.001)
        XCTAssertEqual(clone.adapterWait(st: "FA"), 0.2, accuracy: 0.001)
        XCTAssertEqual(genuine.readTimeout(st: "FF"), 1.02 + genuine.timeouts.linkMargin, accuracy: 0.001)
        // The app never gives up before the adapter does.
        for profile in [genuine, clone, before] {
            for st in ["19", "32", "FA", "FF"] {
                XCTAssertGreaterThan(profile.readTimeout(st: st), profile.adapterWait(st: st) + 1.0)
            }
        }
    }

    /// `openAdapter` asks the two timing commands once and files the adapter under its class.
    @MainActor
    func testOpenAdapterWorksOutTheClass() async throws {
        let clone = ScriptedStream()
        clone.script["ATZ"] = ok("ELM327 v1.5")
        clone.script["STI"] = ok("?")
        clone.script["ATST32"] = ok("?")
        let a = adapter(clone)
        try await a.openAdapter()
        let profile = await a.profile
        XCTAssertEqual(profile.chip, .clone)
        XCTAssertFalse(profile.setTimeout)
        XCTAssertTrue(profile.adaptiveTiming)
        let identity = await a.currentIdentity()
        XCTAssertEqual(identity["adapter_class"], "clone")
        XCTAssertEqual(identity["adapter_tells"], "version 1.5 was never released; ATST32 is missing")
        XCTAssertEqual(clone.sent.filter { $0 == "ATAT1" || $0 == "ATST32" }, ["ATAT1", "ATST32"])
        XCTAssertEqual(clone.requests, [], "nothing reached the vehicle")

        let stn = ScriptedStream()
        stn.script["ATZ"] = ok("ELM327 v1.4b")
        stn.script["STI"] = ok("STN2120 v5.6.19")
        let b = adapter(stn)
        try await b.openAdapter()
        let stnProfile = await b.profile
        XCTAssertEqual(stnProfile.chip, .stn)
        XCTAssertEqual(stnProfile.timeouts.command, 2)
    }

    /// A clone that answers `?` to ATST is never sent one again: a module scan still runs (at the
    /// adapter's default wait) instead of failing on the setting, and nothing asks for the long timeout.
    @MainActor
    func testAnAdapterWithoutATSTIsNotAskedForIt() async throws {
        let stream = ScriptedStream()
        stream.script["ATZ"] = ok("ELM327 v1.5")
        stream.script["STI"] = ok("?")
        for st in ["ATST32", "ATSTFA", "ATSTFF"] { stream.script[st] = ok("?") }
        stream.script["22F190"] = ok("77D 03 7F 22 78")
        stream.script["010D"] = ok("7E8 03 41 0D 00")
        stream.script["1003"] = ok("77D 02 50 03")
        stream.script["14FFFFFF"] = ok("77D 01 54")
        let a = adapter(stream)
        try await a.openAdapter()
        let got = try await a.scanModule(request: "713", reply: "77D", reads: [[0x22, 0xF1, 0x90]], timeout: 1.0)
        XCTAssertEqual(got.first?.map(\.payload), [[0x7F, 0x22, 0x78]], "the pending frame is what there is")
        XCTAssertEqual(stream.requests, ["22F190"], "no second try: the adapter cannot be made to wait longer")
        let cleared = try await a.clearModuleFaults(request: "713", reply: "77D", pro: true, confirmed: true)
        XCTAssertEqual(cleared, .cleared)
        XCTAssertEqual(stream.sent.filter { $0.hasPrefix("ATST") }, ["ATST32"], "asked once, at start-up")
        XCTAssertFalse(stream.sent.contains("ATAT0"))
    }

    /// The same on an adapter nobody probed (a stream handed over open): the first `?` is remembered.
    @MainActor
    func testARefusedATSTIsRemembered() async throws {
        let stream = ScriptedStream()
        for st in ["ATSTFA", "ATSTFF", "ATST32"] { stream.script[st] = ok("?") }
        stream.script["22F190"] = ok("77D 05 62 F1 90 41 42")
        let a = adapter(stream)
        _ = try await a.scanModule(request: "713", reply: "77D", reads: [[0x22, 0xF1, 0x90]], timeout: 1.0)
        _ = try await a.scanModule(request: "713", reply: "77D", reads: [[0x22, 0xF1, 0x90]], timeout: 1.0)
        XCTAssertEqual(stream.sent.filter { $0.hasPrefix("ATST") }, ["ATSTFA"])
        let takes = await a.profile.setTimeout
        XCTAssertFalse(takes)
    }

    // MARK: - Response pending, then a final answer longer than one frame

    /// A read on the broadcast address (Mode 09, a CVN still being computed): the clone returns with
    /// only the pending frame. The read is asked once more with `ATSTFF` and adaptive timing off — the
    /// adapter then listens across the pending frame and sends the flow control for the three-frame
    /// answer itself — and its usual wait is put back afterwards.
    @MainActor
    func testAPendingMode09ReadIsCollectedWithTheLongTimeout() async throws {
        let stream = ScriptedStream()
        stream.script["0902"] = [
            .text("7E8 03 7F 09 78\r\r>"),
            .text("7E8 03 7F 09 78\r7E8 10 14 49 02 01 57 56 57\r7E8 21 5A 5A 5A 31 4B 5A 41\r7E8 22 57 31 32 33 34 35 36\r\r>"),
        ]
        let a = adapter(stream)
        let answer = try await a.exchange([0x09, 0x02])
        XCTAssertEqual(answer.count, 1)
        XCTAssertEqual(try OBD.vehicleInfoText(try XCTUnwrap(answer.first).payload, infoType: 0x02), "WVWZZZ1KZAW123456")
        XCTAssertEqual(timing(stream), ["0902", "ATSTFF", "ATAT0", "0902", "ATST32", "ATAT1"])
    }

    /// The same to one module (`22 F1 90`), where the scan had set its own wait: that one comes back.
    /// Another ECU's final answer from the first try is kept.
    @MainActor
    func testAPendingModuleReadKeepsTheScansOwnWaitAfterwards() async throws {
        let stream = ScriptedStream()
        stream.script["22F190"] = [
            .text("77D 03 7F 22 78\r\r>"),
            .text("77D 03 7F 22 78\r77D 10 14 62 F1 90 57 56 57\r77D 21 5A 5A 5A 31 4B 5A 41\r77D 22 57 31 32 33 34 35 36\r\r>"),
        ]
        stream.script["22F187"] = ok("77D 05 62 F1 87 31 32")
        let a = adapter(stream)
        let got = try await a.scanModule(request: "713", reply: "77D", reads: [[0x22, 0xF1, 0x90], [0x22, 0xF1, 0x87]], timeout: 1.0)
        XCTAssertEqual(got[0].first?.payload.count, 20)
        XCTAssertEqual(got[1].map(\.payload), [[0x62, 0xF1, 0x87, 0x31, 0x32]])
        XCTAssertEqual(timing(stream), ["ATSTFA", "22F190", "ATSTFF", "ATAT0", "22F190", "ATSTFA", "ATAT1", "22F187", "ATST32"])

        XCTAssertEqual(Elm327Adapter.settle(
            [EcuResponse(source: "7E8", payload: [0x62, 1, 2]), EcuResponse(source: "7E9", payload: [0x7F, 0x22, 0x78])],
            with: [EcuResponse(source: "7E9", payload: [0x62, 3, 4])]),
            [EcuResponse(source: "7E8", payload: [0x62, 1, 2]), EcuResponse(source: "7E9", payload: [0x62, 3, 4])])
        XCTAssertEqual(Elm327Adapter.settle([EcuResponse(source: "7E9", payload: [0x7F, 0x22, 0x78])], with: []),
                       [EcuResponse(source: "7E9", payload: [0x7F, 0x22, 0x78])])
    }

    /// Live data is not slowed down: a Mode 01 read never gets the long timeout, pending or not, and a
    /// UDS read that is simply answered is asked once with no timing command around it.
    @MainActor
    func testOrdinaryReadsGetNoLongTimeout() async throws {
        let stream = ScriptedStream()
        stream.script["010C"] = ok("7E8 03 7F 01 78")
        stream.script["22F40C"] = ok("7E8 05 62 F4 0C 1A F8")
        let a = adapter(stream)
        _ = try await a.exchange([0x01, 0x0C])
        _ = try await a.exchange([0x22, 0xF4, 0x0C])
        XCTAssertEqual(timing(stream), ["010C", "22F40C"])
        XCTAssertTrue(Elm327Adapter.mayPend([0x09, 0x06]))
        XCTAssertTrue(Elm327Adapter.mayPend([0x19, 0x02, 0xFF]))
        XCTAssertFalse(Elm327Adapter.mayPend([0x03]))
    }

    /// A write goes out with the long timeout already on, so the module's pending frames and its final
    /// answer arrive in one block; it is sent once, and the adapter's usual wait is back at the end.
    @MainActor
    func testAWriteGoesOutUnderTheLongTimeoutAndOnlyOnce() async throws {
        let stream = ScriptedStream()
        stream.script["010D"] = ok("7E8 03 41 0D 00")
        stream.script["1003"] = ok("77D 02 50 03")
        stream.script["220600"] = [.text("77D 04 62 06 00 AA\r\r>"), .text("77D 04 62 06 00 BB\r\r>")]
        stream.script["2E0600BB"] = ok("77D 03 7F 2E 78", "77D 03 7F 2E 78", "77D 03 6E 06 00")
        let a = adapter(stream)
        let result = try await a.writeDID(request: "713", reply: "77D", did: 0x0600, value: [0xBB], expectOld: [0xAA],
                                          loginCode: nil, pro: true, confirmed: true, onBackup: { _ in })
        XCTAssertTrue(result.verified)
        let order = timing(stream)
        let write = try XCTUnwrap(order.firstIndex(of: "2E0600BB"))
        XCTAssertEqual(Array(order[(write - 2)..<write]), ["ATSTFF", "ATAT0"], "\(order)")
        XCTAssertEqual(order.filter { $0 == "2E0600BB" }.count, 1)
        // The read-back after it runs at the scan's own wait again (1.5 s asked for: FF, with adaptive
        // timing back on), and the end is the default.
        XCTAssertEqual(Array(order[(write + 1)...]), ["ATSTFF", "ATAT1", "220600", "1001", "ATST32"], "\(order)")
    }

    /// A write whose answer is only "response pending" is still never sent again, long timeout or not.
    @MainActor
    func testAPendingOnlyWriteIsNotSentAgain() async throws {
        let stream = ScriptedStream()
        stream.script["010D"] = ok("7E8 03 41 0D 00")
        stream.script["1003"] = ok("77D 02 50 03")
        stream.script["14FFFFFF"] = ok("77D 03 7F 14 78")
        let a = adapter(stream)
        let outcome = try await a.clearModuleFaults(request: "713", reply: "77D", pro: true, confirmed: true)
        XCTAssertEqual(outcome, .unknown)
        XCTAssertEqual(stream.requests.filter { $0 == "14FFFFFF" }.count, 1)
        let order = timing(stream)
        let clear = try XCTUnwrap(order.firstIndex(of: "14FFFFFF"))
        XCTAssertEqual(Array(order[(clear - 2)..<clear]), ["ATSTFF", "ATAT0"], "\(order)")
        XCTAssertEqual(order.last, "ATST32")
        XCTAssertTrue(order.contains("ATAT1"))
    }

    /// Mode 04 on the broadcast address: the long timeout before it, the usual one straight after.
    @MainActor
    func testTheEmissionClearGetsTheLongTimeoutAndGivesItBack() async throws {
        let stream = ScriptedStream()
        stream.script["010D"] = ok("7E8 03 41 0D 00")
        stream.script["04"] = ok("7E8 03 7F 04 78", "7E8 01 44")
        let a = adapter(stream)
        let cleared = try await a.clearEmissionCodes(confirmed: true)
        XCTAssertEqual(cleared.map(\.payload), [[0x44]])
        XCTAssertEqual(timing(stream), ["010D", "ATSTFF", "ATAT0", "04", "ATST32", "ATAT1"])
    }

    /// K-line and J1850 have no such timing to set: nothing is sent around a clear there.
    @MainActor
    func testNoLongTimeoutOffCAN() async throws {
        let stream = ScriptedStream()
        stream.script["0100"] = [.text("SEARCHING...\rUNABLE TO CONNECT\r\r>"),
                                 .text("CAN ERROR\r\r>"), .text("CAN ERROR\r\r>"), .text("CAN ERROR\r\r>"), .text("CAN ERROR\r\r>"),
                                 .text("BUS INIT: OK\r48 6B 10 41 00 BE 1F B8 11 AA\r\r>")]
        stream.script["ATDPN"] = ok("0")
        stream.script["010D"] = ok("48 6B 10 41 0D 00 11")
        stream.script["04"] = ok("48 6B 10 44 0F")
        let a = adapter(stream)
        try await a.detectVehicle()
        _ = try await a.clearEmissionCodes(confirmed: true)
        XCTAssertFalse(stream.sent.contains("ATSTFF"))
        XCTAssertFalse(stream.sent.contains("ATAT0"))
    }

    // MARK: - A transient adapter error (AUD-35)

    /// `BUS BUSY` with nothing usable: a read is asked once more; a second failure is reported.
    @MainActor
    func testATransientAdapterErrorRepeatsAReadOnce() async throws {
        let stream = ScriptedStream()
        stream.script["010C"] = [.text("BUS BUSY\r\r>"), .text("7E8 04 41 0C 0B B8\r\r>")]
        let a = adapter(stream)
        let rpm = try await a.exchange([0x01, 0x0C])
        XCTAssertEqual(rpm.map(\.payload), [[0x41, 0x0C, 0x0B, 0xB8]])
        XCTAssertEqual(stream.requests, ["010C", "010C"])

        let dead = ScriptedStream()
        dead.script["010C"] = ok("BUS BUSY")
        let b = adapter(dead)
        do { _ = try await b.exchange([0x01, 0x0C]); XCTFail("expected the adapter's error") } catch ElmError.reported(let fault) {
            XCTAssertEqual(fault.key, "bus_busy")
        } catch { XCTFail("\(error)") }
        XCTAssertEqual(dead.requests, ["010C", "010C"], "once more, not for ever")
    }

    /// Never a write: `BUS BUSY` in answer to a clear leaves it sent once, outcome unknown.
    @MainActor
    func testATransientAdapterErrorNeverRepeatsAWrite() async throws {
        let stream = ScriptedStream()
        stream.script["010D"] = ok("7E8 03 41 0D 00")
        stream.script["1003"] = ok("77D 02 50 03")
        stream.script["14FFFFFF"] = ok("BUS BUSY")
        let a = adapter(stream)
        let outcome = try await a.clearModuleFaults(request: "713", reply: "77D", pro: true, confirmed: true)
        XCTAssertEqual(outcome, .unknown)
        XCTAssertEqual(stream.requests.filter { $0 == "14FFFFFF" }.count, 1)
    }

    // MARK: - The protocol walk's escape hatch, through the adapter

    /// A clone that prints NO DATA at the wrong bit rate (a real chip prints CAN ERROR). The car is on
    /// 250 kbit/s; the walk believes 500, skips 250, finds nothing on K-line or J1850 — and then asks
    /// the skipped rate once, because this adapter is not an STN.
    private func cloneAtTheWrongRate(sti: String) -> ScriptedStream {
        let stream = ScriptedStream()
        stream.script["ATZ"] = ok("ELM327 v1.5")
        stream.script["STI"] = ok(sti)
        stream.script["ATDPN"] = ok("0")
        var protocolNow = "0"
        stream.responder = { [unowned stream] command in
            if let last = stream.sent.last(where: { $0.hasPrefix("ATTP") || $0 == "ATSP0" }) {
                protocolNow = last == "ATSP0" ? "0" : String(last.dropFirst(4))
            }
            guard command == "0100" else { return nil }  // NO DATA to everything else
            switch protocolNow {
            case "0": return "SEARCHING...\rUNABLE TO CONNECT"
            case "6", "7": return "NO DATA"
            case "8": return "7E8 06 41 00 BE 1F A8 13"
            case "9": return "NO DATA"
            case "3", "4", "5": return "BUS INIT: ERROR"
            default: return "NO DATA"   // J1850: silence
            }
        }
        return stream
    }

    @MainActor
    func testACloneAtTheWrongBitRateStillFindsTheCar() async throws {
        let stream = cloneAtTheWrongRate(sti: "?")
        let a = adapter(stream)
        try await a.openAdapter()
        try await a.detectVehicle()
        let identity = await a.currentIdentity()
        XCTAssertEqual(identity["protocol_id"], "8")
        XCTAssertEqual(identity["adapter_class"], "clone")
        XCTAssertEqual(stream.sent.filter { $0.hasPrefix("ATTP") },
                       ["ATTP6", "ATTP7", "ATTP3", "ATTP4", "ATTP5", "ATTP1", "ATTP2", "ATTP8"],
                       "the skipped rate comes last, and once")
        XCTAssertTrue(stream.requests.allSatisfy { WritePolicy.isAllowedWithoutApproval(TestData.bytes($0)) })
    }

    @MainActor
    func testAnSTNIsTakenAtItsWord() async throws {
        let stream = cloneAtTheWrongRate(sti: "STN2120 v5.6.19")
        let a = adapter(stream)
        try await a.openAdapter()
        do { try await a.detectVehicle(); XCTFail("expected no vehicle") } catch {}
        XCTAssertFalse(stream.sent.contains("ATTP8"))
        XCTAssertFalse(stream.sent.contains("ATTP9"))
    }
}
