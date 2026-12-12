import XCTest
@testable import OpenCar

/// AUD-30: monitor status means what the data package's decoder says it means, per ECU.
final class ReadinessTests: XCTestCase {
    override func setUp() {
        _ = TestData.package
    }

    /// `MonitorStatus` and `DataDecode.monitorStatus` over every byte B and a spread of C/D: the same
    /// monitors, in the same order, with the same availability and completeness.
    func testAgreesWithThePackageDecoderBitForBit() throws {
        var compared = 0
        for b in 0...255 {
            for (c, d) in [(0x00, 0x00), (0xFF, 0x00), (0xFF, 0xFF), (0x00, 0xFF), (0xE5, 0x04), (0x11, 0x10), (0xCB, 0x40), (0x5A, 0xA5)] {
                let data = [0x83, UInt8(b), UInt8(c), UInt8(d)]
                let ours = try MonitorStatus(data: data, sinceCleared: true)
                let theirs = try DataDecode.monitorStatus(data)
                XCTAssertEqual(ours.milOn, theirs.mil)
                XCTAssertEqual(ours.storedFaultCount, theirs.dtcCount)
                XCTAssertEqual(ours.ignition == .compression ? "compression" : "spark", theirs.ignition)
                XCTAssertEqual(ours.monitors.map { MonitorStatus.packageKeys[$0.key] ?? "?" }, theirs.monitors.map(\.key), "B=\(b)")
                XCTAssertEqual(ours.monitors.map(\.supported), theirs.monitors.map(\.available), "B=\(b) C=\(c)")
                XCTAssertEqual(ours.monitors.map(\.complete), theirs.monitors.map(\.complete), "B=\(b) C=\(c) D=\(d)")
                compared += 1
            }
        }
        XCTAssertEqual(compared, 2048)
    }

    func testSparkBit4IsTheGasolineParticulateFilter() throws {
        let status = try MonitorStatus(data: [0x00, 0x07, 0x11, 0x10], sinceCleared: true)
        XCTAssertEqual(status.incomplete.map(\.key), ["MON_GPF"])
        // The same bit on a diesel is reserved and carries no monitor.
        let diesel = try MonitorStatus(data: [0x00, 0x0F, 0x10, 0x10], sinceCleared: true)
        XCTAssertEqual(diesel.supported.count, 3)
    }

    /// Spark bit 4 was the A/C refrigerant monitor in the older standard: on a pre-2010 car it is named
    /// for that and kept out of the total; a newer car, or one whose year is not known, is unchanged.
    func testSparkBit4OnAnOlderCarIsNotCounted() throws {
        let status = try MonitorStatus(data: [0x00, 0x07, 0x11, 0x10], sinceCleared: true)
        XCTAssertEqual(status.supported.count, 5)
        let old = status.adjusted(modelYear: 2005)
        XCTAssertEqual(old.supported.count, 4)
        XCTAssertFalse(old.supported.contains { $0.key == "MON_GPF" })
        XCTAssertTrue(old.incomplete.isEmpty, "an uncounted bit does not hold readiness open")
        XCTAssertEqual(old.uncounted.map(\.key), ["MON_AC_REFRIGERANT_OLD"])
        XCTAssertEqual(old.milOn, status.milOn)
        XCTAssertEqual(status.adjusted(modelYear: 2010), status)
        XCTAssertEqual(status.adjusted(modelYear: 2019), status)
        XCTAssertEqual(status.adjusted(modelYear: nil), status)
        // A diesel has no such bit: nothing changes whatever its age.
        let diesel = try MonitorStatus(data: [0x00, 0x0F, 0xFF, 0x00], sinceCleared: true)
        XCTAssertEqual(diesel.adjusted(modelYear: 2005), diesel)
    }

    func testAnUnsupportedMonitorIsNotComplete() throws {
        let status = try MonitorStatus(data: [0x00, 0x00, 0x00, 0x00], sinceCleared: true)
        XCTAssertTrue(status.monitors.allSatisfy { !$0.complete && !$0.supported })
        XCTAssertTrue(status.incomplete.isEmpty, "and it is not 'still running' either")
    }

    /// PID 41 has the same layout and no warning-light state: its byte A is reserved.
    func testThisDriveCycleCarriesNoLampOrCount() throws {
        let cycle = try MonitorStatus(data: [0xFF, 0x07, 0xE5, 0x04], sinceCleared: false)
        XCTAssertNil(cycle.milOn)
        XCTAssertNil(cycle.storedFaultCount)
        XCTAssertEqual(cycle.incomplete.map(\.key), ["MON_EVAP"])
    }

