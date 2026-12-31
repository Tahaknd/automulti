import XCTest
@testable import OpenCar

/// Notes on BMW units: the package's vectors (`vectors/brand_units.json`), the same ones the desktop's
/// `tests/test_bmw_units.py` runs through the reference matcher.
final class BMWUnitsTests: XCTestCase {
    func testGoldenVectors() throws {
        let units = try XCTUnwrap(TestData.package.bmwUnits)
        let url = TestData.vectorRoot.appendingPathComponent("vectors/brand_units.json")
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let vectors = try XCTUnwrap(doc["vectors"] as? [[String: Any]])
        XCTAssertFalse(vectors.isEmpty)
        for v in vectors {
            let note = v["note"] as? String ?? "?"
            let r = units.resolve(address: v["address"] as? String ?? "", candidates: v["candidates"] as? [String] ?? [],
                                  choice: v["choice"] as? String)
            let expect = try XCTUnwrap(v["expect"] as? [String: Any], note)
            XCTAssertEqual(r.status.rawValue, expect["status"] as? String, note)
            XCTAssertEqual(r.units.map(\.key), expect["units"] as? [String], note)
            XCTAssertEqual(r.variants, expect["variants"] as? [String], note)
            XCTAssertEqual(r.question?.key, expect["question"] as? String, note)
        }
    }

    func testHeadUnitCarriesFactsSettingsAndCars() throws {
        let units = try XCTUnwrap(TestData.package.bmwUnits)
        let unit = try XCTUnwrap(units.resolve(address: "63", candidates: ["HU_ENTRYNAV2"]).units.first)
        XCTAssertFalse(unit.facts.isEmpty)
        XCTAssertEqual(unit.settings.first?.names, ["A4A", "A4A_REMOTE_APPS", "REMOTE_HMI"])
        XCTAssertTrue(unit.cars.contains { $0.model.hasPrefix("F20") && $0.software == "202402191339" })
    }
}
