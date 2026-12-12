import XCTest
@testable import OpenCar

final class SupportedValuesTests: XCTestCase {
    private func reading(_ key: String, _ value: Double, ecu: String = "7E8", label: String? = nil) -> Reading {
        let s = Signals.byKey[key]
        return Reading(key: key, name: s?.name ?? key, value: value, unit: s?.unit ?? "", ecu: ecu, at: Date(), label: label)
    }

    private func key(_ pid: UInt8) -> String { Signals.pollable.first { $0.pid == pid }!.key }

    func testEveryAnnouncedPidIsARowAndASilentOneReadsAsADash() {
        _ = TestData.package
        var support = SupportMap()
        support.add(ecu: "7E8", [0x01, 0x05, 0x0C, 0x0D, 0x20, 0x40, 0x5B, 0xB6, 0xFE])
        support.add(ecu: "7E9", [0x0D])
        let rows = SupportedValues.rows(support: support, readings: [
            reading(key(0x0C), 812.5),
            reading(key(0x05), .nan),            // the ECU answered "not available"
        ])

        XCTAssertEqual(rows.map(\.pid), [0x01, 0x05, 0x0C, 0x0D, 0x5B, 0xB6, 0xFE], "PID order, no support bitmaps")
        let byPid = Dictionary(uniqueKeysWithValues: rows.map { ($0.pid, $0) })

        XCTAssertEqual(byPid[0x0C]?.values.first?.text, "812.5")
        XCTAssertEqual(byPid[0x0C]?.identifier, "01 0C")
        XCTAssertEqual(byPid[0x05]?.values.first?.text, "–", "not available is a dash, never zero")
        XCTAssertEqual(byPid[0x0D]?.values.first?.text, "–", "announced, not answered yet")
        XCTAssertEqual(byPid[0x0D]?.ecus, ["7E8", "7E9"])
        XCTAssertNil(byPid[0x0D]?.note)

        // A PID with several fields has one value per field, each with its own dash.
        XCTAssertGreaterThan(byPid[0xB6]?.values.count ?? 0, 1)
        XCTAssertTrue(byPid[0xB6]?.values.allSatisfy { $0.text == "–" } ?? false)

        // Read once and shown elsewhere; and one the package does not describe at all.
        XCTAssertEqual(byPid[0x01]?.note, .elsewhere)
        XCTAssertEqual(byPid[0x01]?.values, [])
        XCTAssertFalse(byPid[0x01]?.name.isEmpty ?? true)
        XCTAssertEqual(byPid[0xFE]?.note, .unknown)
        XCTAssertEqual(byPid[0xFE]?.name, "")

        XCTAssertEqual(SupportedValues.reporting(rows), 1)
    }

    func testAnEnumeratedValueReadsAsItsTextAndAUDSCarShowsTheDataIdentifier() {
        _ = TestData.package
        var support = SupportMap()
        support.add(ecu: "7E8", [0x0D, 0x5B])
        let rows = SupportedValues.rows(support: support, readings: [reading(key(0x0D), 0, label: "standing")], uds: true)
        XCTAssertEqual(rows.map(\.identifier), ["22 F40D", "22 F45B"])
        XCTAssertEqual(rows[0].values.first?.text, "standing")
        XCTAssertEqual(rows[1].values.first?.text, "–")
    }

    /// Every PID the package describes has a live signal, is read elsewhere, or is named as not read: nothing
    /// the vehicle can announce from the package falls through without a name.
    func testEveryPackagePidHasANameInTheList() {
        let package = TestData.package
        var support = SupportMap()
        support.add(ecu: "7E8", Set(package.pids.map(\.id)))
        let rows = SupportedValues.rows(support: support, readings: [])
        XCTAssertEqual(rows.count, package.pids.count - 8, "all but the eight bitmap PIDs")
        XCTAssertTrue(rows.allSatisfy { !$0.name.isEmpty && $0.note != .unknown })
        XCTAssertEqual(Set(rows.filter { $0.note == .elsewhere }.map(\.pid)), SupportedValues.readElsewhere)
        XCTAssertEqual(Set(rows.filter { $0.note == .notRead }.map(\.pid)), [0x7D, 0x7E], "the two NTE status PIDs are flags this app does not show yet")
    }
}