    func testEveryKeyHasAPackageKey() throws {
        for data in [[UInt8(0), 0x07, 0xFF, 0x00], [0, 0x0F, 0xFF, 0x00]] {
            for m in try MonitorStatus(data: data, sinceCleared: true).monitors {
                XCTAssertNotNil(MonitorStatus.packageKeys[m.key], m.key)
            }
        }
    }

    // MARK: - Per ECU

    private func r(_ ecu: String, _ payload: [UInt8]) -> EcuResponse { EcuResponse(source: ecu, payload: payload) }

    /// The transmission ECU answers first with three monitors; the engine's eight are what is shown.
    func testTheECUWithTheMostMonitorsIsShown() {
        let read = ReadinessRead([
            r("7E9", [0x41, 0x01, 0x00, 0x04, 0x00, 0x00]),
            r("7E8", [0x41, 0x01, 0x81, 0x07, 0xE5, 0x04]),
        ], pid: 0x01)
        XCTAssertEqual(read.primaryECU, "7E8")
        XCTAssertEqual(read.primary?.supported.count, 8)
        XCTAssertEqual(read.primary?.milOn, true)
        XCTAssertEqual(read.byECU.count, 2)
        XCTAssertEqual(read.othersWithFaults, [])
    }

    func testATieGoesToTheLowerAddressAndOtherFaultsAreNamed() {
        let read = ReadinessRead([
            r("7E9", [0x41, 0x01, 0x82, 0x07, 0x00, 0x00]),
            r("7E8", [0x41, 0x01, 0x00, 0x07, 0x00, 0x00]),
        ], pid: 0x01)
        XCTAssertEqual(read.primaryECU, "7E8")
        XCTAssertEqual(read.othersWithFaults, ["7E9"])
    }

    func testUndecodableAnswersAreLeftOut() {
        let read = ReadinessRead([
            r("7E9", [0x7F, 0x01, 0x12]),
            r("7EA", [0x41, 0x01, 0x00]),                       // short
            r("7E8", [0x41, 0x41, 0x00, 0x07, 0xE5, 0x04]),     // another PID
        ], pid: 0x01)
        XCTAssertNil(read.primary)
        XCTAssertNil(ReadinessRead([], pid: 0x41).primary)
        let cycle = ReadinessRead([r("7E8", [0x41, 0x41, 0x00, 0x07, 0xE5, 0x04])], pid: 0x41)
        XCTAssertNil(cycle.primary?.milOn)
        XCTAssertEqual(cycle.primary?.supported.count, 8)
    }

    /// AUD-30: the summary is one ECU's; every other ECU that answered is listed with its own warning
    /// light, stored count and self-tests, lowest address first.
    func testEveryOtherECUThatAnsweredIsListed() {
        let read = ReadinessRead([
            EcuResponse(source: "7E9", payload: [0x41, 0x01, 0x81, 0x07, 0x00, 0x00]),   // gearbox: light on, 1 code
            EcuResponse(source: "7E8", payload: [0x41, 0x01, 0x00, 0x07, 0x65, 0x04]),   // engine: the most monitors
            EcuResponse(source: "7EA", payload: [0x41, 0x01, 0x00, 0x04, 0x00, 0x00]),
            EcuResponse(source: "7EB", payload: [0x7F, 0x01, 0x12]),                     // did not decode: left out
        ], pid: 0x01)
        XCTAssertEqual(read.primaryECU, "7E8")
        XCTAssertEqual(read.others.map(\.ecu), ["7E9", "7EA"])
        let gearbox = read.others[0]
        XCTAssertEqual(gearbox.status.milOn, true)
        XCTAssertEqual(gearbox.status.storedFaultCount, 1)
        XCTAssertEqual(gearbox.total, 3)
        XCTAssertEqual(gearbox.done, 3)
        XCTAssertEqual(read.others[1].total, 1)
        XCTAssertEqual(read.othersWithFaults, ["7E9"])

        // One ECU: nothing else to list. The F501 path builds the same read from decoded statuses.
        XCTAssertEqual(ReadinessRead([EcuResponse(source: "7E8", payload: [0x41, 0x01, 0x00, 0x07, 0x65, 0x04])], pid: 0x01).others, [])
        let uds = ReadinessRead(byECU: ["7E8": read.byECU["7E8"]!, "7E9": read.byECU["7E9"]!])
        XCTAssertEqual(uds.primaryECU, "7E8")
        XCTAssertEqual(uds.others.map(\.ecu), ["7E9"])
    }
}
