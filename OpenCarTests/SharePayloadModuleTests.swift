import XCTest
@testable import OpenCar

/// The VAG module-scan results as they are added to a shared session (`ShareBuilder.modulePayload`) and
/// encoded into the `modules` array of the AutoMulti contract (`automulti.com/docs/data-sharing.md`).
///
/// Two things matter here and are proved below: the VIN never reaches a module object — a module's F190 is
/// the VIN and is dropped, not copied, and the serial is masked out of every text field — and the contract's
/// shape is matched (snake_case keys, numeric `status_byte`, the caps, and the rule that the `modules` key is
/// present exactly when a scan ran, empty array included).
///
/// Xcode is not installed in the authoring environment, so these assertions were also compiled with `swiftc`
/// and run from an equivalent scratch program against the same fixture; see the PR notes.
final class SharePayloadModuleTests: XCTestCase {
    /// VF1HJD20X12345678 -> prefix "VF1HJD20X12", serial (characters 12-17) "345678".
    private let fullVIN = "VF1HJD20X12345678"
    private let serial = "345678"

    private func fixture() -> [VAGModuleResult] {
        let locked = VAGModuleResult(
            req: "710", resp: "77A", vagAddress: "09",
            friendlyName: "Central Electrics", friendlyNameTR: "Merkezi Elektrik",
            systemName: "BCM", partNumber: "5Q0937084", software: "0812", hardware: "H05",
            vin: fullVIN, coding: .locked, faults: [], faultsRead: false)
        let abs = VAGModuleResult(
            req: "713", resp: "77D", vagAddress: "03",
            friendlyName: "ABS / ESP", friendlyNameTR: "ABS / ESP",
            systemName: "ESC \(serial)",                         // serial as ASCII
            partNumber: "5WA614517BM", software: "0133", hardware: "5WA614517P",
            vin: fullVIN, coding: .bytes("24 00 33 34 35 36 37 38 FF"),  // serial as space-hex
            faults: [
                UDSFault(code: "P0300-1C", raw: "0300 1C", status: DTCStatus(raw: 0x01), ecu: "77D"),
                UDSFault(code: "P0171-28", raw: "0171 28", status: DTCStatus(raw: 0x28), ecu: "77D"),
                UDSFault(code: "U0100-04", raw: "0100 04", status: DTCStatus(raw: 0x04), ecu: "77D"),
            ], faultsRead: true)
        let airbag = VAGModuleResult(
            req: "714", resp: "77E", vagAddress: nil,
            friendlyName: "Airbag", friendlyNameTR: "Hava Yastığı",
            systemName: nil, partNumber: nil, software: nil, hardware: nil,
            vin: nil, coding: .unsupported, faults: [], faultsRead: false)
        return [locked, abs, airbag]
    }

