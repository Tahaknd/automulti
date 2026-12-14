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
        let stored = capture("a").persistable()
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
}
