import XCTest
@testable import OpenCar

final class ClutchHealthTests: XCTestCase {
    private func value(_ n: Double, _ unit: String? = nil) -> BrandRead.Outcome {
        .values([DataDecode.Value(key: "f", number: n, text: nil, unit: unit, label: nil, flags: nil)])
    }

    func testEveryRowIsInTheGearboxFileAndOneRunReadsThemAll() throws {
        XCTAssertTrue(ClutchHealth.keys.count <= BrandRun.cap)
        XCTAssertEqual(Set(ClutchHealth.keys).count, ClutchHealth.keys.count)
        let module = try XCTUnwrap(DataPackage.bundled.brandModule(id: ClutchHealth.moduleID))
        for key in ClutchHealth.keys {
            let p = try XCTUnwrap(module.parameter(key))
            XCTAssertEqual(p.ecu, ClutchHealth.ecu)
            XCTAssertEqual(p.service, "22")
        }
    }

    func testAReadingKeepsWhatAnsweredAndNothingMeansNoReading() {
        XCTAssertNil(ClutchHealth.reading(from: [:], at: Date()))
        let row = ClutchHealth.rows[0]
        let r = ClutchHealth.reading(from: [row.key: value(12.34, "mm"), ClutchHealth.rows[1].key: .refused(0x31)],
                                     at: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(r?.values[row.did], 12.34)
        XCTAssertEqual(r?.units[row.did], "mm")
        XCTAssertEqual(r?.missing.count, ClutchHealth.rows.count - 1)
    }

    func testNotesSayOnlyWhatTheCountersSay() {
        let at = Date(timeIntervalSince1970: 0)
        let clean = ClutchHealth.Reading(at: at, values: ["2210CC": 0, "2210ED": 0, "223881": 0, "22387F": 0])
        let first = ClutchHealth.notes(clean, previous: nil).map(\.key)
        XCTAssertEqual(first, ["CLUTCH_NOTE_CLEAN", "CLUTCH_NOTE_FIRST"])

        let worse = ClutchHealth.Reading(at: at, values: ["2210CC": 2, "2210ED": 0, "223881": 1, "22387F": 3])
        let notes = ClutchHealth.notes(worse, previous: clean)
        XCTAssertEqual(notes.map(\.key), ["CLUTCH_NOTE_FAILED", "CLUTCH_NOTE_OVERHEAT", "CLUTCH_NOTE_HEAT_WARNINGS",
                                         "CLUTCH_NOTE_ROSE", "CLUTCH_NOTE_COMPARE"])
        XCTAssertEqual(notes[0].args, ["2"])
        XCTAssertEqual(notes[3].args, ["6"])

        // Nothing about counters when the gearbox gave none of them.
        let positions = ClutchHealth.Reading(at: at, values: ["2238FF": 10])
        XCTAssertEqual(ClutchHealth.notes(positions, previous: nil).map(\.key), ["CLUTCH_NOTE_FIRST"])
    }

    func testChangeIsAgainstThePreviousReadingAndNeverForATemperature() {
        let at = Date(timeIntervalSince1970: 0)
        let a = ClutchHealth.Reading(at: at, values: ["2238FF": 10.5, "22102B": 40])
        let b = ClutchHealth.Reading(at: at, values: ["2238FF": 10.75, "22102B": 90])
        let pos = ClutchHealth.rows.first { $0.did == "2238FF" }!
        let temp = ClutchHealth.rows.first { $0.did == "22102B" }!
        XCTAssertEqual(ClutchHealth.change(pos, b, previous: a), 0.25)
        XCTAssertNil(ClutchHealth.change(pos, b, previous: nil))
        XCTAssertNil(ClutchHealth.change(temp, b, previous: a))
        XCTAssertEqual(ClutchHealth.change(pos, a, previous: a), 0)
        XCTAssertEqual(ClutchHealth.format(3), "3")
        XCTAssertEqual(ClutchHealth.format(0.25), "0.25")
        XCTAssertEqual(ClutchHealth.format(-1.5), "-1.5")
    }

    func testReadingsAreKeptPerCarNewestLast() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clutch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClutchHealthStore(directory: dir)
        XCTAssertTrue(store.readings(vin: "WAUZZZGYXRA000001").isEmpty)
        for n in 0..<(ClutchHealthStore.keep + 2) {
            store.add(ClutchHealth.Reading(at: Date(timeIntervalSince1970: Double(n)), values: ["2238FF": Double(n)]),
                      vin: "WAUZZZGYXRA000001")
        }
        store.add(ClutchHealth.Reading(at: Date(timeIntervalSince1970: 0), values: [:]), vin: "../other")
        let mine = store.readings(vin: "wauzzzgyxra000001")
        XCTAssertEqual(mine.count, ClutchHealthStore.keep)
        XCTAssertEqual(mine.last?.values["2238FF"], Double(ClutchHealthStore.keep + 1))
        XCTAssertEqual(store.readings(vin: "../other").count, 1)
    }
}