    private func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try ShareEncoding.encoder().encode(value), as: UTF8.self)
    }

    func testFieldsAndCodingMapping() throws {
        let modules = try XCTUnwrap(
            ShareBuilder.modulePayload(fixture(), scanRan: true, vin: fullVIN, otherVIN: nil))
        XCTAssertEqual(modules.count, 3)

        let abs = modules[1]
        XCTAssertEqual(abs.req, "713")
        XCTAssertEqual(abs.resp, "77D")
        XCTAssertEqual(abs.vagAddress, "03")
        XCTAssertEqual(abs.name, "ABS / ESP")       // English catalogue label
        XCTAssertFalse(abs.codingLocked)
        XCTAssertEqual(abs.dtcs.count, 3)

        // Locked coding -> null + coding_locked true; unsupported -> null + not locked; nil address stays nil.
        XCTAssertNil(modules[0].coding)
        XCTAssertTrue(modules[0].codingLocked)
        XCTAssertNil(modules[2].coding)
        XCTAssertFalse(modules[2].codingLocked)
        XCTAssertNil(modules[2].vagAddress)
    }

    func testStatusByteIsNumericAndStatusIsWord() throws {
        let modules = try XCTUnwrap(
            ShareBuilder.modulePayload(fixture(), scanRan: true, vin: fullVIN, otherVIN: nil))
        let dtcs = modules[1].dtcs
        XCTAssertEqual(dtcs[0].statusByte, 1)
        XCTAssertEqual(dtcs[0].status, "active")
        XCTAssertEqual(dtcs[1].statusByte, 40)       // 0x28 -> 40, numeric, not a hex string
        XCTAssertEqual(dtcs[1].status, "confirmed")
        XCTAssertEqual(dtcs[2].statusByte, 4)
        XCTAssertEqual(dtcs[2].status, "pending")
    }

    func testSerialMaskedAndVINNeverLeaks() throws {
        let modules = try XCTUnwrap(
            ShareBuilder.modulePayload(fixture(), scanRan: true, vin: fullVIN, otherVIN: nil))
        XCTAssertEqual(modules[1].systemName, "ESC ******")
        XCTAssertEqual(modules[1].coding, "24 00 XX XX XX XX XX XX FF")

        let encoded = try json(modules)
        XCTAssertFalse(encoded.contains("\"vin\""), "no vin key in any module object")
        XCTAssertFalse(encoded.contains(fullVIN), "full VIN never appears")
        XCTAssertFalse(encoded.contains(serial), "serial never appears as ASCII")
        XCTAssertFalse(encoded.contains("33 34 35 36 37 38"), "serial never appears as space-hex")
    }

    func testContractKeysAndCaps() throws {
        let one = try XCTUnwrap(
            ShareBuilder.modulePayload([fixture()[1]], scanRan: true, vin: fullVIN, otherVIN: nil))
        let encoded = try json(one)
        for key in ["vag_address", "system_name", "part_number", "coding_locked", "status_byte"] {
            XCTAssertTrue(encoded.contains(key), "contract key \(key) present")
        }

        // 300 modules -> 200; 2500 DTCs -> 2000; 5000-char coding -> 4096.
        let airbag = fixture()[2]
        XCTAssertEqual(
            ShareBuilder.modulePayload(Array(repeating: airbag, count: 300),
                                       scanRan: true, vin: nil, otherVIN: nil)?.count, 200)
        let fault = UDSFault(code: "P0001", raw: "0001 08", status: DTCStatus(raw: 0x08), ecu: "77D")
        let bigFaults = VAGModuleResult(
            req: "713", resp: "77D", vagAddress: "03", friendlyName: "x", friendlyNameTR: "x",
            systemName: nil, partNumber: nil, software: nil, hardware: nil, vin: nil,
            coding: .unsupported, faults: Array(repeating: fault, count: 2500), faultsRead: true)
        XCTAssertEqual(
            ShareBuilder.modulePayload([bigFaults], scanRan: true, vin: nil, otherVIN: nil)?[0].dtcs.count, 2000)
        let longCoding = VAGModuleResult(
            req: "713", resp: "77D", vagAddress: "03", friendlyName: "x", friendlyNameTR: "x",
            systemName: nil, partNumber: nil, software: nil, hardware: nil, vin: nil,
            coding: .bytes(String(repeating: "A", count: 5000)), faults: [], faultsRead: false)
        XCTAssertEqual(
            ShareBuilder.modulePayload([longCoding], scanRan: true, vin: nil, otherVIN: nil)?[0].coding?.count,
            4096)
    }

    /// The detail read travels with its module, without the VIN and with the serial masked.
    func testDetailReadIsSharedWithoutTheVIN() throws {
        var m = fixture()[2]
        m.identification = [
            UDSIdent.entry(0xF18C, Array("EY0007".utf8)),
            UDSIdent.entry(0xF190, Array(fullVIN.utf8)),
            UDSIdent.entry(0xF19E, Array("X\(serial)".utf8)),
        ]
        let out = try XCTUnwrap(ShareBuilder.modulePayload([m], scanRan: true, vin: fullVIN, otherVIN: nil)?.first)
        XCTAssertEqual(out.identification?["F18C"], "EY0007")
        XCTAssertEqual(out.serial, "EY0007")
        XCTAssertNil(out.identification?["F190"])
        let encoded = try json([out])
        XCTAssertFalse(encoded.contains(fullVIN))
        XCTAssertFalse(encoded.contains(serial))
        let plain = try XCTUnwrap(ShareBuilder.modulePayload([fixture()[2]], scanRan: true, vin: fullVIN, otherVIN: nil))
        XCTAssertFalse(try json(plain).contains("identification"), "no key when nothing was read")
    }

    /// A later scan adds to an earlier one: an address it does not ask stays, one it reads again is updated.
    func testScansOfOneSessionAreMerged() throws {
        func module(_ req: String, part: String?, faults: [UDSFault], read: Bool, coding: VAGScan.Coding) -> VAGModuleResult {
            VAGModuleResult(req: req, resp: "R\(req)", vagAddress: nil, friendlyName: req, friendlyNameTR: req,
                            systemName: "S", partNumber: part, software: nil, hardware: nil, vin: nil,
                            coding: coding, faults: faults, faultsRead: read)
        }
        func fault(_ status: UInt8) -> UDSFault {
            UDSFault(code: "0x108A00", raw: "108A00", status: DTCStatus(raw: status), ecu: "77F")
        }
        var list: [VAGModuleResult] = []
        list.record(module("7E1", part: "0CW", faults: [], read: true, coding: .bytes("00 14")))
        list.record(module("715", part: "5WA", faults: [fault(0x01)], read: true, coding: .bytes("01")))
        list[1].identification = [UDSIdent.entry(0xF18C, Array("EY0007".utf8))]
        // The second scan does not ask 7E1, and 715 leaves two of its reads unanswered.
        list.record(module("715", part: nil, faults: [], read: false, coding: .unsupported))
        list.record(module("714", part: "8Y0", faults: [], read: true, coding: .locked))
        XCTAssertEqual(list.map(\.req), ["7E1", "715", "714"])
        XCTAssertEqual(list[1].partNumber, "5WA")
        XCTAssertEqual(list[1].coding, .bytes("01"))
        XCTAssertEqual(list[1].faults.count, 1, "no answer is not 'no faults'")
        XCTAssertEqual(list[1].identification.count, 1)
        // A fault memory that was read and is empty does replace the old list.
        list.record(module("715", part: "5WA", faults: [], read: true, coding: .bytes("02")))
        XCTAssertTrue(list[1].faults.isEmpty)
        XCTAssertEqual(list[1].coding, .bytes("02"))
    }

    func testKeyPresentWhenScanRanEvenWithNoModules() {
        // No scan -> nil (the payload omits the key).
        XCTAssertNil(ShareBuilder.modulePayload([], scanRan: false, vin: fullVIN, otherVIN: nil))
        // A scan that answered nothing -> empty array (the key is present).
        let ran = ShareBuilder.modulePayload([], scanRan: true, vin: fullVIN, otherVIN: nil)
        XCTAssertNotNil(ran)
        XCTAssertEqual(ran?.count, 0)
    }

    func testPayloadKeyPresenceInJSON() throws {
        let base = SharePayload(
            installID: "i", sessionID: "s",
            client: .init(appVersion: "1", osVersion: "26"),
            session: .init(startedAt: "t", endedAt: nil, dataSource: "vehicle",
                           transport: "ble", proto: nil, endReason: nil),
            adapter: .init(identity: nil, deviceName: nil, chip: nil),
            vehicle: .init(vin: fullVIN, vinPrefix: "VF1HJD20X12", vinSource: "electronic",
                           manufacturer: nil, model: nil, modelYear: nil, engine: nil, fuelType: nil,
                           obdStandard: nil, calibrationIDs: [], cvns: []),
            ecus: [], capabilities: [], dtcs: [], samples: [], events: [], traffic: [],
            modules: ShareBuilder.modulePayload(fixture(), scanRan: true, vin: fullVIN, otherVIN: nil))

        XCTAssertTrue(try json(base).contains("\"modules\""))
        XCTAssertTrue(try json(base).contains(fullVIN), "vehicle.vin still carries the whole VIN")

        var ranEmpty = base
        ranEmpty.modules = []
        XCTAssertTrue(try json(ranEmpty).contains("\"modules\":[]"))

        var noScan = base
        noScan.modules = nil
        XCTAssertFalse(try json(noScan).contains("\"modules\""))
    }
}

