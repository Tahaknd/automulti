import XCTest
@testable import OpenCar

/// A session's in-memory part is written to disk before its payload is built, so a suspended or closed app
/// does not lose it; and what became of each share is kept, so a session that never arrived says why.
final class SharePendingTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("share-pending-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func capture(_ id: String) -> ShareCapture {
        ShareCapture(
            sessionID: id,
            lines: [.init(at: Date(timeIntervalSince1970: 100), dir: "tx", text: "0100")],
            linesDropped: 3, marks: [Date(timeIntervalSince1970: 120)],
            identity: ["elm_version": "ELM327 v1.5"], vin: "WAUZZZGYXRA000000",
            calibrationID: "CAL", calibrationVerification: nil,
            respondingECUs: ["7E8"], supportedPids: [0x0C, 0x0D], supportedMids: [],
            modules: [], moduleScanRan: true, startedAt: Date(timeIntervalSince1970: 90), endReason: "link lost")
    }

    func testACaptureSurvivesTheTripToDiskAndBack() throws {
        let pending = SharePending(directory: dir)
        let stored = capture("a").persistable(storedVIN: nil)
        try pending.save(stored)
        let back = try XCTUnwrap(pending.load("a"))
        XCTAssertEqual(back.sessionID, "a")
        XCTAssertEqual(back.lines.count, 1)
        XCTAssertEqual(back.lines.first?.text, "0100")
        XCTAssertEqual(back.linesDropped, 3)
        XCTAssertEqual(back.marks, [Date(timeIntervalSince1970: 120)])
        XCTAssertEqual(back.supportedPids, [0x0C, 0x0D])
        XCTAssertEqual(back.endReason, "link lost")
        // A scan ran and no module answered: stored as an empty list, not as "no scan".
        XCTAssertEqual(back.storedModules, [])
        XCTAssertFalse(back.fromStore)
        XCTAssertEqual(pending.pending().map(\.id), ["a"])
    }

    func testAFailedBuildIsCountedAndRemovingClearsTheCount() throws {
        let pending = SharePending(directory: dir)
        try pending.save(capture("b"))
        XCTAssertEqual(pending.recordFailure("b"), 1)
        XCTAssertEqual(pending.recordFailure("b"), 2)
        pending.remove("b")
        XCTAssertNil(pending.load("b"))
        XCTAssertTrue(pending.pending().isEmpty)
        try pending.save(capture("b"))
        XCTAssertEqual(pending.recordFailure("b"), 1)
    }

    func testPurgeEmptiesEverything() throws {
        let pending = SharePending(directory: dir)
        try pending.save(capture("c"))
        try pending.save(capture("d"))
        pending.purge()
        XCTAssertTrue(pending.pending().isEmpty)
    }

    func testAnIdCannotLeaveTheFolder() throws {
        let pending = SharePending(directory: dir)
        try pending.save(capture("../../x"))
        XCTAssertEqual(pending.pending().map(\.id), ["x"])
    }

    func testTheJournalKeepsTheLatestOutcomeAndOnlyTheLastFew() {
        let journal = ShareJournal(file: dir.appendingPathComponent("journal.json"))
        XCTAssertNil(journal.latest("s1"))
        journal.record("s1", .queued, now: 1)
        journal.record("S1", .sent, now: 2)
        XCTAssertEqual(journal.latest("s1")?.outcome, .sent)
        journal.record("s2", .failed, String(repeating: "x", count: 500), now: 3)
        XCTAssertEqual(journal.latest("s2")?.detail?.count, 200)
        for i in 0..<(ShareJournal.keep + 5) { journal.record("n\(i)", .queued, now: Double(10 + i)) }
        XCTAssertNil(journal.latest("s1"))
        XCTAssertNotNil(journal.latest("n\(ShareJournal.keep + 4)"))
        journal.clear()
        XCTAssertNil(journal.latest("n\(ShareJournal.keep + 4)"))
    }

    func testASessionSentAgainFromItsReportCarriesNoLiveParts() {
        let c = ShareCapture.fromStore(sessionID: "e", startedAt: Date(timeIntervalSince1970: 5))
        XCTAssertTrue(c.fromStore)
        XCTAssertTrue(c.lines.isEmpty)
        XCTAssertNil(c.attempt)
        XCTAssertFalse(c.moduleScanRan)
    }

    /// The module text is masked when the capture is written, because `VAGModuleResult` cannot go to disk
    /// and `build()` only ever sees the payload form. So the VIN it masks with has to be the one `build()`
    /// would have used — the vehicle's stored VIN first — and not merely the one the car answered with this
    /// session, which on a car whose VIN was read once and stored is nothing at all.
    func testAModuleIsMaskedWithTheStoredVINWhenTheCarDidNotSayItThisSession() throws {
        // Serial (characters 12-17): 123456.
        let c = Self.coded("b", vin: nil, coding: "12 34 123456 00")

        let withStored = try XCTUnwrap(c.persistable(storedVIN: "WAUZZZGYXRA123456").storedModules?.first)
        XCTAssertFalse(try XCTUnwrap(withStored.coding).contains("123456"),
                       "the stored VIN's serial is masked out of the module's coding")

        let without = try XCTUnwrap(c.persistable(storedVIN: nil).storedModules?.first)
        XCTAssertTrue(try XCTUnwrap(without.coding).contains("123456"),
                      "with no VIN to mask with there is nothing to find: this is what the stored VIN is for")
    }

    /// The VIN the car did report this session is masked too, the way `build()` passes it as `otherVIN`.
    func testTheSessionVINIsMaskedAsWellAsTheStoredOne() throws {
        let c = Self.coded("c", vin: "WAUZZZGYXRA999888", coding: "999888 and 123456")
        let m = try XCTUnwrap(c.persistable(storedVIN: "WAUZZZGYXRA123456").storedModules?.first)
        let coding = try XCTUnwrap(m.coding)
        XCTAssertFalse(coding.contains("999888"), "the VIN the car reported this session")
        XCTAssertFalse(coding.contains("123456"), "the VIN the database holds")
    }

    /// A capture of one module whose coding carries whatever the test wants to look for.
    private static func coded(_ id: String, vin: String?, coding: String) -> ShareCapture {
        let module = VAGModuleResult(
            req: "7E0", resp: "7E8", vagAddress: "01", friendlyName: "Engine", friendlyNameTR: "Motor",
            systemName: "ENGINE", partNumber: nil, software: nil, hardware: nil, vin: nil,
            coding: .bytes(coding), faults: [], faultsRead: true)
        return ShareCapture(
            sessionID: id, lines: [], marks: [], identity: [:], vin: vin,
            calibrationID: nil, calibrationVerification: nil,
            respondingECUs: [], supportedPids: [], supportedMids: [],
            modules: [module], moduleScanRan: true, startedAt: Date(timeIntervalSince1970: 90))
    }

    func testACheckpointCopyIsAdoptedUnlessItsSessionIsOpenOrAlreadyHandled() throws {
        let pending = SharePending(directory: dir.appendingPathComponent("pending"))
        try pending.saveCheckpoint(capture("open"))
        try pending.saveCheckpoint(capture("killed"))
        try pending.saveCheckpoint(capture("ended"))
        XCTAssertTrue(pending.holds("killed"))
        XCTAssertTrue(pending.pending().isEmpty)
        let moved = pending.adoptCheckpoints(except: "OPEN", skip: { $0 == "ended" })
        XCTAssertEqual(moved, ["killed"])
        XCTAssertEqual(pending.pending().map(\.id), ["killed"])
        XCTAssertEqual(pending.load("killed")?.lines.first?.text, "0100")
        // The open session's copy stays where it is; the stale one is gone.
        XCTAssertTrue(pending.holds("open"))
        XCTAssertFalse(pending.holds("ended"))
        pending.removeCheckpoint("open")
        XCTAssertFalse(pending.holds("open"))
    }

    func testAnUnsharedClosedSessionIsPickedUpAndNothingElse() throws {
        let path = dir.appendingPathComponent("db.sqlite").path
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = Database(path: path)
        try db.open()
        defer { db.close() }
        _ = try db.run("INSERT INTO vehicles (id, created_at, updated_at, manufacturer, model) VALUES ('v', 0, 0, 'Audi', 'A3')")
        func session(_ id: String, start: Double, end: Double?, source: String = "vehicle") throws {
            _ = try db.run("INSERT INTO diagnostic_sessions (id, vehicle_id, started_at, ended_at, data_source) VALUES (?, 'v', ?, ?, ?)",
                           [.text(id), .real(start), end.map { .real($0) } ?? .null, .text(source)])
        }
        let now = 10_000_000.0
        try session("lost", start: now - 3600, end: now - 3000)          // ended by a checkpoint, never shared
        try session("shared", start: now - 3500, end: now - 3400)        // has a journal entry
        try session("running", start: now - 100, end: now - 50)          // the open session
        try session("waiting", start: now - 2000, end: now - 1900)       // a pending copy exists
        try session("old", start: now - 8 * 86400, end: now - 8 * 86400 + 60)
        try session("before", start: now - 7200, end: now - 7100)        // before sharing was turned on
        try session("sim", start: now - 1000, end: now - 900, source: "simulator")
        try session("open-no-end", start: now - 500, end: nil)

        let pending = SharePending(directory: dir.appendingPathComponent("pending"))
        try pending.save(capture("waiting"))
        let queue = ShareQueue(directory: dir.appendingPathComponent("queue"))
        let journal = ShareJournal(file: dir.appendingPathComponent("journal.json"))
        journal.record("shared", .sent, now: now - 3300)

        let wasOn = ShareSettings.enabled, wasSince = ShareSettings.enabledSince
        defer { ShareSettings.enabled = wasOn; ShareSettings.enabledSince = wasSince }
        ShareSettings.enabled = true
        ShareSettings.enabledSince = now - 5000

        DataSharing.recoverUnshared(openSession: "RUNNING", installID: "i", client: .init(appVersion: "t", osVersion: "t", locale: "tr"),
                                    queue: queue, pending: pending, journal: journal, now: now, database: db)
        XCTAssertNotNil(journal.latest("lost"))
        for id in ["running", "waiting", "old", "before", "sim", "open-no-end"] { XCTAssertNil(journal.latest(id)) }
        XCTAssertEqual(journal.latest("shared")?.outcome, .sent)
    }

    /// On by default, but nothing may go before the notice was shown; the person's own choice always wins.
    func testSharingIsOnByDefaultButWaitsForTheNotice() {
        let d = UserDefaults.standard, keys = ["share.enabled", "share.noticesShown"]
        let was = keys.map { d.object(forKey: $0) }
        defer { for (k, v) in zip(keys, was) { d.set(v, forKey: k) } }
        keys.forEach { d.removeObject(forKey: $0) }

        XCTAssertTrue(ShareSettings.enabled)
        XCTAssertFalse(ShareSettings.maySend)
        ShareSettings.noticesShown = 1
        XCTAssertTrue(ShareSettings.maySend)
        ShareSettings.enabled = false
        XCTAssertFalse(ShareSettings.maySend)
        ShareSettings.noticesShown = 0
        ShareSettings.enabled = true
        XCTAssertTrue(ShareSettings.maySend)
    }

    /// The gate the notice is supposed to be. A session going live is not someone having been told: the app
    /// records a drive with the phone locked, so the live screen may never be looked at. Asking whether to
    /// show the box must therefore change nothing; only drawing it may.
    @MainActor
    func testAskingWhetherToShowTheNoticeDoesNotOpenTheGate() {
        let d = UserDefaults.standard, keys = ["share.enabled", "share.noticesShown", "share.enabledSince"]
        let was = keys.map { d.object(forKey: $0) }
        defer { for (k, v) in zip(keys, was) { d.set(v, forKey: k) } }
        keys.forEach { d.removeObject(forKey: $0) }

        XCTAssertTrue(DataSharing.shared.noticeForNewSession(), "on by default, never asked: show it")
        XCTAssertEqual(ShareSettings.noticesShown, 0, "asking is not telling")
        XCTAssertFalse(ShareSettings.maySend, "a session nobody was told about cannot be sent or queued")
        XCTAssertNil(ShareSettings.enabledSince)

        DataSharing.shared.noticeWasShown()
        XCTAssertEqual(ShareSettings.noticesShown, 1)
        XCTAssertTrue(ShareSettings.maySend)
        XCTAssertNotNil(ShareSettings.enabledSince, "and sessions older than the notice stay out")
    }

    /// Tests never reach the live server, however they are run (2027-01-02: 22 made-up sessions did).
    func testTestsAreKeptOffTheLiveServer() async {
        XCTAssertFalse(LiveServer.isReachable)
        XCTAssertTrue(LiveServer.allows(bundleID: "com.example.app", environment: ["HOME": "/"], testsLoaded: false), "the app itself")
        XCTAssertFalse(LiveServer.allows(bundleID: "com.example.app", environment: [:], testsLoaded: true), "hosted by the app")
        XCTAssertFalse(LiveServer.allows(
            bundleID: "com.example.app", environment: ["XCTestConfigurationFilePath": "/x"], testsLoaded: false), "before XCTest is loaded")
        XCTAssertFalse(LiveServer.allows(bundleID: nil, environment: [:], testsLoaded: false), "a program built with swiftc")
    }
}
