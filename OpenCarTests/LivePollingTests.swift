import XCTest
@testable import OpenCar

/// Live data in tiers, several PIDs per request (finding F3 of the Audi A3 8Y sessions of 2026-12-11: 58
/// PIDs one per request, 3.6 s per pass, engine speed at 0.28 Hz), and the engine-off burst of F8.
final class LivePollingTests: XCTestCase {
    private func wait(_ seconds: TimeInterval, _ what: String, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), "timed out waiting for \(what)")
    }

    // MARK: - Splitting an answer

    func testAMultiPIDAnswerIsWalkedByLength() {
        let package = TestData.package
        func length(_ pid: UInt8) -> Int? { package.pid(pid)?.bytes }
        // 01 0C 0D 11 04 0B 0E, as the engine ECU answers it.
        let payload: [UInt8] = [0x41, 0x0C, 0x0E, 0x7E, 0x0D, 0x2A, 0x11, 0x22, 0x04, 0x40, 0x0B, 0x63, 0x0E, 0x86]
        let all = MultiPID.split(payload, requested: [0x0C, 0x0D, 0x11, 0x04, 0x0B, 0x0E], length: length)
        XCTAssertTrue(all.complete)
        XCTAssertEqual(all.data, [0x0C: [0x0E, 0x7E], 0x0D: [0x2A], 0x11: [0x22], 0x04: [0x40], 0x0B: [0x63], 0x0E: [0x86]])
        // A data byte that happens to be a PID number is data: 0D 0C is 12 km/h, not engine speed.
        let tricky = MultiPID.split([0x41, 0x0D, 0x0C, 0x0C, 0x0D, 0x0D], requested: [0x0D, 0x0C], length: length)
        XCTAssertEqual(tricky.data, [0x0D: [0x0C], 0x0C: [0x0D, 0x0D]])
        XCTAssertTrue(tricky.complete)
        // The gearbox answers the PIDs it has and leaves the rest out.
        let partial = MultiPID.split([0x41, 0x0C, 0x0E, 0x7E, 0x0D, 0x2A], requested: [0x0C, 0x0D, 0x11, 0x04], length: length)
        XCTAssertEqual(partial.data.keys.sorted(), [0x0C, 0x0D])
        XCTAssertTrue(partial.complete)
        // A PID whose length is not known ends the walk; what came before it is kept.
        let unknown = MultiPID.split([0x41, 0x0C, 0x0E, 0x7E, 0xE5, 0x01, 0x0D, 0x2A], requested: [0x0C, 0xE5, 0x0D],
                                     length: { $0 == 0xE5 ? nil : length($0) })
        XCTAssertEqual(unknown.data, [0x0C: [0x0E, 0x7E]])
        XCTAssertFalse(unknown.complete)
        // A PID that was not asked for, an answer cut short, a refusal, a repeated PID.
        XCTAssertFalse(MultiPID.split([0x41, 0x05, 0x7F], requested: [0x0C], length: length).complete)
        let short = MultiPID.split([0x41, 0x0D, 0x2A, 0x0C, 0x0E], requested: [0x0D, 0x0C], length: length)
        XCTAssertEqual(short.data, [0x0D: [0x2A]])
        XCTAssertFalse(short.complete)
        XCTAssertEqual(MultiPID.split([0x7F, 0x01, 0x12], requested: [0x0C], length: length), MultiPID.Split())
        XCTAssertFalse(MultiPID.split([0x41, 0x0D, 0x2A, 0x0D, 0x2A], requested: [0x0D], length: length).complete)
        XCTAssertFalse(MultiPID.split([0x41], requested: [0x0D], length: length).complete)
    }

    /// PIDs 06–09 are one byte from one ECU and two from another: the length is the ECU's, not the PID's.
    func testTheLengthIsTheECUs() {
        let responses = [
            EcuResponse(source: "7E8", payload: [0x41, 0x06, 0x81, 0x0D, 0x2A]),
            EcuResponse(source: "7E9", payload: [0x41, 0x06, 0x81, 0x80, 0x0D, 0x2B]),
            EcuResponse(source: "7EA", payload: [0x7F, 0x01, 0x12]),
        ]
        let got = MultiPID.singles(responses, requested: [0x06, 0x0D]) { ecu, pid in
            pid == 0x06 ? (ecu == "7E8" ? 1 : 2) : 1
        }
        XCTAssertTrue(got.complete)
        XCTAssertEqual(got.byPID[0x06], [EcuResponse(source: "7E8", payload: [0x41, 0x06, 0x81]),
                                         EcuResponse(source: "7E9", payload: [0x41, 0x06, 0x81, 0x80])])
        XCTAssertEqual(got.byPID[0x0D]?.map(\.payload), [[0x41, 0x0D, 0x2A], [0x41, 0x0D, 0x2B]])
        // With the wrong length for one ECU that ECU's walk fails, and it is said.
        let wrong = MultiPID.singles(responses, requested: [0x06, 0x0D]) { _, _ in 1 }
        XCTAssertFalse(wrong.complete)
        XCTAssertEqual(wrong.byPID[0x0D]?.map(\.source), ["7E8"])
        XCTAssertEqual(MultiPID.request([0x0C, 0x0D]), [0x01, 0x0C, 0x0D])
    }

    // MARK: - The scheduler

    private func entry(_ pid: UInt8, _ interval: TimeInterval, ecu: String? = "7E8") -> LiveScheduler.Entry {
        LiveScheduler.Entry(request: [0x01, pid], interval: interval, ecu: ecu)
    }

    func testAPIDSharesARequestOnlyOnceItHasAnsweredAlone() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var s = LiveScheduler(entries: [entry(0x0C, 0.4), entry(0x0D, 0.4), entry(0x11, 0.4), entry(0x05, 2)], multiPID: true)
        XCTAssertEqual(s.capability, .unknown)
        // First pass: one at a time, in definition order; that is where the lengths come from.
        for pid in [0x0C, 0x0D, 0x11, 0x05] as [UInt8] {
            XCTAssertEqual(s.next(at: t0), [[0x01, pid]])
            s.answered([0x01, pid], length: pid == 0x0C ? 2 : 1)
        }
        XCTAssertEqual(s.next(at: t0), [], "nothing is due")
        XCTAssertEqual(s.nextDue(), t0.addingTimeInterval(0.4))
        // The probe: two PIDs.
        XCTAssertEqual(s.next(at: t0.addingTimeInterval(0.4)), [[0x01, 0x0C], [0x01, 0x0D]])
        s.probed(works: true)
        XCTAssertEqual(s.capability, .works)
        // 11 was left for its own request; from now on the tier rides together.
        XCTAssertEqual(s.next(at: t0.addingTimeInterval(0.4)), [[0x01, 0x11]])
        XCTAssertEqual(s.next(at: t0.addingTimeInterval(0.8)), [[0x01, 0x0C], [0x01, 0x0D], [0x01, 0x11]])
        // An entry that is nearly due rides along (coolant, due at 2.0, with the request at 1.6), which
        // keeps it in step with them; one that is not waits.
        XCTAssertEqual(s.next(at: t0.addingTimeInterval(1.2)), [[0x01, 0x0C], [0x01, 0x0D], [0x01, 0x11]])
        XCTAssertEqual(s.next(at: t0.addingTimeInterval(1.6)), [[0x01, 0x0C], [0x01, 0x0D], [0x01, 0x11], [0x01, 0x05]])
        XCTAssertEqual(s.next(at: t0.addingTimeInterval(1.95)), [], "nothing is due yet")
        XCTAssertEqual(s.next(at: t0.addingTimeInterval(2.0)), [[0x01, 0x0C], [0x01, 0x0D], [0x01, 0x11]])
    }

    /// When the link cannot carry the plan, every value gets later by the same factor.
    func testAnOverloadedLinkSlowsEveryTierAlike() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var s = LiveScheduler(entries: [entry(0x0B, 0.4), entry(0x0E, 0.4), entry(0x05, 2), entry(0x2F, 15)], multiPID: false)
        var count: [UInt8: Int] = [:]
        var t = 0.0
        while t < 300 {     // one request every 0.5 s: less than the two core PIDs alone would need
            if let r = s.next(at: t0.addingTimeInterval(t)).first { count[r[1], default: 0] += 1; s.answered(r, length: 1) }
            t += 0.5
        }
        XCTAssertEqual(Double(count[0x0B] ?? 0), Double(count[0x0E] ?? 0), accuracy: 2)
        XCTAssertEqual(Double(count[0x0B] ?? 0) / Double(count[0x05] ?? 1), 5, accuracy: 1, "five times as often as a 2 s value")
        XCTAssertGreaterThan(count[0x2F] ?? 0, 5, "the slow value is still read")
    }

    /// One PID per request (the owner's A3 8Y, 2026-12-11: the multi-PID probe failed and engine speed came
    /// every 5–9 s): rpm, speed, load, throttle and pedal go first about once a second and take turns with
    /// the rest, which is still all read.
    func testWithOnePIDPerRequestTheFirstFiveGoFirstAndAlternateWithTheRest() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let five: [UInt8] = [0x0C, 0x0D, 0x04, 0x11, 0x49]
        let rest: [UInt8] = Array(0x20...0x5B).filter { !five.contains($0) }     // some sixty other values
        let entries = five.map { entry($0, 0.4) } + rest.map { entry($0, $0 % 3 == 0 ? 0.4 : 2) }
        var s = LiveScheduler(entries: entries, multiPID: false)
        var times: [UInt8: [Double]] = [:]
        var order: [UInt8] = []
        var t = 0.0
        while t < 120 {     // ten requests a second
            if let r = s.next(at: t0.addingTimeInterval(t)).first { times[r[1], default: []].append(t); order.append(r[1]); s.answered(r, length: 1) }
            t += 0.1
        }
        for pid in five {
            let stamps = (times[pid] ?? []).filter { $0 > 10 }
            let gaps = zip(stamps.dropFirst(), stamps).map { $0 - $1 }
            XCTAssertLessThanOrEqual(gaps.max() ?? 99, 1.35, String(format: "%02X about once a second", pid))
            XCTAssertGreaterThanOrEqual(gaps.min() ?? 0, 0.95)
        }
        // Never two of the five in a row while something else waits: at most every other request is theirs.
        let late = order.dropFirst(100)
        XCTAssertFalse(zip(late, late.dropFirst()).contains { five.contains($0) && five.contains($1) })
        XCTAssertLessThanOrEqual(Double(late.filter { five.contains($0) }.count) / Double(late.count), 0.51)
        for pid in rest { XCTAssertGreaterThan(times[pid]?.count ?? 0, 3, String(format: "%02X is still read", pid)) }
        // With multi-PID requests available nothing of this applies.
        let grouped = LiveScheduler(entries: entries, multiPID: true)
        XCTAssertFalse(grouped.isFirst(entries[0]))
        XCTAssertEqual(grouped.effectiveInterval(entries[0]), 0.4)
    }

    /// Silence to Mode 0A after 03 / 07 answered is "not supported", not a failed read.
    @MainActor
    func testSilenceToPermanentCodesAfterTheOthersAnsweredIsNotSupported() {
        typealias O = VehicleSession.DTCOutcome
        XCTAssertEqual(O.silence(kind: .permanent, earlier: ["stored": .answered([]), "pending": .answered(["P0300"])]), .notSupported)
        XCTAssertEqual(O.silence(kind: .permanent, earlier: ["stored": .noAnswer, "pending": .failed("x")]), .noAnswer, "nobody was heard at all")
        XCTAssertEqual(O.silence(kind: .pending, earlier: ["stored": .answered([])]), .noAnswer)
        XCTAssertEqual(O.silence(kind: .stored, earlier: [:]), .noAnswer)
    }

    func testNoMoreThanSixPIDsAndThirtyAnswerBytes() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let pids: [UInt8] = [0x04, 0x05, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x11]
        var s = LiveScheduler(entries: pids.map { entry($0, 1) }, multiPID: true)
        for pid in pids { _ = s.next(at: t0); s.answered([0x01, pid], length: 1) }
        s.probed(works: true)
        let first = s.next(at: t0.addingTimeInterval(1))
        XCTAssertEqual(first.count, MultiPID.maxPerRequest)
        XCTAssertEqual(first.map { $0[1] }, Array(pids.prefix(6)))
        XCTAssertEqual(s.next(at: t0.addingTimeInterval(1)).map { $0[1] }, [0x0F, 0x11])
        // Long PIDs: 70 (10 bytes), 6D (11), 68 (7), 8B (7): the answer is kept to 30 bytes.
        var long = LiveScheduler(entries: [entry(0x70, 1), entry(0x6D, 1), entry(0x68, 1), entry(0x8B, 1)], multiPID: true)
        for (pid, n) in [(0x70, 10), (0x6D, 11), (0x68, 7), (0x8B, 7)] as [(UInt8, Int)] { _ = long.next(at: t0); long.answered([0x01, pid], length: n) }
        long.probed(works: true)
        XCTAssertEqual(long.next(at: t0.addingTimeInterval(1)).map { $0[1] }, [0x70, 0x6D], "11 + 12 bytes; a third would pass 30")
        XCTAssertEqual(long.next(at: t0.addingTimeInterval(1)).map { $0[1] }, [0x68, 0x8B])
        // Other ECUs' PIDs, Mode 06 monitors and PIDs without an ECU never share a request.
        var mixed = LiveScheduler(entries: [entry(0x0C, 1), entry(0x0D, 1, ecu: "7E9"), entry(0x11, 1, ecu: nil),
                                            LiveScheduler.Entry(request: [0x06, 0xA2], interval: 1)], multiPID: true)
        for r in [[0x01, 0x0C], [0x01, 0x0D], [0x01, 0x11], [0x06, 0xA2]] as [[UInt8]] { _ = mixed.next(at: t0); mixed.answered(r, length: 1) }
        mixed.probed(works: true)
        for _ in 0..<4 { XCTAssertEqual(mixed.next(at: t0.addingTimeInterval(1)).count, 1) }
        // Not CAN, or switched off: one PID per request for good.
        var off = LiveScheduler(entries: pids.map { entry($0, 1) }, multiPID: false)
        for pid in pids { _ = off.next(at: t0); off.answered([0x01, pid], length: 1) }
        XCTAssertEqual(off.capability, .off)
        XCTAssertEqual(off.next(at: t0.addingTimeInterval(1)).count, 1)
    }

    func testTheFallbacks() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let pids: [UInt8] = [0x0C, 0x0D, 0x11]
        var s = LiveScheduler(entries: pids.map { entry($0, 1) }, multiPID: true)
        for pid in pids { _ = s.next(at: t0); s.answered([0x01, pid], length: 1) }
        // A failed probe: single PIDs for the connection.
        XCTAssertEqual(s.next(at: t0.addingTimeInterval(1)).count, 2)
        s.probed(works: false)
        XCTAssertEqual(s.capability, .off)
        XCTAssertEqual(s.next(at: t0.addingTimeInterval(1)).count, 1)
        s.probed(works: true)
        XCTAssertEqual(s.capability, .off, "the probe is judged once")

        // Later: groups that stop being answered while single PIDs answer.
        var later = LiveScheduler(entries: pids.map { entry($0, 1) }, multiPID: true)
        for pid in pids { _ = later.next(at: t0); later.answered([0x01, pid], length: 1) }
        later.probed(works: true)
        XCTAssertFalse(later.groupFailedButSingleAnswers())
        later.groupWorked()
        XCTAssertFalse(later.groupFailedButSingleAnswers(), "one failure after a success is not the end")
        XCTAssertTrue(later.groupFailedButSingleAnswers(), "two in a row are")
        XCTAssertEqual(later.capability, .off)

        // One PID that an ECU leaves out of shared answers: alone from the second time on.
        var solo = LiveScheduler(entries: pids.map { entry($0, 1) }, multiPID: true)
        for pid in pids { _ = solo.next(at: t0); solo.answered([0x01, pid], length: 1) }
        solo.probed(works: true)
        XCTAssertFalse(solo.leftOutButAnswersAlone([0x01, 0x11]))
        XCTAssertTrue(solo.leftOutButAnswersAlone([0x01, 0x11]))
        XCTAssertTrue(solo.isSolo([0x01, 0x11]))
        XCTAssertEqual(solo.next(at: t0.addingTimeInterval(1)), [[0x01, 0x0C], [0x01, 0x0D]])
        XCTAssertEqual(solo.next(at: t0.addingTimeInterval(1)), [[0x01, 0x11]])
    }

    func testTheTiers() {
        let package = TestData.package
        for pid in [0x0C, 0x0D, 0x11, 0x04, 0x0B, 0x0E, 0x49, 0x06, 0x44, 0x5E, 0xA4] as [UInt8] {
            XCTAssertEqual(LiveTier.of(pid: pid, package: package), .core, String(format: "%02X", pid))
        }
        XCTAssertEqual(LiveTier.of(pid: 0x05, package: package), .medium, "coolant")
        XCTAssertEqual(LiveTier.of(pid: 0x42, package: package), .medium, "module voltage")
        XCTAssertEqual(LiveTier.of(pid: 0x2F, package: package), .slow, "fuel level")
        XCTAssertEqual(LiveTier.of(pid: 0x46, package: package), .slow, "ambient")
        XCTAssertEqual(LiveTier.of(pid: 0xA6, package: package), .slow, "odometer")
        XCTAssertEqual(LiveTier.of(pid: 0x1C, package: package), .fixed)
        XCTAssertLessThanOrEqual(LiveTier.core.interval, 0.5, "the core set at 2 Hz or better")
        XCTAssertEqual(LiveTier.allCases.map(\.interval), LiveTier.allCases.map(\.interval).sorted())
    }

    // MARK: - The schedule of the Audi, computed

    /// The live plan of that car: what its two ECUs announced, through the same code the session uses.
    private func audiPlan() -> (entries: [LiveScheduler.Entry], support: SupportMap) {
        _ = TestData.package
        var support = SupportMap()
        support.add(ecu: "7E8", AudiLikeCar.enginePIDs)
        support.add(ecu: "7E9", AudiLikeCar.gearboxPIDs)
        let mids: Set<UInt8> = [0xA2, 0xA3, 0xA4, 0xA5]
        var order: [[UInt8]] = []
        var groups: [[UInt8]: [SignalDef]] = [:]
        for s in Signals.pollable {
            let request: [UInt8]
            if let pid = s.pid, support.all.contains(pid) { request = [0x01, pid] }
            else if let mid = s.mid, mids.contains(mid) { request = [0x06, mid] }
            else { continue }
            if groups[request] == nil { order.append(request) }
            groups[request, default: []].append(s)
        }
        return (VehicleSession.liveEntries(order: order, groups: groups, support: support, package: TestData.package), support)
    }

    /// Seconds one request takes on the clone of those sessions. Measured there: 63 ms from request to
    /// prompt for an answer of one frame (median of the session; 90 % under 79 ms). Assumed: 15 ms more for
    /// each further frame of a longer answer (Mode 09 answers of three to four frames took 58–115 ms), and
    /// that the gearbox's frame arrives inside the same window, as it did. Then the pacing of the adapter.
    private func cost(answerBytes: Int, minInterval: TimeInterval = Elm327Adapter.defaultMinInterval, cautious: Bool = false) -> TimeInterval {
        let payload = 1 + answerBytes
        let frames = payload <= 7 ? 1 : 1 + Int((Double(payload - 6) / 7).rounded(.up))
        let roundTrip = 0.063 + 0.015 * Double(frames - 1)
        // The next request starts when the pacing allows it, counted from this one's start and prompt.
        return roundTrip + Elm327Adapter.pacing(minInterval: minInterval, cautious: cautious, sinceRequest: roundTrip, sincePrompt: 0)
    }

    private struct Run {
        var requests: [[UInt8]: Int] = [:]      // the request as sent → how often
        var readings: [[UInt8]: [TimeInterval]] = [:]
        var sent = 0
    }

    /// Runs the scheduler against a clock for `seconds`, every request answered.
    private func run(_ entries: [LiveScheduler.Entry], multiPID: Bool, seconds: TimeInterval, cautious: Bool = false,
                     silent: (TimeInterval) -> Bool = { _ in false }) -> (Run, LiveScheduler) {
        let car = AudiLikeCar()
        var s = LiveScheduler(entries: entries, multiPID: multiPID)
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var t = 0.0
        var out = Run()
        while t < seconds {
            let batch = s.next(at: t0.addingTimeInterval(t))
            if batch.isEmpty {
                t = max(t + 0.001, s.nextDue()?.timeIntervalSince(t0) ?? t + 0.05)
                continue
            }
            out.sent += 1
            if silent(t) {
                // NO DATA after the adapter's wait: about 230 ms on that clone.
                for r in batch { s.missed(r) }
                t += 0.23
                continue
            }
            let bytes = batch.reduce(0) { $0 + 1 + (batch.count == 1 && $1[0] == 0x06 ? 18 : car.data($1[1], ecu: "7E8").count) }
            if batch.count == 1 {
                s.answered(batch[0], length: batch[0][0] == 0x01 ? car.data(batch[0][1], ecu: "7E8").count : nil)
            } else {
                if s.capability == .unknown { s.probed(works: true) }
                for r in batch { s.answeredInGroup(r) }
                s.groupWorked()
            }
            t += cost(answerBytes: bytes, cautious: cautious)
            let key = batch.count == 1 ? batch[0] : MultiPID.request(batch.map { $0[1] })
            out.requests[key, default: 0] += 1
            for r in batch { out.readings[r, default: []].append(t) }
        }
        return (out, s)
    }

    /// Readings per second of an entry over the last `window` seconds of a run.
    private func rate(_ times: [TimeInterval]?, from: TimeInterval, to: TimeInterval) -> Double {
        Double((times ?? []).filter { $0 >= from && $0 < to }.count) / (to - from)
    }

    func testTheScheduleOfThatCarOnA63msClone() {
        let (entries, _) = audiPlan()
        let pids = entries.filter { $0.request[0] == 0x01 }
        let core = pids.filter { $0.interval == LiveTier.core.interval }
        let medium = pids.filter { $0.interval == LiveTier.medium.interval }
        let slow = pids.filter { $0.interval == LiveTier.slow.interval }
        let fixed = pids.filter { $0.interval == LiveTier.fixed.interval }
        XCTAssertEqual(core.map { $0.request[1] }.sorted(), [0x04, 0x06, 0x0B, 0x0C, 0x0D, 0x0E, 0x11, 0x44, 0x49, 0x5E, 0xA4])
        XCTAssertTrue(pids.allSatisfy { $0.ecu == "7E8" }, "everything the gearbox has the engine has too")

        let seconds = 120.0
        let (multi, _) = run(entries, multiPID: true, seconds: seconds)
        let (single, _) = run(entries, multiPID: false, seconds: seconds)
        let (careful, _) = run(entries, multiPID: true, seconds: seconds, cautious: true)
        func worst(_ r: Run, _ tier: [LiveScheduler.Entry]) -> Double { tier.map { rate(r.readings[$0.request], from: 20, to: seconds) }.min() ?? 0 }

        func hex(_ r: [UInt8]) -> String { r.map { String(format: "%02X", $0) }.joined(separator: " ") }
        print("F3 schedule for the Audi-like car: \(pids.count) PIDs (\(core.count) core / \(medium.count) medium / \(slow.count) slow / \(fixed.count) fixed) + \(entries.count - pids.count) Mode 06 monitors")
        for (name, tier) in [("core", core), ("medium", medium), ("slow", slow), ("fixed", fixed)] {
            print(String(format: "  %@ (every %.1f s): %@", name, tier.first?.interval ?? 0, tier.map { String(format: "%02X", $0.request[1]) }.joined(separator: " ")))
        }
        print("  requests over the last 100 s, several PIDs per request:")
        for (request, count) in multi.requests.sorted(by: { $0.value != $1.value ? $0.value > $1.value : hex($0.key) < hex($1.key) }).prefix(14) {
            print(String(format: "    %-22@ x%-4d (%.2f/s)", hex(request), count, Double(count) / seconds))
        }
        print(String(format: "  several PIDs per request: %.1f requests/s; slowest core PID %.2f Hz, medium %.2f Hz, slow %.3f Hz",
                     Double(multi.sent) / seconds, worst(multi, core), worst(multi, medium), worst(multi, slow)))
        print(String(format: "  the same adapter paced at 100 ms (after an adapter fault): %.1f requests/s; core %.2f Hz, medium %.2f Hz",
                     Double(careful.sent) / seconds, worst(careful, core), worst(careful, medium)))
        print(String(format: "  one PID per request (fallback): %.1f requests/s; slowest core PID %.2f Hz, medium %.2f Hz, slow %.3f Hz",
                     Double(single.sent) / seconds, worst(single, core), worst(single, medium), worst(single, slow)))

        // The core set at 2 Hz or better, everything else at its own pace, nothing starved.
        XCTAssertGreaterThanOrEqual(worst(multi, core), 2.0)
        XCTAssertGreaterThanOrEqual(worst(multi, medium), 0.45)
        XCTAssertGreaterThanOrEqual(worst(multi, slow), 0.06)
        XCTAssertGreaterThanOrEqual(worst(careful, core), 2.0, "also at the old pacing")
        for e in entries { XCTAssertGreaterThan(multi.readings[e.request]?.count ?? 0, 1, hex(e.request)) }
        // No request is longer than one CAN frame, no answer asked for longer than 30 bytes.
        for request in multi.requests.keys where request[0] == 0x01 { XCTAssertLessThanOrEqual(request.count, 7) }
        // Without multi-PID requests the link cannot carry 2 Hz for eleven PIDs plus the rest: everything
        // gets later together, the core set still far ahead of the old round robin (0.28 Hz), nothing starved.
        XCTAssertGreaterThan(worst(single, core), 0.7)
        for e in entries { XCTAssertGreaterThanOrEqual(single.readings[e.request]?.count ?? 0, 1, hex(e.request)) }
    }

    // MARK: - The pacing

    func testARequestFollowsThePromptUnlessTheAdapterHasFaulted() {
        let full = Elm327Adapter.defaultMinInterval
        // An answer after 63 ms: 10 ms after the prompt (was: 37 ms, to fill the tenth of a second).
        XCTAssertEqual(Elm327Adapter.pacing(minInterval: full, cautious: false, sinceRequest: 0.063, sincePrompt: 0), 0.01, accuracy: 0.0001)
        XCTAssertEqual(Elm327Adapter.pacing(minInterval: full, cautious: false, sinceRequest: 0.063, sincePrompt: 0.02), 0)
        // A very quick answer still leaves 60 ms between two requests.
        XCTAssertEqual(Elm327Adapter.pacing(minInterval: full, cautious: false, sinceRequest: 0.02, sincePrompt: 0), 0.04, accuracy: 0.0001)
        // After BUFFER FULL, STOPPED or an out-of-step answer: the full interval, as before.
        XCTAssertEqual(Elm327Adapter.pacing(minInterval: full, cautious: true, sinceRequest: 0.063, sincePrompt: 0), 0.037, accuracy: 0.0001)
        XCTAssertEqual(Elm327Adapter.pacing(minInterval: full, cautious: true, sinceRequest: 0.2, sincePrompt: 0.1), 0)
        XCTAssertEqual(Elm327Adapter.pacing(minInterval: 0, cautious: true, sinceRequest: 0, sincePrompt: 0), 0, "tests run unpaced")
    }

    // MARK: - F8: ignition on, engine off

    /// The burst of session 5: the ECUs stop answering and every request comes back NO DATA after about
    /// 230 ms. Nothing is dropped: every PID keeps being asked (less often), and when the engine runs the
    /// values are back within seconds.
    func testTheEngineOffBurstDropsNothing() {
        let (entries, _) = audiPlan()
        // Answers for 30 s, silence for 120 s, answers again.
        let (r, s) = run(entries, multiPID: true, seconds: 210) { $0 >= 30 && $0 < 150 }
        for e in entries {
            let times = r.readings[e.request] ?? []
            XCTAssertFalse(times.filter { $0 < 30 }.isEmpty, "read before")
            let back = times.first { $0 >= 150 }
            XCTAssertNotNil(back, "asked again and read after the silence: \(e.request)")
            // Back within its own interval or the longest back-off, plus the time the queue takes.
            XCTAssertLessThan((back ?? 999) - 150, max(e.interval, LiveScheduler.longestBackoff) + 10, "\(e.request)")
            XCTAssertEqual(s.misses(e.request), 0)
        }
        // During the silence every PID was still asked, several times.
        var quiet = LiveScheduler(entries: entries, multiPID: true)
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        var asked: [[UInt8]: Int] = [:]
        var t = 0.0
        while t < 120 {
            let batch = quiet.next(at: t0.addingTimeInterval(t))
            if batch.isEmpty { t += 0.01; continue }
            XCTAssertEqual(batch.count, 1, "an entry that has not answered never shares a request")
            asked[batch[0], default: 0] += 1
            quiet.missed(batch[0])
            t += 0.23
        }
        for e in entries { XCTAssertGreaterThanOrEqual(asked[e.request] ?? 0, 2, "\(e.request)") }
        XCTAssertEqual(Set(asked.keys), Set(entries.map(\.request)), "nothing was dropped")
        // And asked less often than its own pace once it has missed three times.
        let rpm = entries.first { $0.request == [0x01, 0x0C] }!
        XCTAssertEqual(quiet.effectiveInterval(rpm), 4.0, accuracy: 0.001)
        XCTAssertLessThan(asked[[0x01, 0x0C]] ?? 0, 40)
    }

    // MARK: - The session

    @MainActor
    private func liveSession(_ car: AudiLikeCar) async throws -> VehicleSession {
        _ = TestData.package
        let session = VehicleSession()
        session.persists = false
        session.start(stream: car.stream, what: "scripted Audi-like car", minInterval: 0)
        await wait(30, "the session to go live") { session.isLive || { if case .failed = session.phase { return true }; return false }() }
        guard session.isLive else { throw XCTSkip("the session did not go live: \(session.phase)") }
        return session
    }

    private func live(_ requests: [String]) -> [String] {
        // The poll's requests: everything after the last discovery request.
        guard let start = requests.lastIndex(where: { $0.hasPrefix("09") || $0.hasPrefix("03") || $0.hasPrefix("07") || $0.hasPrefix("0A") }) else { return requests }
        return Array(requests[(start + 1)...]).filter { $0.hasPrefix("01") }
    }

    @MainActor
    func testSeveralPIDsPerRequestOnACarThatAnswersThem() async throws {
        let car = AudiLikeCar()
        let session = try await liveSession(car)
        await wait(20, "a request with six PIDs") { car.stream.requests.contains { $0.hasPrefix("01") && $0.count == 14 } }
        await wait(20, "the capability to be recorded") { session.multiPID == true }
        XCTAssertEqual(session.identity["multi_pid"], "yes")
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        session.disconnect()

        let requests = car.stream.requests.filter { $0.hasPrefix("01") }
        // Never more than six PIDs: one CAN frame.
        XCTAssertTrue(requests.allSatisfy { $0.count <= 14 }, "\(requests.filter { $0.count > 14 })")
        // The probe was the first shared request, with two PIDs, after both had answered alone.
        let firstShared = try XCTUnwrap(requests.firstIndex { $0.count > 4 })
        XCTAssertEqual(requests[firstShared].count, 6, requests[firstShared])
        let probed = [String(requests[firstShared].dropFirst(2).prefix(2)), String(requests[firstShared].dropFirst(4))]
        for pid in probed { XCTAssertTrue(requests[..<firstShared].contains("01" + pid), pid) }
        // Once shared requests work the core set is not asked one by one any more.
        let tail = requests.suffix(20)
        XCTAssertFalse(tail.contains("010C"), "\(tail)")
        XCTAssertTrue(tail.contains { $0.count == 14 && $0.contains("0C") })

        // The values are the ones the car sent, from the engine ECU, although the gearbox answered too.
        func reading(_ key: String) -> Reading? { session.readings.first { $0.key == key } }
        let rpm = try XCTUnwrap(reading("rpm"))
        XCTAssertEqual(rpm.value, 927.5, accuracy: 0.01)
        XCTAssertEqual(rpm.ecu, "7E8")
        XCTAssertEqual(try XCTUnwrap(reading("vehicle_speed")).value, 42)
        // A one-byte trim from this ECU (the package allows two bytes) is split and decoded right.
        let trimKey = try XCTUnwrap(Signals.pollable.first { $0.pid == 0x06 }?.key)
        XCTAssertEqual(try XCTUnwrap(reading(trimKey)).value, 0.78, accuracy: 0.01)
        // Values of one answer carry one time: the moment the answer arrived.
        let loadKey = try XCTUnwrap(Signals.pollable.first { $0.pid == 0x04 }?.key)
        XCTAssertEqual(rpm.at, try XCTUnwrap(reading(loadKey)).at, "engine speed and load came in one answer")
        XCTAssertLessThanOrEqual(rpm.at, Date())
        XCTAssertGreaterThan(rpm.at, Date().addingTimeInterval(-5))
        // Every PID the car announced and the app knows has a value.
        let expected = Signals.pollable.filter { s in s.pid.map { AudiLikeCar.enginePIDs.contains($0) } ?? false }
        XCTAssertGreaterThan(expected.count, 40)
        XCTAssertFalse(session.traffic(contains: "one PID per request"))
    }

    @MainActor
    func testACarThatAnswersOnlyTheFirstPIDGetsSingleRequests() async throws {
        let car = AudiLikeCar()
        car.firstPIDOnly = true
        let session = try await liveSession(car)
        await wait(20, "the probe to fail") { session.multiPID == false }
        XCTAssertEqual(session.identity["multi_pid"], "no")
        let mark = car.stream.requests.count
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        session.disconnect()
        let after = car.stream.requests[mark...].filter { $0.hasPrefix("01") }
        XCTAssertGreaterThan(after.count, 10)
        XCTAssertTrue(after.allSatisfy { $0.count == 4 }, "one PID per request from the failed probe on")
        XCTAssertEqual(car.stream.requests.filter { $0.hasPrefix("01") && $0.count > 4 }.count, 1, "the probe, once")
        // Nothing was lost to the probe: both of its PIDs have their values.
        XCTAssertEqual(session.readings.first { $0.key == "rpm" }?.value ?? 0, 927.5, accuracy: 0.01)
        XCTAssertEqual(session.readings.first { $0.key == "vehicle_speed" }?.value, 42)
    }

    @MainActor
    func testACarThatIgnoresSharedRequestsGetsSingleRequests() async throws {
        let car = AudiLikeCar()
        car.ignoresMultiPID = true
        let session = try await liveSession(car)
        await wait(20, "the probe to fail") { session.multiPID == false }
        let mark = car.stream.requests.count
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        session.disconnect()
        let after = car.stream.requests[mark...].filter { $0.hasPrefix("01") }
        XCTAssertGreaterThan(after.count, 10)
        XCTAssertTrue(after.allSatisfy { $0.count == 4 })
        XCTAssertEqual(session.readings.first { $0.key == "rpm" }?.value ?? 0, 927.5, accuracy: 0.01)
    }

    /// Session 5 on the scripted stream: the engine is switched off, every request gets NO DATA, the
    /// session stays live and keeps asking; the engine is started and the values come back.
    @MainActor
    func testTheSessionSurvivesTheEngineOffBurst() async throws {
        let car = AudiLikeCar()
        let session = try await liveSession(car)
        await wait(20, "shared requests") { session.multiPID == true }
        car.silent = true
        await wait(20, "the silence to be noticed") { session.traffic(contains: "asking less often") }
        XCTAssertTrue(session.isLive, "silence from the car is not a lost link")
        let mark = car.stream.requests.count
        await wait(20, "more requests into the silence") { car.stream.requests.count >= mark + 8 }
        // A PID that is not answering does not share a request.
        let during = car.stream.requests[mark...].filter { $0.hasPrefix("01") }
        XCTAssertTrue(during.allSatisfy { $0.count == 4 }, "\(during)")
        car.silent = false
        let rpmBefore = try XCTUnwrap(session.readings.first { $0.key == "rpm" }).at
        await wait(20, "engine speed to be read again") { (session.readings.first { $0.key == "rpm" }?.at ?? rpmBefore) > rpmBefore }
        await wait(20, "shared requests to be back") { car.stream.requests.suffix(30).contains { $0.hasPrefix("01") && $0.count == 14 } }
        XCTAssertTrue(session.isLive)
        session.disconnect()
    }

    // MARK: - True timestamps

    func testASampleIsStoredWithTheTimeItWasRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = Database(path: folder.appendingPathComponent("t.db").path)
        try db.open()
        defer { db.close() }
        try db.run("PRAGMA foreign_keys=OFF")
        let store = SessionStore(database: db)
        try store.begin(vehicleID: "v1", dataSource: "vehicle", transport: "test", proto: "6", identity: [:])
        let read = Date(timeIntervalSince1970: 1_800_000_000.25)
        store.record(signal: "rpm", value: 900, ecu: "7E8", at: read)
        store.record(signal: "vehicle_speed", value: 42, ecu: "7E8", at: read)
        store.record(signal: "coolant_temp", value: 90)
        store.flush()
        let rows = try db.query("SELECT signal, ts FROM telemetry_samples ORDER BY id")
        XCTAssertEqual(rows[0]["ts"]?.doubleValue ?? 0, 1_800_000_000.25, accuracy: 0.0001)
        XCTAssertEqual(rows[1]["ts"]?.doubleValue ?? 0, 1_800_000_000.25, accuracy: 0.0001, "two values of one answer, one time")
        XCTAssertEqual(rows[2]["ts"]?.doubleValue ?? 0, Date().timeIntervalSince1970, accuracy: 5, "now when no time is given")
        store.end()
    }
}

private extension VehicleSession {
    @MainActor func traffic(contains text: String) -> Bool { log.archived.contains { $0.text.contains(text) } }
}