/// When a queued session is sent again (`ShareUploader`, `ShareRetry`). A session usually ends because the
/// phone was locked, so a send cut off by suspension is the ordinary case, not a rare one.
final class ShareUploaderTests: XCTestCase {
    private var queue: ShareQueue!
    private var wasEnabled = false

    override func setUp() {
        wasEnabled = ShareSettings.enabled
        ShareSettings.enabled = true
        queue = ShareQueue(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("share-\(UUID().uuidString)", isDirectory: true))
    }

    override func tearDown() {
        queue.purge()
        ShareSettings.enabled = wasEnabled
    }

    /// Answers in turn; the first send waits until it is released.
    private actor Server {
        private var answers: [Int?]
        private(set) var sends = 0
        private var gate: CheckedContinuation<Void, Never>?
        init(_ answers: [Int?]) { self.answers = answers }

        func answer(hold: Bool) async -> (Int?, Double?) {
            sends += 1
            if hold && sends == 1 { await withCheckedContinuation { gate = $0 } }
            return (answers.isEmpty ? 201 : answers.removeFirst(), nil)
        }
        func release() { gate?.resume(); gate = nil }
        var holding: Bool { gate != nil }
    }

    private func payload() -> SharePayload {
        SharePayload(
            installID: UUID().uuidString, sessionID: UUID().uuidString,
            client: .init(appVersion: "1", osVersion: "1", locale: "tr"),
            session: .init(startedAt: "2026-12-12T16:18:09Z", dataSource: "vehicle"), adapter: .init(),
            vehicle: .init(calibrationIDs: [], cvns: []),
            ecus: [], capabilities: [], dtcs: [], samples: [], events: [], traffic: [])
    }

