import XCTest
@testable import OpenCar

final class ZEVBatteryTests: XCTestCase {
    func testLayoutKeepsAFixedOrderAndShowsOnlyWhatIsReported() {
        let all: Set<String> = ["soc", "battery_soh", "hvess_voltage", "hvess_current", "hev_batt_cell_voltage_min",
                                "hev_batt_cell_voltage_max", "hev_batt_cell_temp_min", "hev_batt_cell_temp_max",
                                "hev_batt_cell_temp_avg", "hev_batt_coolant_temp", "rpm"]
        XCTAssertEqual(ZEVBattery.layout(present: all, socKey: "soc").map(\.slot), ZEVBattery.Slot.allCases)
        let few = ZEVBattery.layout(present: ["soc", "hvess_voltage", "hev_batt_cell_temp_max"], socKey: "soc")
        XCTAssertEqual(few.map(\.slot), [.stateOfCharge, .voltage, .tempMax], "no current: no power either")
        XCTAssertEqual(ZEVBattery.layout(present: ["rpm"], socKey: "soc").count, 0)
    }

    /// Power needs voltage and current from the same PID pair; PID 9A stands in where B5 / B6 are absent.
    func testPowerComesFromOneSourcePair() {
        XCTAssertEqual(ZEVBattery.powerKW(voltage: 400, current: 50), 20, accuracy: 1e-9)
        XCTAssertEqual(ZEVBattery.powerKW(voltage: 400, current: -25), -10, accuracy: 1e-9, "the sign is the vehicle's")
        let mixed: Set<String> = ["hvess_voltage", "hev_battery_current"]
        XCTAssertNil(ZEVBattery.powerSource(present: mixed, socKey: "soc"))
        XCTAssertFalse(ZEVBattery.layout(present: mixed, socKey: "soc").contains { $0.slot == .power })
        let hybrid = ZEVBattery.powerSource(present: ["hev_battery_voltage", "hev_battery_current"], socKey: "soc")
        XCTAssertEqual(hybrid?.voltage, "hev_battery_voltage")
        XCTAssertEqual(hybrid?.current, "hev_battery_current")
    }

    /// The keys are those of the package's Mode 01 fields, and the paced PIDs are announced as pollable.
    func testKeysAndPidsExistInThePackage() {
        _ = TestData.package
        let keys = Set(Signals.pollable.map(\.key))
        for slot in ZEVBattery.Slot.allCases where slot != .stateOfCharge {
            for key in ZEVBattery.keys(slot, socKey: "") { XCTAssertTrue(keys.contains(key), key) }
        }
        let pids = Set(Signals.pollable.compactMap(\.pid))
        XCTAssertTrue(ZEVBattery.pids.isSubset(of: pids))
        XCTAssertEqual(ZEVBattery.interval(pid: 0xB6), 1)
        XCTAssertEqual(ZEVBattery.interval(pid: 0xB7), 5)
        XCTAssertNil(ZEVBattery.interval(pid: 0x0D))
    }
}
