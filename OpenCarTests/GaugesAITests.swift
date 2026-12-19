import XCTest
@testable import OpenCar

/// Gauges, fault-code severity (the desktop engine's `dtc_severity_rules.json`) and the AI Mekanik request.
final class GaugesAITests: XCTestCase {
    func testSeverityRules() {
        XCTAssertEqual(DTCSeverity.of("P0301").level, .critical)
        XCTAssertEqual(DTCSeverity.of("P0456").level, .info)
        XCTAssertEqual(DTCSeverity.of("B0012").level, .critical)
        XCTAssertEqual(DTCSeverity.of("C1234-11").level, .warning)
        XCTAssertEqual(DTCSeverity.of("P0A1F").system, "hybrid_high_voltage")
        XCTAssertEqual(DTCSeverity.of("P1234").level, .unrated)
        XCTAssertEqual(DTCSeverity.searchURL(code: "P0420-00", make: "Renault")?.absoluteString,
                       "https://www.google.com/search?q=P0420%20Renault")
    }

    func testGaugeLevelsAndBoost() {
        let coolant = Gauges.dials[2]
        XCTAssertEqual(Gauges.level(90, coolant), .normal)
        XCTAssertEqual(Gauges.level(110, coolant), .warning)
        XCTAssertEqual(Gauges.level(50, coolant), .warning)
        XCTAssertEqual(Gauges.level(120, coolant), .critical)
        XCTAssertEqual(Gauges.level(nil, coolant), .unknown)
        XCTAssertEqual(Gauges.boost(map: 200, baro: 100)!, 1, accuracy: 1e-9)
        XCTAssertEqual(Gauges.stats([10, 20, 30], last: 2), Gauges.Stats(min: 20, max: 30, avg: 25, now: 30, last: [20, 30]))
    }

    func testHistoryCountsEachReadingOnce() {
        var h = Gauges.History(capacity: 2)
        let t = Date()
        h.add("rpm", 1, at: t); h.add("rpm", 1, at: t); h.add("rpm", 2, at: t + 1); h.add("rpm", 3, at: t + 2)
        XCTAssertEqual(h.series("rpm"), [2, 3])
    }

    func testAIRequestTrimsAndNeverCarriesIds() throws {
        let long = String(repeating: "a", count: 5000)
        let req = AIMechanic.request(lang: "xx", messages: (0..<25).map { _ in .init(role: .user, content: long) },
                                     context: .init(vehicle: .init(make: "VW")))
        XCTAssertEqual(req.lang, "tr")
        XCTAssertEqual(req.messages.count, 20)
        XCTAssertEqual(req.messages[0].content.count, 4000)
        let body = String(data: try JSONEncoder().encode(req), encoding: .utf8)!
        XCTAssertFalse(body.contains("\"id\""))
        XCTAssertTrue(body.contains("\"app\":\"ios\""))
        XCTAssertEqual(AIMechanic.decode(status: 200, data: Data(#"{"ok":true,"reply":"Bak"}"#.utf8)), .success("Bak"))
        XCTAssertEqual(AIMechanic.decode(status: 503, data: Data(#"{"ok":false,"error":"cap"}"#.utf8)), .failure(.http(503, "cap")))
    }
}
