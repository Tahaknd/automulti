import XCTest
@testable import OpenCar

/// Finding F6 of the Audi A3 8Y sessions of 2026-12-11: the body modules showed `0x813101`, `0x000574`,
/// `0x01A200`, and the rear-left door module, which did not state its DTC format, showed `P0300-39` with
/// the misfire wording.
final class ModuleFaultStyleTests: XCTestCase {
    private func wait(_ seconds: TimeInterval, _ what: String, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), "timed out waiting for \(what)")
    }

    private func module(_ req: String, vw: Bool = true, format: UInt8?, bytes: [[UInt8]]) throws -> VAGModuleResult {
        let resp = AudiLikeCar.replyID(req)
        var payload: [UInt8] = [0x59, 0x02, 0xFF]
        for b in bytes { payload += b + [0x08] }
        return VAGModuleResult(req: req, resp: resp, vagAddress: nil, friendlyName: req, friendlyNameTR: req,
                               systemName: nil, partNumber: nil, software: nil, hardware: nil, vin: nil, coding: .unsupported,
                               faults: try UDS.faults(payload, ecu: resp, format: format), faultsRead: true, vw: vw, dtcFormat: format)
    }

    func testAModuleWithoutAStatedFormatIsShownLikeTheCarsOtherModules() throws {
        let airbag = try module("715", format: 0x01, bytes: [[0x81, 0x31, 0x01]])
        let door = try module("73F", format: nil, bytes: [[0x03, 0x00, 0x39]])
        let engine = try module("7E0", format: nil, bytes: [[0x03, 0x00, 0x00]])
        let gearbox = try module("7E1", format: 0x00, bytes: [[0x07, 0x00, 0x00]])
        // As decoded on its own the door's bytes read as a J2012 code: this is what was shown.
        XCTAssertEqual(door.faults.map(\.code), ["P0300-39"])
        XCTAssertNotNil(DTCInfo.lookup("P0300-39", package: TestData.package, turkish: false).title, "and it has a generic title")

        let unified = try XCTUnwrap(ModuleFaultStyle.unified([airbag, door, engine, gearbox]))
        XCTAssertEqual(unified[0].faults.map(\.code), ["0x813101"])
        XCTAssertEqual(unified[1].faults.map(\.code), ["0x030039"], "the three bytes as sent")
        XCTAssertEqual(unified[1].faults.map(\.raw), ["030039"])
        XCTAssertEqual(unified[1].faults.map(\.status.raw), [0x08])
        XCTAssertEqual(unified[2].faults.map(\.code), ["P0300-00"], "the engine's OBD codes are untouched")
        XCTAssertEqual(unified[3].faults.map(\.code), ["P0700-00"], "and the gearbox's")
        XCTAssertNil(ModuleFaultStyle.unified(unified), "nothing more to change")

        // No generic title can be found for the door's code any more, and the failure type still is.
        let info = DTCInfo.lookup(unified[1].faults[0].code, package: TestData.package, turkish: false)
        XCTAssertNil(info.title)
        XCTAssertEqual(info.owner, .unknown)
        XCTAssertNotNil(FailureType.name(forCode: "0x030039", turkish: false))
        XCTAssertEqual(FailureType.name(forCode: "0x030039", turkish: false), FailureType.name(0x39, turkish: false))

        // Which modules may carry generic titles at all.
        XCTAssertFalse(unified[0].faultTitlesApply, "a stated manufacturer format")
        XCTAssertFalse(unified[1].faultTitlesApply, "no stated format, not an OBD ECU")
        XCTAssertTrue(unified[2].faultTitlesApply, "an OBD ECU")
        XCTAssertTrue(unified[3].faultTitlesApply)
        XCTAssertTrue(ModuleFaultStyle.titlesApply(req: "746", format: 0x00), "a body module that states J2012")
        XCTAssertTrue(ModuleFaultStyle.titlesApply(req: "746", format: 0x04))
        XCTAssertFalse(ModuleFaultStyle.titlesApply(req: "746", format: 0x01))
        XCTAssertFalse(ModuleFaultStyle.titlesApply(req: "746", format: nil))
        XCTAssertFalse(ModuleFaultStyle.titlesApply(req: "18DA40F1", format: nil))
    }

    func testWhichCarsUseTheManufacturerStyle() throws {
        // A VW-group car: from its first module outside the OBD range.
        let door = try module("73F", format: nil, bytes: [[0x03, 0x00, 0x39]])
        XCTAssertTrue(ModuleFaultStyle.manufacturerStyle([door]))
        XCTAssertEqual(ModuleFaultStyle.unified([door])?.first?.faults.map(\.code), ["0x030039"])
        // Another make: only once a module outside the OBD range states a non-J2012 format.
        let quiet = try module("740", vw: false, format: nil, bytes: [[0x91, 0x23, 0x11]])
        let j2012 = try module("742", vw: false, format: 0x00, bytes: [[0xC1, 0x00, 0x87]])
        XCTAssertFalse(ModuleFaultStyle.manufacturerStyle([quiet, j2012]))
        XCTAssertNil(ModuleFaultStyle.unified([quiet, j2012]))
        XCTAssertEqual(quiet.faults.map(\.code), ["B1123-11"], "as before")
        XCTAssertFalse(quiet.faultTitlesApply, "but without a generic title: the module did not say it is a J2012 code")
        XCTAssertTrue(j2012.faultTitlesApply)
        let own = try module("744", vw: false, format: 0x01, bytes: [[0x12, 0x34, 0x56]])
        let unified = try XCTUnwrap(ModuleFaultStyle.unified([quiet, j2012, own]))
        XCTAssertEqual(unified.map { $0.faults.map(\.code) }, [["0x912311"], ["U0100-87"], ["0x123456"]])
        // An OBD ECU that states a manufacturer format does not turn the car's modules.
        let engine = try module("7E0", vw: false, format: 0x01, bytes: [[0x03, 0x00, 0x00]])
        XCTAssertFalse(ModuleFaultStyle.manufacturerStyle([engine, quiet]))
        XCTAssertFalse(ModuleFaultStyle.isOBDModule(req: "7DF"))
        XCTAssertTrue(ModuleFaultStyle.isOBDModule(req: "7E7"))
        XCTAssertFalse(ModuleFaultStyle.isOBDModule(req: "7E8"))
    }

    /// The scan of the Audi-like car: four modules with a fault, one of them without a stated format.
    @MainActor
    func testTheScanOfThatCarShowsEveryBodyModuleAlike() async throws {
        _ = TestData.package
        let car = AudiLikeCar()
        let session = VehicleSession()
        session.persists = false
        session.vagCatalog = try AudiLikeCar.catalogue()
        session.start(stream: car.stream, what: "scripted Audi-like car", minInterval: 0)
        await wait(30, "the session to go live") { session.isLive || { if case .failed = session.phase { return true }; return false }() }
        guard session.isLive else { return XCTFail("the session did not go live: \(session.phase)") }
        session.runVAGScan()
        await wait(60, "the module scan") { !session.vagScanning }
        session.disconnect()

        func found(_ req: String) throws -> VAGModuleResult { try XCTUnwrap(session.vagModules.first { $0.req == req }) }
        XCTAssertEqual(try found("715").faults.map(\.code), ["0x813101"])
        XCTAssertEqual(try found("757").faults.map(\.code), ["0x000574"])
        XCTAssertEqual(try found("73B").faults.map(\.code), ["0x01A200"])
        let door = try found("73F")
        XCTAssertNil(door.dtcFormat, "the door module did not state a format")
        XCTAssertEqual(door.faults.map(\.code), ["0x030039"], "and is shown like the others, not as P0300-39")
        XCTAssertFalse(door.faultTitlesApply)
        // No module outside the OBD range shows a J2012-shaped code or can get a generic title.
        for m in session.vagModules where !ModuleFaultStyle.isOBDModule(req: m.req) {
            XCTAssertFalse(m.faultTitlesApply, m.req)
            for f in m.faults {
                XCTAssertTrue(f.code.hasPrefix("0x"), "\(m.req): \(f.code)")
                XCTAssertNil(DTCInfo.lookup(f.code, package: TestData.package, turkish: false).title)
                XCTAssertNotNil(FailureType.name(forCode: f.code, turkish: false), "\(m.req): the failure type is named")
            }
        }
        // The gearbox on the OBD range keeps its J2012 code and title.
        let gearbox = try found("7E1")
        XCTAssertEqual(gearbox.faults.map(\.code), ["P0700-00"])
        XCTAssertTrue(gearbox.faultTitlesApply)
        XCTAssertNotNil(DTCInfo.lookup("P0700-00", package: TestData.package, turkish: false).title)
    }
}
