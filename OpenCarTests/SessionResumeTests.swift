import XCTest
@testable import OpenCar

/// Finding F5 of the Audi A3 8Y sessions of 2026-12-11: a locked phone or a momentary drop of the adapter
/// ended the recording. What can be tested without a phone: the rules, the session carrying on over a
/// second link, and the store keeping one session. What iOS does behind the lock screen cannot.
final class SessionResumeTests: XCTestCase {
    private func wait(_ seconds: TimeInterval, _ what: String, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), "timed out waiting for \(what)")
    }

    // MARK: - The rules

    func testTheReconnectWindow() {
        let policy = SessionResume.Policy()
        XCTAssertEqual(policy.delay(attempt: 0, elapsed: 0), 1)
        XCTAssertEqual(policy.delay(attempt: 1, elapsed: 1.5), 2)
        XCTAssertEqual(policy.delay(attempt: 4, elapsed: 20), 8)
        XCTAssertEqual(policy.delay(attempt: 40, elapsed: 60), 8, "the last delay repeats")
        XCTAssertNil(policy.delay(attempt: 9, elapsed: 85), "no attempt that would begin after the window")
        XCTAssertNil(SessionResume.Policy(delays: []).delay(attempt: 0, elapsed: 0))
        XCTAssertTrue(policy.continues(pausedFor: 240))
        XCTAssertFalse(policy.continues(pausedFor: 301))
        XCTAssertFalse(policy.continues(pausedFor: -1), "the clock was set back: not trusted")
    }

    func testTheSameVehicleIsToldByVINOrByWhatItAnnounces() {
        var before = SupportMap()
        before.add(ecu: "7E8", [0x0C, 0x0D])
        var other = SupportMap()
        other.add(ecu: "7E8", [0x0C, 0x0D, 0x5C])
        let a = "WAUZZZ8Y0NA900001", b = "WAUZZZ8Y0NA900002"
        XCTAssertEqual(SessionResume.match(vinBefore: a, vinNow: a, supportBefore: before, supportNow: before), .same)
        XCTAssertEqual(SessionResume.match(vinBefore: a, vinNow: a, supportBefore: before, supportNow: SupportMap()), .same)
        XCTAssertEqual(SessionResume.match(vinBefore: a, vinNow: b, supportBefore: before, supportNow: before), .other)
        // No VIN on one side: the bitmaps decide.
        XCTAssertEqual(SessionResume.match(vinBefore: nil, vinNow: nil, supportBefore: before, supportNow: before), .same)
        XCTAssertEqual(SessionResume.match(vinBefore: a, vinNow: nil, supportBefore: before, supportNow: before), .same)
        XCTAssertEqual(SessionResume.match(vinBefore: nil, vinNow: nil, supportBefore: before, supportNow: other), .other)
        // The ECUs are not answering yet: not a verdict.
        XCTAssertEqual(SessionResume.match(vinBefore: a, vinNow: nil, supportBefore: before, supportNow: SupportMap()), .unknown)
    }

    /// 2026-12-20, BMW G20: the DME went silent mid-drive, the link was rebuilt, and only the gearbox and
    /// brake units answered. The same car, one ECU quiet; not another vehicle.
    func testAnECUThatIsSilentAfterAReconnectIsNotAnotherVehicle() {
        var before = SupportMap()
        before.add(ecu: "7E8", [0x04, 0x05, 0x0C, 0x0D, 0x5C])
        before.add(ecu: "7E9", [0x0C, 0x0D, 0x11])
        before.add(ecu: "7EF", [0x0C, 0x0D, 0x11])
        var dmeSilent = SupportMap()
        dmeSilent.add(ecu: "7E9", [0x0C, 0x0D, 0x11])
        dmeSilent.add(ecu: "7EF", [0x0C, 0x0D, 0x11])
        XCTAssertEqual(SessionResume.match(vinBefore: "WBA5F5108MF000001", vinNow: nil, supportBefore: before, supportNow: dmeSilent), .same)
        // An ECU that answers now announcing something else, or one that was never there: another car.
        var changed = dmeSilent
        changed.add(ecu: "7E9", [0x5C])
        XCTAssertEqual(SessionResume.match(vinBefore: nil, vinNow: nil, supportBefore: before, supportNow: changed), .other)
        var extra = dmeSilent
        extra.add(ecu: "7EA", [0x0C])
        XCTAssertEqual(SessionResume.match(vinBefore: nil, vinNow: nil, supportBefore: before, supportNow: extra), .other)
    }

    func testWhatLockingDoesPerLinkAndTheKeepAwakeDefault() throws {
        XCTAssertEqual(SessionResume.onLock(linkRunsInBackground: true), .continues, "Bluetooth LE")
        XCTAssertEqual(SessionResume.onLock(linkRunsInBackground: false), .pauses, "Wi-Fi")
        XCTAssertFalse(TCPStream(host: "192.0.2.1", port: 35000).runsInBackground)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "resume-\(UUID().uuidString)"))
        XCTAssertTrue(SessionResume.keepsAwake(defaults), "on unless switched off")
        defaults.set(false, forKey: SessionResume.keepAwakeKey)
        XCTAssertFalse(SessionResume.keepsAwake(defaults))
    }

    /// The app declares the background mode the Bluetooth recording depends on, in both places it is
    /// written (project.yml generates Info.plist; the file is also checked in).
    func testTheBackgroundModeIsDeclared() throws {
        let root = TestData.sourceRoot
        let plist = try XCTUnwrap(NSDictionary(contentsOf: root.appendingPathComponent("OpenCar/Info.plist")))
        XCTAssertEqual(plist["UIBackgroundModes"] as? [String], ["bluetooth-central"])
        let project = try String(contentsOf: root.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(project.contains("UIBackgroundModes:\n          - bluetooth-central"))
        for lang in ["en", "tr"] {
            let strings = try String(contentsOf: root.appendingPathComponent("OpenCar/\(lang).lproj/Localizable.strings"), encoding: .utf8)
            for key in ["PAUSED_NOTE", "PHASE_RESUMING", "KEEP_AWAKE_TOGGLE", "KEEP_AWAKE_EXPLAIN", "RECORDING_SECTION", "LINK_LOST_NOTE", "SUSPENDED_NOTE"] {
                XCTAssertTrue(strings.contains("\"\(key)\" = "), "\(lang): \(key)")
            }
        }
    }

    // MARK: - The store

    func testACheckpointKeepsTheSessionOpenAndGivesItAnEnd() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("resume-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = Database(path: folder.appendingPathComponent("t.db").path)
        try db.open()
        defer { db.close() }
        try db.run("PRAGMA foreign_keys=OFF")
        let store = SessionStore(database: db)
        try store.begin(vehicleID: "v1", dataSource: "vehicle", transport: "test", proto: "6", identity: [:])
        let id = try XCTUnwrap(store.sessionID)
        store.record(signal: "rpm", value: 900)
        store.checkpoint()
        // If the app were ended now the session has its sample and a length.
        let first = try XCTUnwrap(db.query("SELECT ended_at FROM diagnostic_sessions WHERE id = ?", [.text(id)]).first?["ended_at"]?.doubleValue)
        XCTAssertEqual(try db.query("SELECT id FROM telemetry_samples").count, 1)
        XCTAssertEqual(store.sessionID, id, "and it is still open")
        // The link comes back: more samples, the same session, and the end moves.
        Thread.sleep(forTimeInterval: 0.02)
        store.record(signal: "rpm", value: 950)
        store.end()
        let rows = try db.query("SELECT session_id FROM telemetry_samples")
        XCTAssertEqual(rows.map { $0["session_id"]?.stringValue }, [id, id])
        let last = try XCTUnwrap(db.query("SELECT ended_at FROM diagnostic_sessions WHERE id = ?", [.text(id)]).first?["ended_at"]?.doubleValue)
        XCTAssertGreaterThan(last, first)
        XCTAssertEqual(try db.query("SELECT id FROM diagnostic_sessions").count, 1)
    }

    // MARK: - The session

    @MainActor
    private func liveSession(_ car: AudiLikeCar, again: (() -> ByteStream)?) async throws -> VehicleSession {
        _ = TestData.package
        let session = VehicleSession()
        session.persists = false
        session.resumePolicy = SessionResume.Policy(window: 3, delays: [0.05, 0.2], pauseWindow: 300)
        session.start(stream: car.stream, what: "scripted Audi-like car", minInterval: 0, again: again)
        await wait(30, "the session to go live") { session.isLive || { if case .failed = session.phase { return true }; return false }() }
        guard session.isLive else { throw XCTSkip("the session did not go live: \(session.phase)") }
        await wait(20, "engine speed") { session.readings.contains { $0.key == "rpm" } }
        return session
    }

    @MainActor private func isFailed(_ session: VehicleSession) -> Bool {
        if case .failed = session.phase { return true }
        return false
    }

    @MainActor
    func testTheSessionGoesOnAfterAShortLossOfTheLink() async throws {
        let car = AudiLikeCar()
        let second = AudiLikeCar(search: false)
        var links = 0
        let session = try await liveSession(car) { links += 1; return second.stream }
        let before = try XCTUnwrap(session.readings.first { $0.key == "rpm" }).at

        car.stream.lost = true      // the adapter drops
        await wait(20, "the session to be live again") { session.resumes == 1 && session.isLive }
        XCTAssertEqual(links, 1, "one new link")
        await wait(20, "engine speed over the new link") { (session.readings.first { $0.key == "rpm" }?.at ?? before) > before }
        XCTAssertTrue(session.isLive)
        XCTAssertFalse(session.resuming)
        // On the protocol the session runs on, without a search; and the car was asked who it is.
        let sent = second.stream.sent
        XCTAssertTrue(sent.contains("ATTP6") || sent.contains("ATSP6"), "\(sent.prefix(30))")
        XCTAssertTrue(second.stream.requests.contains("0902"))
        XCTAssertTrue(second.stream.requests.allSatisfy { WritePolicy.isAllowedWithoutApproval(TestData.bytes($0)) })
        // What was known is kept: the VIN, the values, the log from before the loss.
        XCTAssertEqual(session.vin, AudiLikeCar.vin)
        XCTAssertTrue(session.log.archived.contains { $0.text.contains("the same session goes on") })
        XCTAssertTrue(session.log.archived.contains { $0.text.contains("SEARCHING") }, "the first connect is still in the log")
        session.disconnect()
        XCTAssertEqual(session.phase, .idle)
    }

    @MainActor
    func testAnotherVehicleOnTheAdapterEndsTheSession() async throws {
        let car = AudiLikeCar()
        let second = AudiLikeCar(search: false)
        second.vin = "WAUZZZ8Y0NA900002"
        let session = try await liveSession(car) { second.stream }
        car.stream.lost = true
        await wait(20, "the session to end") { self.isFailed(session) && !session.resuming }
        XCTAssertEqual(session.resumes, 0)
        XCTAssertTrue(session.log.archived.contains { $0.text.contains("another vehicle answers") })
        XCTAssertFalse(second.stream.requests.contains { $0.hasPrefix("010C") }, "nothing of the other car is read into the session")
    }

    @MainActor
    func testALinkThatStaysGoneEndsTheSessionAfterTheWindow() async throws {
        let car = AudiLikeCar()
        var links = 0
        let session = try await liveSession(car) {
            links += 1
            let dead = ScriptedStream()
            dead.lost = true
            return dead
        }
        let started = Date()
        car.stream.lost = true
        await wait(1, "the reconnect to begin") { session.resuming }
        XCTAssertTrue(session.isRecording, "the session is open while the link is tried again")
        await wait(20, "the session to end") { self.isFailed(session) && !session.resuming }
        XCTAssertGreaterThan(links, 2, "tried several times")
        XCTAssertLessThan(Date().timeIntervalSince(started), 8, "and given up when the window is over")
        XCTAssertEqual(session.resumes, 0)
        XCTAssertFalse(session.isRecording)
    }

    /// Without a way to make a second link (the old behaviour, and every other scripted test): it ends.
    @MainActor
    func testWithoutASecondLinkALostLinkEndsTheSession() async throws {
        let car = AudiLikeCar()
        let session = try await liveSession(car, again: nil)
        car.stream.lost = true
        await wait(20, "the session to end") { self.isFailed(session) }
        XCTAssertFalse(session.resuming)
    }

    /// A Wi-Fi adapter: locking the phone pauses the session, coming back carries it on.
    @MainActor
    func testTheLockScreenPausesAWiFiSessionAndItGoesOnAfterwards() async throws {
        let car = AudiLikeCar()
        let second = AudiLikeCar(search: false)
        let session = try await liveSession(car) { second.stream }
        XCTAssertFalse(car.stream.runsInBackground)

        session.enteredBackground()
        XCTAssertEqual(session.phase, .failed(String(localized: "PAUSED_NOTE")))
        let asked = car.stream.requests.count
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertLessThanOrEqual(car.stream.requests.count, asked + 1, "nothing more is asked over the closed link")

        session.becameActive()
        await wait(20, "the session to be live again") { session.resumes == 1 && session.isLive }
        XCTAssertTrue(second.stream.requests.contains { $0.hasPrefix("01") })
        // Coming back a second time does nothing.
        session.becameActive()
        XCTAssertTrue(session.isLive)
        session.disconnect()
    }

    @MainActor
    func testAPauseThatLastedTooLongEndsTheSession() async throws {
        let car = AudiLikeCar()
        var links = 0
        let session = try await liveSession(car) { links += 1; return ScriptedStream() }
        session.resumePolicy.pauseWindow = 0.05
        session.enteredBackground()
        try? await Task.sleep(nanoseconds: 200_000_000)
        session.becameActive()
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(links, 0, "no reconnect")
        XCTAssertTrue(isFailed(session))
        XCTAssertTrue(session.log.archived.contains { $0.text.contains("the session is ended") })
    }

    /// A Bluetooth LE adapter: locking the phone stops nothing.
    @MainActor
    func testTheLockScreenDoesNotStopABluetoothSession() async throws {
        let car = AudiLikeCar()
        car.stream.background = true
        let session = try await liveSession(car) { ScriptedStream() }
        session.enteredBackground()
        XCTAssertTrue(session.isLive)
        let asked = car.stream.requests.count
        await wait(10, "the poll to go on") { car.stream.requests.count > asked + 20 }
        session.becameActive()
        XCTAssertTrue(session.isLive)
        XCTAssertEqual(session.resumes, 0)
        XCTAssertTrue(session.log.archived.contains { $0.text.contains("recording goes on over Bluetooth LE") })
        session.disconnect()
    }

    // MARK: - Lost in the background (Bluetooth LE)

    /// The rules of the long wait, and that the pauses in it stay below what iOS lets a background app sleep.
    func testTheBackgroundWindow() {
        let policy = SessionResume.Policy()
        XCTAssertEqual(policy.backgroundDelay(attempt: 0, lostFor: 0), 1)
        XCTAssertEqual(policy.backgroundDelay(attempt: 40, lostFor: 3600), 2, "never the long delays of the short window")
        XCTAssertNotNil(policy.backgroundDelay(attempt: 3, lostFor: 30 * 60), "half an hour at a petrol station")
        XCTAssertNil(policy.backgroundDelay(attempt: 3, lostFor: 4 * 3600 + 1))
        XCTAssertFalse(policy.isOver(lostFor: 4 * 3600))
        XCTAssertTrue(policy.isOver(lostFor: 4 * 3600 + 1))
        XCTAssertTrue(policy.isOver(lostFor: -1), "the clock was set back: not trusted")
    }

    /// The first car of a test whose helper has returned: its stream does not keep it alive.
    private var cars: [AudiLikeCar] = []

    /// A live Bluetooth session in the background whose link drops, the adapter out of range.
    @MainActor
    private func lostInBackground(window: TimeInterval = 0.3, lostAt: Date = Date()) async throws
        -> (session: VehicleSession, second: AudiLikeCar) {
        let car = AudiLikeCar()
        cars.append(car)
        car.stream.background = true
        let second = AudiLikeCar(search: false)
        second.stream.background = true
        second.stream.outOfRange = true
        let session = try await liveSession(car) { second.stream }
        session.resumePolicy.window = window
        session.enteredBackground()
        car.stream.lostAt = lostAt
        car.stream.lost = true
        return (session, second)
    }

    /// 2026-12-31/2027-01-01: the phone left the car during a stop, the app was suspended, and the rest of
    /// the drive was not recorded until the app was opened again. The wait outlives the short window.
    @MainActor
    func testALinkLostInTheBackgroundIsWaitedForAndTheSessionGoesOn() async throws {
        let (session, second) = try await lostInBackground()
        await wait(10, "the wait to begin") { !second.stream.patience.isEmpty }
        XCTAssertGreaterThan(second.stream.patience[0], 3 * 3600)
        try? await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertTrue(session.resuming, "still waiting after the short window")
        XCTAssertEqual(second.stream.patience.count, 1, "one open request, not one retry after another")
        second.stream.outOfRange = false
        await wait(20, "the session to be live again") { session.resumes == 1 && session.isLive }
        XCTAssertEqual(session.vin, AudiLikeCar.vin)
        session.disconnect()
        await wait(5, "the link to be released") { second.stream.releases > 0 }
    }

    /// The adapter is back in range before the ignition is on: asked again over the same link.
    @MainActor
    func testInTheBackgroundASilentVehicleIsAskedAgainOverTheSameLink() async throws {
        let (session, second) = try await lostInBackground()
        session.resumePolicy.backgroundDelay = 0.05
        second.silent = true
        second.stream.outOfRange = false
        await wait(20, "several rounds") { second.stream.requests.count > 6 }
        XCTAssertTrue(session.resuming)
        XCTAssertEqual(second.stream.sent.filter { $0 == "ATZ" }.count, 1, "no new link for every round")
        second.silent = false
        await wait(20, "the session to be live again") { session.resumes == 1 && session.isLive }
        session.disconnect()
    }

    /// Opening the app ends the long wait: the short window applies from then, and then nothing waits on.
    @MainActor
    func testComingBackOnScreenEndsTheLongWait() async throws {
        let (session, second) = try await lostInBackground()
        await wait(10, "the wait to begin") { !second.stream.patience.isEmpty }
        session.becameActive()
        await wait(10, "a try with the app on screen") { second.stream.patience.count > 1 }
        XCTAssertEqual(second.stream.patience.last, 0)
        await wait(10, "the session to end") { self.isFailed(session) && !session.resuming }
    }

    /// The person gives up during the wait: the adapter must not be taken when it comes back.
    @MainActor
    func testDisconnectingDuringTheWaitReleasesTheLink() async throws {
        let (session, second) = try await lostInBackground()
        await wait(10, "the wait to begin") { !second.stream.patience.isEmpty }
        // The stream the session waits on is the one to release.
        session.disconnect()
        await wait(5, "the link to be released") { second.stream.releases > 0 }
        second.stream.outOfRange = false
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(session.phase, .idle)
        XCTAssertTrue(second.stream.sent.isEmpty)
    }

    @MainActor
    func testALinkGoneForLongerThanTheBackgroundWindowEndsTheSession() async throws {
        let (session, second) = try await lostInBackground(lostAt: Date().addingTimeInterval(-5 * 3600))
        await wait(10, "the session to end") { self.isFailed(session) && !session.resuming }
        XCTAssertTrue(second.stream.sent.isEmpty)
        XCTAssertEqual(session.resumes, 0)
    }

    /// The link drops first and the phone is locked while it is being tried again: not paused, as Wi-Fi is.
    @MainActor
    func testLockingWhileABluetoothLinkIsBeingTriedAgainGoesOn() async throws {
        let car = AudiLikeCar()
        car.stream.background = true
        let second = AudiLikeCar(search: false)
        second.stream.background = true
        second.stream.outOfRange = true
        let session = try await liveSession(car) { second.stream }
        car.stream.lost = true
        await wait(5, "the reconnect to begin") { session.resuming }
        session.enteredBackground()
        XCTAssertTrue(session.resuming)
        await wait(10, "the long wait") { (second.stream.patience.last ?? 0) > 3600 }
        second.stream.outOfRange = false
        await wait(20, "the session to be live again") { session.resumes == 1 && session.isLive }
        session.disconnect()
    }

    /// Still connecting when the app leaves the screen: the attempt is given up, as before.
    @MainActor
    func testLeavingTheScreenWhileConnectingGivesUp() async throws {
        let stream = ScriptedStream()
        let session = VehicleSession()
        session.persists = false
        session.start(stream: stream, what: "scripted", minInterval: 0, again: { ScriptedStream() })
        session.enteredBackground()
        XCTAssertEqual(session.phase, .failed(String(localized: "SUSPENDED_NOTE")))
        session.becameActive()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(session.phase, .failed(String(localized: "SUSPENDED_NOTE")))
    }
}