    func testNoAnswerIsTriedAgainAtTheNextFlush() async throws {
        let server = Server([nil, 201])
        let uploader = ShareUploader(queue: queue, send: { _ in await server.answer(hold: false) })
        try queue.enqueue(payload())
        await uploader.flush()
        XCTAssertEqual(queue.pending().count, 1)
        await uploader.flush()
        XCTAssertEqual(queue.pending().count, 0)
    }

    func testServerErrorStillBacksOff() async throws {
        let server = Server([503, 201])
        let uploader = ShareUploader(queue: queue, send: { _ in await server.answer(hold: false) })
        try queue.enqueue(payload())
        await uploader.flush()
        await uploader.flush()
        let sends = await server.sends
        XCTAssertEqual(sends, 1)
        XCTAssertEqual(queue.pending().count, 1)
    }

    /// Back to the front while the cut-off send has not failed yet.
    func testFlushDuringASendRunsAgainAndWaits() async throws {
        let server = Server([nil, 201])
        let uploader = ShareUploader(queue: queue, send: { _ in await server.answer(hold: true) })
        try queue.enqueue(payload())
        let first = Task { await uploader.flush() }
        while await !server.holding { await Task.yield() }
        let second = Task { await uploader.flush() }
        try await Task.sleep(nanoseconds: 50_000_000)
        await server.release()
        await second.value
        XCTAssertEqual(queue.pending().count, 0)
        await first.value
        let sends = await server.sends
        XCTAssertEqual(sends, 2)
    }

    func testNoAnswerIsDroppedAfterSevenDays() {
        let old = ShareQueue.Meta(enqueuedAt: 0, attempts: 3, nextAttemptAt: 0)
        XCTAssertEqual(
            ShareRetry.decide(status: nil, retryAfter: nil, meta: old, now: ShareRetry.maxAge), .drop)
    }
}
