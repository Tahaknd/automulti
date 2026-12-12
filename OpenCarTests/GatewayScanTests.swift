import XCTest
@testable import OpenCar

/// The module scan of a VW-group car against the gateway's installation list (finding F1 of the Audi A3 8Y
/// sessions of 2026-12-11): as the list was read it named 5 of the car's 23 modules, the scan asked only the
/// listed ids, and the report showed 6 modules where the car has 23.
final class GatewayScanTests: XCTestCase {
    private func wait(_ seconds: TimeInterval, _ what: String, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), "timed out waiting for \(what)")
    }

    // MARK: - The plan

    func testTheListNeverReplacesTheCatalogue() throws {
        let catalogue = try AudiLikeCar.catalogue().modules
        let listed = VAGGateway.decode(AudiLikeCar.installationList)
        XCTAssertEqual(listed.count, 26)
        let plan = VAGGateway.scanPlan(listed: listed, catalog: catalogue)
        XCTAssertEqual(plan.catalogue.map(\.req), catalogue.map(\.req), "every catalogue address, in its own order")
        XCTAssertEqual(plan.catalogue.count, 23)
        // On that car the list names nothing the catalogue does not have (inside the band that can be asked).
        XCTAssertTrue(plan.listedOnly.isEmpty, "\(plan.listedOnly.map(\.req))")
        // A list that names ids the catalogue lacks: those come last; the broadcast id, ids above the
        // sweep band (their replies would fall among the OBD ids) and repeats are left out.
        let more = VAGGateway.scanPlan(listed: listed + [0x721, 0x72B, 0x721, 0x700, 0x784, 0x7BE], catalog: catalogue)
        XCTAssertEqual(more.catalogue.count, 23)
        XCTAssertEqual(more.listedOnly.map(\.req), ["721", "72B"])
        XCTAssertEqual(more.listedOnly.first?.resp, "78B")
        // No list (refused, silent, all zero): the catalogue alone.
        let none = VAGGateway.scanPlan(listed: nil, catalog: catalogue)
        XCTAssertEqual(none.catalogue.count, 23)
        XCTAssertTrue(none.listedOnly.isEmpty)
    }

    /// The bitmap of that car under the reading the code has (bit n = request id 0x710 + n, 776 / 777 =
    /// engine / gearbox) against the modules the car has: the evidence in `VAGGateway`'s note. And under
    /// the reading the code had before (0x700 + n), which is why the scan found 6 modules.
    func testTheListOfThatCarAgainstItsModules() throws {
        let listed = Set(VAGGateway.decode(AudiLikeCar.installationList))
        let present = Set(AudiLikeCar.modules.keys.compactMap { Int($0, radix: 16) }).union([0x7E0])
        XCTAssertEqual(present.count, 23)
        XCTAssertEqual(listed.count, 26)
        XCTAssertEqual(listed.intersection(present).count, 18, "18 of the car's 23 units are listed")
        XCTAssertTrue(listed.isSuperset(of: [0x7E0, 0x7E1]), "the bits for 776 / 777")
        XCTAssertEqual(present.subtracting(listed).map { String(format: "%03X", $0) }.sorted(), ["70A", "70E", "732", "73E", "73F"],
                       "present and not listed: the list cannot replace the catalogue")
        // Every listed id that can be asked answers on that car.
        XCTAssertTrue(listed.filter { $0 <= 0x775 }.isSubset(of: present))
        // The rest is not explained and not asked.
        XCTAssertEqual(listed.subtracting(present).map { String(format: "%03X", $0) }.sorted(),
                       ["784", "785", "78E", "792", "79C", "7A6", "7A9", "7BE"])

        // The old reading, bit n = 0x700 + n: 5 of the 21 modules in the band, 14 silent ids in it.
        var old = Set<Int>()
        for (index, byte) in AudiLikeCar.installationList.enumerated() {
            for bit in 0..<8 where (byte >> UInt8(bit)) & 1 == 1 { old.insert(0x700 + index * 8 + bit) }
        }
        XCTAssertEqual(old.intersection(present).map { String(format: "%03X", $0) }.sorted(), ["731", "73B", "73F", "757", "767"])
        XCTAssertEqual(old.filter { (0x701...0x775).contains($0) }.subtracting(present).count, 14)
    }

    // MARK: - The scan

    @MainActor
    private func liveSession(_ car: AudiLikeCar) async throws -> VehicleSession {
        _ = TestData.package
        let session = VehicleSession()
        session.persists = false
        session.vagCatalog = try AudiLikeCar.catalogue()
        session.start(stream: car.stream, what: "scripted Audi-like car", minInterval: 0)
        await wait(30, "the session to go live") { session.isLive || { if case .failed = session.phase { return true }; return false }() }
        guard session.isLive else { throw XCTSkip("the session did not go live: \(session.phase)") }
        return session
    }

    /// The commands of the scan: from the gateway-list read to the end.
    private func scanCommands(_ car: AudiLikeCar, from start: Int) -> [String] { Array(car.stream.sent[start...]) }

    /// Request header → the UDS requests sent to it, in order.
    private func requestsByHeader(_ sent: [String]) -> [(header: String, request: String, wait: Int)] {
        var header = "7DF"
        var wait = 0x32
        var out: [(String, String, Int)] = []
        for command in sent {
            if command.hasPrefix("ATSH") { header = String(command.dropFirst(4)); continue }
            if command.hasPrefix("ATST"), let n = Int(command.dropFirst(4), radix: 16) { wait = n; continue }
            if command.hasPrefix("AT") || command.hasPrefix("ST") { continue }
            out.append((header, command, wait))
        }
        return out
    }

    @MainActor
    func testEveryModuleOfTheCarIsReadWhateverTheListSays() async throws {
        let car = AudiLikeCar()
        let session = try await liveSession(car)
        XCTAssertTrue(session.vagApplicable)
        let start = car.stream.sent.count
        session.runVAGScan()
        await wait(60, "the module scan") { !session.vagScanning }

        // 22 modules, as the car has behind the gateway (the engine answers "service not supported" to
        // manufacturer identifiers on the OBD port and is read through OBD); before the fix this was 6.
        let found = session.vagModules.map(\.req)
        XCTAssertEqual(Set(found), Set(AudiLikeCar.modules.keys))
        XCTAssertEqual(found.count, 22)
        XCTAssertEqual(found, try AudiLikeCar.catalogue().modules.map(\.req).filter { $0 != "7E0" }, "in the catalogue's order")
        XCTAssertEqual(scanCommands(car, from: start).filter { $0 == "ATSH7E0" }.count, 1, "the engine's refusal is an answer: not asked twice")
        let esc = try XCTUnwrap(session.vagModules.first { $0.req == "713" })
        XCTAssertEqual(esc.systemName, "ESC", "a module that says 'response pending' first is read all the same")
        XCTAssertNotNil(esc.partNumber)
        XCTAssertEqual(session.vagModules.first { $0.req == "715" }?.faults.count, 1)

        let sent = scanCommands(car, from: start)
        let asked = requestsByHeader(sent)
        // The list is read first, from the gateway.
        let first = asked.first { $0.header != "7DF" }   // (a live request may still have been on its way)
        XCTAssertEqual(first?.header, "710")
        XCTAssertEqual(first?.request, "222A26")
        // The list of this car adds no address: nothing outside the catalogue is asked, nothing is written.
        XCTAssertEqual(Set(asked.map(\.header)).subtracting(["7DF"]), Set(try AudiLikeCar.catalogue().modules.map(\.req)))
        XCTAssertTrue(asked.allSatisfy { WritePolicy.isAllowedWithoutApproval(TestData.bytes($0.request)) })
        XCTAssertTrue(session.log.archived.contains { $0.text.hasPrefix("gateway list") && $0.text.contains("3D0000000208") }, "the raw list is logged")
        // One set-up per module: the request header is said once for each address that answered at once.
        for id in ["713", "746", "773"] { XCTAssertEqual(sent.filter { $0 == "ATSH\(id)" }.count, 1, id) }
        // The adapter is left where live data needs it.
        XCTAssertEqual(sent.last { $0.hasPrefix("ATSH") }, "ATSH7DF")
        let afterScan = car.stream.requests.count
        await wait(10, "live data to go on") { car.stream.requests.count > afterScan && car.stream.requests.last?.hasPrefix("01") == true }
        session.disconnect()

        // What it costs on the clone of those sessions (33 ms per adapter command, measured).
        func silent(_ header: String, _ request: String) -> Bool { header != "7E0" && AudiLikeCar.modules[header] == nil }
        let usual = AudiLikeCar.seconds(sent, silent: silent, answered: 0.1)
        let worst = AudiLikeCar.seconds(sent, silent: silent, answered: nil)
        print(String(format: "F1 scan of the Audi-like car: %d commands (%d requests); %.1f s with answers in 0.1 s, %.1f s with every answer taking the adapter's whole wait",
                     sent.count, asked.count, usual, worst))
        XCTAssertLessThan(usual, 45)
        XCTAssertLessThan(worst, 60)
    }

    /// A catalogue module that is slow to wake up is not lost to the short wait: it is asked once more
    /// under the long one. An address with nothing behind it is asked exactly twice.
    @MainActor
    func testASilentCatalogueAddressIsAskedOnceMoreWithTheLongWait() async throws {
        let car = AudiLikeCar()
        car.slow = ["746"]
        car.absent = ["769"]
        let session = try await liveSession(car)
        let start = car.stream.sent.count
        session.runVAGScan()
        await wait(60, "the module scan") { !session.vagScanning }
        session.disconnect()

        XCTAssertEqual(session.vagModules.count, 21)
        XCTAssertTrue(session.vagModules.contains { $0.req == "746" && $0.systemName == "Climate" })
        XCTAssertFalse(session.vagModules.contains { $0.req == "769" })
        let asked = requestsByHeader(scanCommands(car, from: start))
        let short = Int(VAGScan.quickWait / 0.004)
        let absent = asked.filter { $0.header == "769" }
        XCTAssertEqual(absent.map(\.request), ["22F197", "22F197"])
        XCTAssertEqual(absent.first?.wait, short)
        XCTAssertGreaterThanOrEqual(absent.last?.wait ?? 0, 0x7D, "the second time with the long wait")
        let slow = asked.filter { $0.header == "746" }
        XCTAssertEqual(slow.prefix(2).map(\.request), ["22F197", "22F197"])
        XCTAssertGreaterThan(slow.count, 2, "and then read in full")
        // The second round comes after the whole catalogue.
        let order = asked.filter { $0.request == "22F197" }.map(\.header)
        let again = try XCTUnwrap(order.lastIndex(of: "746"))
        XCTAssertGreaterThan(again, try XCTUnwrap(order.firstIndex(of: "773")))
        XCTAssertTrue(session.log.archived.contains { $0.text.hasPrefix("silent addresses:") && $0.text.contains("769") })
    }

    /// Two scans and a detail read in one session: the second scan takes nothing away, and the detail read
    /// stays with its module.
    @MainActor
    func testASecondScanKeepsWhatTheFirstOneRead() async throws {
        let car = AudiLikeCar()
        let session = try await liveSession(car)
        session.runVAGScan()
        await wait(60, "the first scan") { !session.vagScanning }
        let first = session.vagModules.map(\.req)
        let esc = try XCTUnwrap(session.vagModules.first { $0.req == "713" })
        let entries = try await session.readModuleIdent(esc)
        XCTAssertFalse(entries.isEmpty)
        XCTAssertEqual(session.vagModules.first { $0.req == "713" }?.identification, entries)

        car.absent = ["769"]
        session.runVAGScan()
        XCTAssertEqual(session.vagModules.map(\.req), first, "nothing is cleared when a scan starts")
        await wait(60, "the second scan") { !session.vagScanning }
        session.disconnect()
        XCTAssertEqual(session.vagModules.map(\.req), first, "no duplicates, and the silent one stays")
        XCTAssertEqual(session.vagModules.first { $0.req == "713" }?.identification, entries)
    }

    /// A list that names ids the catalogue does not have: they are probed last, once, under the short wait.
    @MainActor
    func testIdsOnlyTheListNamesAreProbedLastWithTheShortWait() async throws {
        let car = AudiLikeCar()
        car.list = VAGGateway.encode(VAGGateway.decode(AudiLikeCar.installationList) + [0x721, 0x72B], length: 35)
        let session = try await liveSession(car)
        let start = car.stream.sent.count
        session.runVAGScan()
        await wait(60, "the module scan") { !session.vagScanning }
        session.disconnect()
        XCTAssertEqual(session.vagModules.count, 22, "the catalogue's modules, all of them")
        let asked = requestsByHeader(scanCommands(car, from: start))
        let probes = asked.filter { $0.request == "22F197" }
        XCTAssertEqual(probes.suffix(2).map(\.header), ["721", "72B"], "after every catalogue address")
        for id in ["721", "72B"] {
            let toIt = asked.filter { $0.header == id }
            XCTAssertEqual(toIt.map(\.request), ["22F197"], "\(id): one probe and nothing else")
            XCTAssertEqual(toIt.first?.wait, Int(VAGScan.quickWait / 0.004), "\(id): the short wait")
        }
        XCTAssertFalse(asked.contains { ["784", "785", "78E", "7BE", "700"].contains($0.header) }, "nothing above the sweep band")
    }

    /// A gateway that has no list (it refuses both identifiers): the catalogue, as before.
    @MainActor
    func testWithoutAListTheCatalogueIsScanned() async throws {
        let car = AudiLikeCar()
        car.noList = true
        let session = try await liveSession(car)
        let start = car.stream.sent.count
        session.runVAGScan()
        await wait(60, "the module scan") { !session.vagScanning }
        session.disconnect()
        XCTAssertEqual(session.vagModules.count, 22)
        let headers = Set(requestsByHeader(scanCommands(car, from: start)).map(\.header))
        XCTAssertEqual(headers.subtracting(["7DF"]), Set(try AudiLikeCar.catalogue().modules.map(\.req)))
    }
}
