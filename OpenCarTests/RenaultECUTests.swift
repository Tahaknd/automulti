import XCTest
@testable import OpenCar

final class RenaultECUTests: XCTestCase {
    private var pack: DataPackage { TestData.package }

    /// The pairs added on a Renault are the ones the generic scan does not ask, each a legal request id.
    func testTheExtraPairsAreTheOnesTheGenericScanMisses() throws {
        let table = try XCTUnwrap(pack.renaultCanECUs)
        XCTAssertEqual(table.dropped, 0)
        XCTAssertGreaterThan(table.ecus.items.count, 100)
        let extra = RenaultECUs.extra(headerLen: 3, package: pack)
        XCTAssertGreaterThan(extra.count, 50)
        let generic = Set(VAGCatalog.generic().map { "\($0.req)>\($0.resp)" })
        for module in extra {
            XCTAssertFalse(generic.contains("\(module.req)>\(module.resp)"), module.req)
            let tx = try XCTUnwrap(Int(module.req, radix: 16))
            XCTAssertFalse(VAGCatalog.notARequestID.contains(tx), "\(module.req) is not an id to send on")
            XCTAssertEqual(module.req.count, 3)
            XCTAssertEqual(module.resp.count, 3)
            XCTAssertFalse(module.name.isEmpty)
            XCTAssertFalse(module.obdRange)
        }
        XCTAssertEqual(Set(extra.map { "\($0.req)>\($0.resp)" }).count, extra.count, "each pair once")
        // A pair the table has and the generic scan cannot reach: request and reply are not 8 apart.
        XCTAssertTrue(extra.contains { $0.req == "70C" && $0.resp == "700" })
        // Every 11-bit pair of the table is asked by one scan or the other.
        for ecu in table.ecus.items where ecu.tx.count == 3 {
            let pair = "\(ecu.tx)>\(ecu.rx)"
            XCTAssertTrue(generic.contains(pair) || extra.contains { "\($0.req)>\($0.resp)" == pair }
                          || VAGCatalog.notARequestID.contains(Int(ecu.tx, radix: 16) ?? 0), pair)
        }
        // 29-bit: nothing is added (the generic scan asks every 18DAxxF1; other testers' pairs are not ours).
        XCTAssertEqual(RenaultECUs.extra(headerLen: 8, package: pack), [])
    }

    func testItAppliesToRenaultAndDaciaOnly() {
        XCTAssertTrue(RenaultECUs.applies(vin: "VF1RFB00X56789012", package: pack))
        XCTAssertTrue(RenaultECUs.applies(vin: "UU1HSDAG550000001", package: pack))
        XCTAssertFalse(RenaultECUs.applies(vin: "WVWZZZ1KZAW000001", package: pack))
        XCTAssertFalse(RenaultECUs.applies(vin: nil, package: pack))
        XCTAssertEqual(Set(pack.renaultCanECUs?.wmi ?? []), ScanFamily.renaultWMIs, "the app's Renault family is the package's")
    }

    /// Any answer on the module's own reply id is that module; silence and a bare "pending" are not.
    func testPresence() {
        func r(_ bytes: [UInt8]) -> [EcuResponse] { [EcuResponse(source: "765", payload: bytes)] }
        XCTAssertTrue(RenaultECUs.isPresent(r([0x62, 0xF1, 0x97, 0x41])))
        XCTAssertTrue(RenaultECUs.isPresent(r([0x7F, 0x22, 0x11])), "a KWP2000 module that does not know service 22")
        XCTAssertTrue(RenaultECUs.isPresent(r([0x7F, 0x22, 0x31])))
        XCTAssertFalse(RenaultECUs.isPresent([]))
        XCTAssertFalse(RenaultECUs.isPresent(r([0x7F, 0x22, 0x78])))
    }

    /// The scan's requests stay within the module scan's gate: `22` and `19`, nothing else.
    func testOnlyTheModuleScansReadsAreUsed() {
        XCTAssertTrue(VAGScan.isReadOnly(VAGScan.DID.systemName.request))
        XCTAssertFalse(VAGScan.isReadOnly([0x21, 0x80]), "the KWP identification block is not asked for")
        XCTAssertFalse(VAGScan.isReadOnly([0x10, 0x03]))
    }

    /// Through the adapter: a table pair is addressed like any module (header, receive filter, flow
    /// control to the request id), with the scan's own read, and a refusal there is a module found.
    @MainActor
    func testATablePairIsAskedThroughTheModuleScanPath() async throws {
        _ = TestData.package
        let stream = ScriptedStream()
        stream.script["ATZ"] = [.text("ELM327 v2.2\r\r>")]
        stream.script["0100"] = [.text("7E8 06 41 00 BE 3F A8 13\r\r>")]
        stream.script["ATDPN"] = [.text("A6\r\r>")]
        stream.responder = { command in
            command == "22F197" && stream.sent.last(where: { $0.hasPrefix("ATSH") }) == "ATSH70C" ? "700 03 7F 22 11" : nil
        }
        let a = Elm327Adapter(stream: stream, log: TrafficLog(), minInterval: 0)
        try await a.openAdapter()
        try await a.detectVehicle()
        let module = try XCTUnwrap(RenaultECUs.extra(headerLen: 3, package: pack).first { $0.req == "70C" })
        let probe = try await a.scanModule(request: module.req, reply: module.resp, reads: [VAGScan.DID.systemName.request], timeout: 0.6)
        XCTAssertTrue(RenaultECUs.isPresent(probe[0]))
        XCTAssertFalse(VAGScan.isPresent(VAGScan.classify(probe[0], did: .systemName)), "the generic rule alone would have walked past it")
        XCTAssertTrue(stream.sent.contains("ATSH70C"))
        XCTAssertTrue(stream.sent.contains("ATCRA700"))
        XCTAssertTrue(stream.sent.contains("ATFCSH70C"))
        // An empty address of the table: silence, nothing found.
        let empty = try XCTUnwrap(RenaultECUs.extra(headerLen: 3, package: pack).first { $0.req != "70C" })
        let nothing = try await a.scanModule(request: empty.req, reply: empty.resp, reads: [VAGScan.DID.systemName.request], timeout: 0.6)
        XCTAssertFalse(RenaultECUs.isPresent(nothing[0]))
        XCTAssertTrue(stream.requests.allSatisfy { WritePolicy.isAllowedWithoutApproval(TestData.bytes($0)) }, "only reads")
    }
}
