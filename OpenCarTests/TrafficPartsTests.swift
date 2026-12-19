import XCTest
@testable import OpenCar

/// Share v4: every line of a contact goes to disk as it happens and is sent, whole and scrubbed, in parts
/// after the session; the values read from the car travel with the session and show in its report.
final class TrafficPartsTests: XCTestCase {
    private var dir: URL!
    private var wasEnabled = false

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("traffic-parts-\(UUID().uuidString)")
        wasEnabled = ShareSettings.enabled
        ShareSettings.enabled = true
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        ShareSettings.enabled = wasEnabled
        super.tearDown()
    }

    private var spoolDir: URL { dir.appendingPathComponent("traffic") }

    private func spool(_ lines: Int, name: String = "contact") throws -> TrafficSpool {
        let s = try XCTUnwrap(TrafficSpool(name: name, directory: spoolDir))
        for i in 0..<lines {
            s.append(at: Date(timeIntervalSince1970: 1_000 + Double(i)), dir: i % 2 == 0 ? "tx" : "rx",
                     text: i == 3 ? "link up: IOS-Vlink 11:22:33:44:55:66" : "01 0C \"\(i)\"")
        }
        return s
    }

    func testTheSpoolKeepsEveryLineAndFollowsTheSessionsName() throws {
        let s = try spool(1000)
        s.rename(to: "AAAA-session")
        s.append(at: Date(timeIntervalSince1970: 5_000), dir: "info", text: "after the rename")
        s.close()
        XCTAssertFalse(TrafficSpool.exists("contact", directory: spoolDir))
        XCTAssertTrue(TrafficSpool.exists("aaaa-session", directory: spoolDir))
        var count = 0, chunks = 0
        try TrafficSpool.chunks(of: TrafficSpool.url(for: "AAAA-session", directory: spoolDir), count: 300) { lines in
            count += lines.count
            chunks += 1
        }
        XCTAssertEqual(count, 1001, "every line, none cut from the middle")
        XCTAssertEqual(chunks, 4)
    }

    func testPartsAreCutScrubbedAndSentAfterTheSession() async throws {
        try spool(1000).close()
        let parts = TrafficParts(directory: dir.appendingPathComponent("parts"))
        var scrubbed: [[SharePayload.TrafficLine]] = []
        let n = try parts.store("s1", spool: "contact", vin: "WAUZZZGYXRA000000", spoolDirectory: spoolDir,
                                linesPerPart: 400, scrub: { lines in
            let out = lines.map { var l = $0; l.text = CapturePack.scrubIdentifiers(l.text, names: []); return l }
            scrubbed.append(out)
            return out
        })
        XCTAssertEqual(n, 3)
        XCTAssertEqual(parts.meta("s1")?.of, 3)
        XCTAssertEqual(parts.waiting("s1"), [0, 1, 2])
        XCTAssertEqual(scrubbed.map(\.count), [400, 400, 200])
        XCTAssertGreaterThan(parts.part("s1", 0)?.count ?? 0, 100)
        let first = scrubbed[0]
        XCTAssertEqual(first[3].text, "link up: IOS-Vlink [mac]")
        XCTAssertEqual(first[5].text, "01 0C \"5\"", "quotes survive the JSON round trip")

        let queue = ShareQueue(directory: dir.appendingPathComponent("queue"))
        let journal = ShareJournal(file: dir.appendingPathComponent("journal.json"))
        actor Server {
            var answers: [Int?]
            var seen: [(String, Int, Int, String?)] = []
            init(_ a: [Int?]) { answers = a }
            func answer(_ id: String, _ n: Int, _ of: Int, _ vin: String?) -> Int? {
                seen.append((id, n, of, vin))
                return answers.isEmpty ? 201 : answers.removeFirst()
            }
        }
        // The session is not on the server yet (404): nothing is removed, the next pass goes on.
        let server = Server([404])
        let uploader = ShareUploader(queue: queue, journal: journal, send: { _ in (201, nil) }, parts: parts,
                                     sendPart: { id, n, of, vin, _ in await server.answer(id, n, of, vin) })
        await uploader.flush()
        XCTAssertEqual(parts.waiting("s1"), [0, 1, 2])
        await uploader.flush()
        XCTAssertTrue(parts.sessions().isEmpty)
        let seen = await server.seen
        XCTAssertEqual(seen.map(\.1), [0, 0, 1, 2])
        XCTAssertEqual(seen.first?.2, 3)
        XCTAssertEqual(seen.first?.3, "WAUZZZGYXRA000000")
        XCTAssertEqual(journal.latest("s1")?.outcome, .sent)
    }

    func testPartsWaitWhileTheSessionItselfIsStillQueued() async throws {
        try spool(10).close()
        let parts = TrafficParts(directory: dir.appendingPathComponent("parts"))
        let sid = UUID().uuidString.lowercased()
        try parts.store(sid, spool: "contact", vin: nil, spoolDirectory: spoolDir, scrub: { $0 })
        let queue = ShareQueue(directory: dir.appendingPathComponent("queue"))
        var p = SharePayload(
            installID: UUID().uuidString, sessionID: sid, client: .init(appVersion: "1", osVersion: "1", locale: "tr"),
            session: .init(startedAt: "2026-12-18T10:00:00Z", dataSource: "vehicle"), adapter: .init(),
            vehicle: .init(calibrationIDs: [], cvns: []),
            ecus: [], capabilities: [], dtcs: [], samples: [], events: [], traffic: [])
        p.trafficParts = 1
        p.readings = [.init(kind: "clutch_health", at: "2026-12-18T10:01:00.000Z", module: "vag/obdb_vag_transmission",
                            ecu: "7E1", values: [.init(key: "k", value: 4.2, unit: "mm")], notes: nil)]
        let body = String(data: try ShareEncoding.encoder().encode(p), encoding: .utf8) ?? ""
        XCTAssertTrue(body.contains("\"traffic_parts\":1"))
        XCTAssertTrue(body.contains("\"readings\":[{"))
        try queue.enqueue(p)
        let journal = ShareJournal(file: dir.appendingPathComponent("journal.json"))
        // The session gets no answer: its parts must not be tried before it.
        actor Count { var n = 0; func hit() { n += 1 } }
        let count = Count()
        let uploader = ShareUploader(queue: queue, journal: journal, send: { _ in (nil, nil) }, parts: parts,
                                     sendPart: { _, _, _, _, _ in await count.hit(); return 201 })
        await uploader.flush()
        let hits = await count.n
        XCTAssertEqual(hits, 0)
        XCTAssertEqual(parts.waiting(sid), [0])
        XCTAssertEqual(queue.pending(), [sid])
    }

    func testReadingsAreKeptPerSession() {
        let store = SessionReadings(directory: dir.appendingPathComponent("readings"))
        XCTAssertTrue(store.readings("x").isEmpty)
        store.add(.init(kind: "brand_read", at: "t", module: "m", ecu: nil, values: [], notes: nil), session: "x")
        store.add(.init(kind: "module_scan", at: "t", module: nil, ecu: nil, values: [], notes: nil), session: "x")
        XCTAssertEqual(store.readings("x").map(\.kind), ["brand_read", "module_scan"])
        XCTAssertTrue(store.readings("y").isEmpty)
        store.remove("x")
        XCTAssertTrue(store.readings("x").isEmpty)
    }

    func testAClutchReadingCarriesEveryRowAndItsNotes() {
        let r = ClutchHealth.Reading(at: Date(timeIntervalSince1970: 1_000), values: ["2238FF": 4.2, "2210CC": 2],
                                     units: ["2238FF": "mm"], missing: ["221062"])
        let reading = ReadingBuilder.clutch(r, previous: nil)
        XCTAssertEqual(reading.kind, "clutch_health")
        XCTAssertEqual(reading.values.count, ClutchHealth.rows.count)
        let pos = reading.values.first { $0.request == "2238FF" }
        XCTAssertEqual(pos?.value, 4.2)
        XCTAssertEqual(pos?.unit, "mm")
        XCTAssertEqual(reading.values.first { $0.request == "221062" }?.error, "no value")
        XCTAssertFalse((reading.notes ?? []).isEmpty)
    }
}
