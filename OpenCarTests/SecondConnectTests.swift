import XCTest
@testable import OpenCar

/// Finding F4 of the Audi A3 8Y sessions of 2026-12-11: with app 1.3 the adapter's own protocol search
/// took 7.8 s on every connect. The protocol an adapter's last vehicle used is remembered from the recorded
/// sessions (`ProtocolMemory`) and tried first; this replays two connects of one adapter to one car.
final class SecondConnectTests: XCTestCase {
    @MainActor
    func testTheSecondConnectSkipsTheSearch() async throws {
        _ = TestData.package
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("second-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = Database(path: folder.appendingPathComponent("t.db").path)
        try db.open()
        defer { db.close() }
        try db.run("PRAGMA foreign_keys=OFF")
        let store = SessionStore(database: db)
        let thisAdapter = ["ble_id": "TEST-ADAPTER-1"]

        // First connect: nothing is remembered, the adapter searches (SEARCHING... on the first request).
        XCTAssertNil(ProtocolMemory.pick(sessions: store.recentIdentities(), adapter: thisAdapter))
        let first = AudiLikeCar(search: true)
        let a = Elm327Adapter(stream: first.stream, log: TrafficLog(), minInterval: 0)
        try await a.openAdapter()
        try await a.detectVehicle(remembered: nil)
        var identity = await a.currentIdentity()
        XCTAssertEqual(identity["protocol_search"], "automatic")
        XCTAssertEqual(identity["protocol_id"], "6")
        XCTAssertTrue(first.stream.sent.contains("ATSP0"))
        try store.begin(vehicleID: "car-1", dataSource: "vehicle", transport: "BLE", proto: "ISO 15765-4 (CAN 11/500)",
                        identity: identity.merging(thisAdapter) { a, _ in a })
        store.end()

        // Second connect of the same adapter: the protocol is said, and the first request is answered.
        let remembered = try XCTUnwrap(ProtocolMemory.pick(sessions: store.recentIdentities(), adapter: thisAdapter))
        XCTAssertEqual(remembered, ProtocolMemory.Remembered(vehicleID: "car-1", protocolID: "6"))
        let second = AudiLikeCar(search: false)
        let b = Elm327Adapter(stream: second.stream, log: TrafficLog(), minInterval: 0)
        try await b.openAdapter()
        try await b.detectVehicle(remembered: remembered.protocolID)
        identity = await b.currentIdentity()
        XCTAssertEqual(identity["protocol_search"], "remembered")
        XCTAssertEqual(identity["protocol_memory"], "hit")
        XCTAssertEqual(identity["protocol_id"], "6")
        let sent = second.stream.sent
        XCTAssertTrue(sent.contains("ATTP6"))
        // (The adapter's set-up puts it on automatic before the vehicle is looked for; what counts is that
        // nothing is searched or tried once the remembered protocol has been said.)
        let said = try XCTUnwrap(sent.firstIndex(of: "ATTP6"))
        XCTAssertFalse(sent[(said + 1)...].contains { $0.hasPrefix("ATSP") || $0.hasPrefix("ATTP") }, "no search, no other protocol")
        XCTAssertFalse(sent[(said + 1)...].contains("ATDPN"), "the adapter is not asked what it found: nothing was searched")
        XCTAssertEqual(second.stream.requests.filter { $0 == "0100" }.count, 1, "one request finds the car")
        // Between the protocol being said and the car's answer there is one request and no other protocol:
        // on the adapter of those sessions (33 ms a command, 63 ms an answer) well under a second, where
        // the search took 7.8 s.
        let tp = try XCTUnwrap(sent.firstIndex(of: "ATTP6"))
        let found = try XCTUnwrap(sent.firstIndex(of: "0100"))
        XCTAssertLessThanOrEqual(found - tp, 6, "\(sent[tp...found])")

        // Another adapter has no memory of this car.
        XCTAssertNil(ProtocolMemory.pick(sessions: store.recentIdentities(), adapter: ["ble_id": "TEST-ADAPTER-2"]))
    }
}
