import XCTest
@testable import OpenCar

final class SessionCompareTests: XCTestCase {
    private func s(_ key: String, _ mean: Double, _ lo: Double, _ hi: Double, n: Int = 10) -> ReportInput.SignalSummary {
        ReportInput.SignalSummary(key: key, name: key.uppercased(), unit: "u", identifier: "01 0C", count: n, min: lo, max: hi, mean: mean)
    }

    func testRowsPairSignalsByKeyAndKeepWhatOnlyOneSessionHas() {
        let rows = SessionCompare.rows(
            first: [s("rpm", 800, 700, 900), s("coolant_temp", 60, 20, 90), s("maf", 4, 2, 9)],
            second: [s("coolant_temp", 85, 80, 92, n: 40), s("rpm", 2000, 750, 3500), s("speed", 50, 0, 120)])
        XCTAssertEqual(rows.map(\.key), ["rpm", "coolant_temp", "maf", "speed"], "both first, in the first session's order")
        XCTAssertEqual(rows.map(\.inBoth), [true, true, false, false])
        XCTAssertEqual(rows[0].meanDelta, 1200)
        XCTAssertEqual(rows[1].meanDelta, 25)
        XCTAssertEqual(rows[1].second?.count, 40)
        XCTAssertNil(rows[2].meanDelta, "a signal one session lacks has no difference")
        XCTAssertNil(rows[2].second)
        XCTAssertNil(rows[3].first)
        XCTAssertEqual(rows[3].name, "SPEED")
        XCTAssertEqual(SessionCompare.rows(first: [], second: []), [])
    }

    func testSignedDifferences() {
        XCTAssertEqual(SessionCompare.signed(25), "+25")
        XCTAssertEqual(SessionCompare.signed(-1.5), "-1.5")
        XCTAssertEqual(SessionCompare.signed(0), "0")
        XCTAssertEqual(SessionCompare.signed(-0.0000001), "0", "no signed zero")
    }

    func testFaultsAreDiffedByCodeAndECU() {
        func f(_ code: String, _ ecu: String) -> ReportInput.Fault {
            ReportInput.Fault(code: code, kind: "stored", ecu: ecu, statusByte: nil, readAt: 0, proto: "")
        }
        let diff = SessionCompare.faults(first: [f("P0301", "7E8"), f("P0301", "7E8"), f("P0420", "7E8")],
                                         second: [f("P0301", "7E8"), f("P0301", "7E9"), f("U0100", "")])
        XCTAssertEqual(diff.both, ["P0301 · ECU 7E8"])
        XCTAssertEqual(diff.onlyFirst, ["P0420 · ECU 7E8"])
        XCTAssertEqual(diff.onlySecond, ["P0301 · ECU 7E9", "U0100"])
        XCTAssertEqual(SessionCompare.faults(first: [], second: []), SessionCompare.FaultDiff(both: [], onlyFirst: [], onlySecond: []))
    }
}
