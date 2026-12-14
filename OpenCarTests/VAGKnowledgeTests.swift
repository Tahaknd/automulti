import Foundation
import XCTest
@testable import OpenCar

/// Label packs, PR codes, failure types and the fault environment — the same vectors as the desktop's
/// tests/test_vag_knowledge.py. The data files are read from the source tree, so this also runs outside Xcode
/// with `swiftc` and an XCTest shim.
final class VAGKnowledgeTests: XCTestCase {
    private func resource(_ name: String) throws -> Data {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try Data(contentsOf: root.appendingPathComponent("OpenCar/Resources/\(name)"))
    }

    let golf7 = "WVWZZZAUZHW000815"  // chassis AU = MQB
    let polo = "WVWZZZ6RZEY000815"  // 6R = PQ25

    func testFailureTypes() {
        // The names are localized; ask for one language so the test says the same thing on a
        // Turkish device as on an English one, and check the other language is there too.
        XCTAssertEqual(FailureType.name(forCode: "P0005-74", turkish: false), "Actuator slipping")
        XCTAssertEqual(FailureType.name(0x13, turkish: false), "Circuit open")
        XCTAssertEqual(FailureType.name(0x13, turkish: true), "Açık devre")
        XCTAssertNil(FailureType.name(0xF7, turkish: false))
        XCTAssertNil(FailureType.name(forCode: "P0005", turkish: false))
    }

    func testEnvironmentBitwerkLayout() {
        let t = VWTimestamp.encode(year: 2025, month: 10, day: 9, hour: 8, minute: 53, second: 20)
        let km = 123_456
        let rec: [UInt8] = [0x01, 0x02, 7, 0x02, 0x00, UInt8(km >> 16), UInt8(km >> 8 & 0xFF), UInt8(km & 0xFF), 0, 0,
                            UInt8(t >> 24), UInt8(t >> 16 & 0xFF), UInt8(t >> 8 & 0xFF), UInt8(t & 0xFF)]
        let env = FaultEnvironment.parse(rec, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(env.priority, 2)
        XCTAssertEqual(env.occurrences, 7)
        XCTAssertEqual(env.mileageKm, 123_456)
        XCTAssertEqual(env.date, "2025-10-09T08:53:20Z")
        XCTAssertNil(VWTimestamp.decode(0))

        let dtc: [UInt8] = [0x00, 0x05, 0x74]
        XCTAssertEqual(FaultEnvironment.request(dtc: dtc), [0x19, 0x06, 0x00, 0x05, 0x74, 0xFF])
        let answer = [EcuResponse(source: "77D", payload: [0x59, 0x06] + dtc + [0x08, 0x01, 0x03, 0x05])]
        XCTAssertEqual(FaultEnvironment.from(answer, dtc: dtc)?.occurrences, 5)
        XCTAssertNil(FaultEnvironment.from([EcuResponse(source: "77D", payload: [0x7F, 0x19, 0x12])], dtc: dtc))
    }

    /// The car's clock has no zone: read in Turkey, the airbag fault the A3 8Y stored as 21:25:43 was set at
    /// 18:25:43 UTC. Stored as UTC, shown back in the person's zone.
    func testFaultTimeIsTheCarsWallClockTurnedIntoUTC() {
        let istanbul = TimeZone(identifier: "Europe/Istanbul")!
        let t = VWTimestamp.encode(year: 2026, month: 12, day: 13, hour: 21, minute: 25, second: 43)
        XCTAssertEqual(VWTimestamp.decode(t, timeZone: istanbul), "2026-12-13T18:25:43Z")
        XCTAssertEqual(VWTimestamp.local("2026-12-13T18:25:43Z", in: istanbul), "2026-12-13 21:25")
        XCTAssertEqual(VWTimestamp.local("2026-12-13T18:25:43Z", in: TimeZone(identifier: "UTC")!), "2026-12-13 18:25")
        // Across midnight and a day the month does not have.
        let late = VWTimestamp.encode(year: 2026, month: 1, day: 1, hour: 1, minute: 0, second: 0)
        XCTAssertEqual(VWTimestamp.decode(late, timeZone: istanbul), "2025-12-31T22:00:00Z")
        XCTAssertNil(VWTimestamp.decode(VWTimestamp.encode(year: 2026, month: 4, day: 31, hour: 0, minute: 0, second: 0)))
        var env = FaultEnvironment(raw: [])
        env.occurrences = 1
        env.date = "2026-12-13T18:25:43Z"
        XCTAssertEqual(env.summary(in: istanbul), "1× · 2026-12-13 21:25")
    }

    func testLabelPacksChosenByChassis() throws {
        let packs = try LabelPacks.decode(resource("vag-label-packs.json"))
        XCTAssertEqual(packs.count, 9)
        var bcm = [UInt8](repeating: 0, count: 30)
        bcm[11] = 0b100
        let mqb = try XCTUnwrap(LabelPacks.named(packs, vagAddress: "09", coding: bcm, vin: golf7))
        XCTAssertEqual(mqb.pack.id, "vibesodb2.mqb_bcm_0x09")
        XCTAssertEqual(mqb.bits.first { $0.label.byte == 11 && $0.label.bit == 2 }?.on, true)
        XCTAssertEqual(LabelPacks.named(packs, vagAddress: "09", coding: bcm, vin: polo)?.pack.id, "vibesodb2.pq25_bcm_0x09")
        // No VIN: three platforms fit, so nothing is named.
        XCTAssertNil(LabelPacks.named(packs, vagAddress: "09", coding: bcm, vin: nil))
        XCTAssertEqual(LabelPacks.candidates(packs, vagAddress: "09", codingLength: 30, vin: nil).count, 3)
        XCTAssertNil(LabelPacks.named(packs, vagAddress: "09", coding: Array(bcm.prefix(29)), vin: golf7))
        for p in packs { XCTAssertNil(VAGTools.safetyCritical(String(format: "%03X", p.requestID)), p.id) }
    }

    func testPRCodes() throws {
        let pr = try PRCodes(data: resource("vag-pr-codes.json"))
        XCTAssertEqual(pr.table.count, 14275)
        let r = try pr.decode("1KE 1lj, 7X2\n8T1 ZZZ 1KE")
        XCTAssertEqual(r.codes.map(\.code), ["1KE", "1LJ", "7X2", "8T1"])
        XCTAssertEqual(r.codes[0].family, "BAH")
        XCTAssertEqual(r.unknown, ["ZZZ"])
        XCTAssertThrowsError(try pr.decode("no codes here!"))
    }

    func testVINDecode() throws {
        let d = try VINDecoder(data: resource("vag-vin.json"))
        let golf = try d.decode(golf7, referenceYear: 2026)
        XCTAssertEqual(golf.title, "2017 Volkswagen Golf 7")
        XCTAssertEqual(golf.platform, "mqb")
        XCTAssertEqual(golf.checkDigit, .notUsed)
        XCTAssertEqual(golf.serial, "000815")
        XCTAssertEqual(VINDecoder.checkDigit("1M8GDM9AXKP042788"), "X")
        XCTAssertEqual(try d.decode("1M8GDM9AXKP042788", referenceYear: 2026).checkDigit, .valid)
        XCTAssertEqual(try d.decode("1M8GDM9A1KP042788", referenceYear: 2026).checkDigit, .invalid(expected: "X"))
        XCTAssertEqual(try d.decode("WAUZZZ8V0AA000001", referenceYear: 2026).modelYear, 2010)
        let unknown = try d.decode("WVWZZZ99ZLW000001", referenceYear: 2026)
        XCTAssertNil(unknown.model)
        XCTAssertEqual(unknown.platform, "mqb")
        XCTAssertTrue(unknown.platformInferred)
        XCTAssertThrowsError(try d.decode("WVWZZZAUZHW00081O"))
    }

    func testScanFamilyFromVIN() throws {
        XCTAssertEqual(ScanFamily.of(vin: golf7), .vag)
        XCTAssertEqual(ScanFamily.of(vin: "UU1HSDAG000000001"), .renault)  // Dacia
        XCTAssertEqual(ScanFamily.of(vin: "VF1RFB00000000001"), .renault)
        XCTAssertEqual(ScanFamily.of(vin: "WBA8E9C50GK000001"), .bmw)
        XCTAssertEqual(ScanFamily.of(vin: "JTDKB20U000000001"), .other)
        XCTAssertNil(ScanFamily.of(vin: nil))
        // Every maker code in the VIN table is a VW-group one.
        let d = try VINDecoder(data: resource("vag-vin.json"))
        for w in d.table.wmi.keys { XCTAssertTrue(ScanFamily.vagWMIs.contains(w), w) }
    }

    func testGenericPlanAnyMake() {
        let plan = VAGCatalog.generic()
        XCTAssertEqual(plan.first?.req, "700")
        XCTAssertEqual(plan.first?.resp, "708")
        XCTAssertEqual(plan.last?.req, "7F7")
        XCTAssertFalse(plan.contains { $0.req == "7DF" })
        XCTAssertEqual(plan.first { $0.req == "7E0" }?.resp, "7E8")
        XCTAssertEqual(plan.count, 236)
        for reserved in [0x7DF, 0x7E8, 0x7EF, 0x7F4, 0x7F5, 0x7F6] {
            XCTAssertFalse(plan.contains { $0.req == String(format: "%03X", reserved) }, String(format: "%03X", reserved))
        }
        XCTAssertEqual(plan.first { $0.req == "7E0" }?.name, "Engine (OBD address)")
        let wide = VAGCatalog.generic(headerLen: 8)
        XCTAssertEqual(wide.count, 239, "00–32 and 34–EF")
        XCTAssertFalse(wide.contains { $0.req == "18DA33F1" }, "33 is the functional target")
        XCTAssertFalse(wide.contains { $0.req == "18DAF0F1" || $0.req == "18DAFFF1" }, "F0–FF are testers")
        XCTAssertEqual(wide.first { $0.req == "18DA10F1" }?.resp, "18DAF110")
        XCTAssertEqual(wide.first { $0.req == "18DA10F1" }?.name, "Engine (OBD address)")
        XCTAssertFalse(wide.contains { $0.req == "18DAF1F1" })
    }

    func testBMWDCANPlanAndExtendedFrames() throws {
        let plan = VAGCatalog.bmwDCAN()
        XCTAssertEqual(plan.first?.req, "6F1:01")
        XCTAssertEqual(plan.first { $0.req == "6F1:12" }?.resp, "612:F1")
        XCTAssertFalse(plan.contains { $0.req == "6F1:DF" })
        XCTAssertEqual(plan.count, 238)
        // 612 answers with F1 before each PCI: a single negative frame, then a multi-frame VIN.
        let single = TestData.can(["612F1037F2231"], extRx: 0xF1)
        XCTAssertEqual(single.first?.payload, [0x7F, 0x22, 0x31])
        let vin: [UInt8] = [0x62, 0xF1, 0x90] + Array("WBA5R10000FH00001".utf8)
        let lines = ["612F11014" + Bytes.hex(Array(vin[0..<5])), "612F121" + Bytes.hex(Array(vin[5..<11])),
                     "612F122" + Bytes.hex(Array(vin[11..<17])), "612F123" + Bytes.hex(Array(vin[17...])) + "AAAAAA"]
        XCTAssertEqual(TestData.can(lines, extRx: 0xF1).first?.payload, vin)
    }
}
