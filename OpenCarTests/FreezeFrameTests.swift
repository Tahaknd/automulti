import XCTest
@testable import OpenCar

/// Mode 02: request builders, the answer decoder, and the whole read against a scripted vehicle.
final class FreezeFrameTests: XCTestCase {
    private var pack: DataPackage { TestData.package }

    override func setUp() {
        _ = TestData.package
    }

    private func car(_ replies: [[UInt8]: [(String, [UInt8])]]) -> (asked: () -> [[UInt8]], ask: ([UInt8]) async throws -> [EcuResponse]) {
        final class Log { var asked: [[UInt8]] = [] }
        let log = Log()
        return ({ log.asked }, { request in
            log.asked.append(request)
            guard let frames = replies[request] else { throw ElmError.noData("NO DATA") }
            return frames.map { EcuResponse(source: $0.0, payload: $0.1) }
        })
    }

    func testRequests() {
        XCTAssertEqual(FreezeFrame.dtcRequest(), [0x02, 0x02, 0x00])
        XCTAssertEqual(FreezeFrame.bitmapRequest(base: 0x00), [0x02, 0x00, 0x00])
        XCTAssertEqual(FreezeFrame.bitmapRequest(base: 0x20), [0x02, 0x20, 0x00])
        XCTAssertEqual(FreezeFrame.request(pid: 0x0C), [0x02, 0x0C, 0x00])
        XCTAssertEqual(FreezeFrame.request(pid: 0x05, frame: 1), [0x02, 0x05, 0x01])
        // The data package and the write policy both class Mode 02 as a read.
        XCTAssertEqual(pack.service(0x02)?.access, "read")
        XCTAssertTrue(WritePolicy.readServices.contains(0x02))
    }

    func testStoredDTC() throws {
        XCTAssertEqual(try FreezeFrame.storedDTC([0x42, 0x02, 0x00, 0x03, 0x01]), "P0301")
        XCTAssertEqual(try FreezeFrame.storedDTC([0x42, 0x02, 0x00, 0xC1, 0x00]), "U0100")
        XCTAssertNil(try FreezeFrame.storedDTC([0x42, 0x02, 0x00, 0x00, 0x00]), "0000: no frame stored")
        XCTAssertThrowsError(try FreezeFrame.storedDTC([0x7F, 0x02, 0x12]))
        XCTAssertThrowsError(try FreezeFrame.storedDTC([0x42, 0x02, 0x00, 0x03]), "one data byte is not a code")
        XCTAssertThrowsError(try FreezeFrame.storedDTC([0x42, 0x02, 0x01, 0x03, 0x01]), "another frame")
        XCTAssertThrowsError(try FreezeFrame.storedDTC([0x41, 0x02, 0x03, 0x01]), "a Mode 01 answer")
    }

    /// The same definitions as live data, one byte further in.
    func testDecodeUsesTheMode01Definitions() throws {
        let rpm = try FreezeFrame.decode([0x42, 0x0C, 0x00, 0x1A, 0xF8], pid: 0x0C, package: pack)
        XCTAssertEqual(rpm.map(\.key), ["rpm"])
        XCTAssertEqual(rpm.first?.value.number ?? .nan, 1726, accuracy: 1e-9)
        XCTAssertEqual(rpm.first?.value.unit, pack.field("rpm")?.field.unit)
        XCTAssertFalse(rpm.first?.name.isEmpty ?? true)

        let coolant = try FreezeFrame.decode([0x42, 0x05, 0x00, 0x7B], pid: 0x05, package: pack)
        XCTAssertEqual(coolant.first?.value.number, 83)

        // Fuel system status: an enumeration, with its label.
        let fuel = try FreezeFrame.decode([0x42, 0x03, 0x00, 0x02, 0x00], pid: 0x03, package: pack)
        XCTAssertEqual(fuel.first?.value.number, 2)
        XCTAssertNotNil(fuel.first?.value.label)

        // PID 51's values are the package's enum, no more and no less (AUD-55).
        let fuelLabels = try XCTUnwrap(pack.pid(0x51)?.fields.first?.labels)
        XCTAssertEqual(Set(fuelLabels.keys.compactMap { UInt8($0) }), Set(FuelType.allCases.map(\.rawValue)))
        XCTAssertEqual(VehicleID.fuelType([26]), .naturalGas)
        XCTAssertEqual(VehicleID.fuelType([33]), nil, "an unlisted value is not guessed at")
        // PID 1C: the compiled-in names are the package's, word for word.
        let standardLabels = try XCTUnwrap(pack.pid(0x1C)?.fields.first?.labels)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: standardLabels.compactMap { k, v in UInt8(k).map { ($0, v) } }), VehicleID.standards)
        XCTAssertEqual(VehicleID.obdStandard([16]), "standard 16 (see SAE J1979-DA)", "reserved: no name")
        XCTAssertThrowsError(try FreezeFrame.decode([0x42, 0x0D, 0x00, 0x20], pid: 0x0C, package: pack))
        XCTAssertEqual(try FreezeFrame.decode([0x42, 0x0C, 0x00], pid: 0x0C, package: pack), [], "no data bytes: nothing reported")
    }

    /// Every Mode 01 golden vector, replayed as a Mode 02 answer, decodes to the same values.
    func testMode01VectorsHoldInMode02() throws {
        var checked = 0
        for v in try TestData.vectors("mode01_pids") {
            guard let pidText = v["pid"] as? String, let id = UInt8(pidText, radix: 16),
                  let dataText = v["data"] as? String, let entry = pack.pid(id), entry.decoder == nil
            else { continue }
            let bytes = TestData.bytes(dataText)
            let live = try DataDecode.decodeFields(entry, bytes)
            let frozen = try FreezeFrame.decode([0x42, id, 0x00] + bytes, pid: id, package: pack)
            XCTAssertEqual(frozen.map(\.value), live, "PID \(pidText) \(dataText)")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 400)
    }

    func testPlanLeavesOutBitmapsAndStatus() {
        let plan = FreezeFrame.plan([0x01, 0x02, 0x03, 0x04, 0x05, 0x0C, 0x0D, 0x20, 0x40, 0xFE], package: pack)
        XCTAssertEqual(plan, [0x03, 0x04, 0x05, 0x0C, 0x0D])
        XCTAssertEqual(FreezeFrame.plan([0x0C], package: DataPackage(root: nil)), [], "no package: nothing can be decoded")
    }

    func testReadOneFrame() async {
        let (asked, ask) = car([
            [0x02, 0x02, 0x00]: [("7E8", [0x42, 0x02, 0x00, 0x01, 0x71])],                       // P0171
            [0x02, 0x00, 0x00]: [("7E8", [0x42, 0x00, 0x00, 0x78, 0x18, 0x00, 0x00])],           // 02 03 04 05, 0C 0D
            [0x02, 0x03, 0x00]: [("7E8", [0x42, 0x03, 0x00, 0x02, 0x00])],
            [0x02, 0x04, 0x00]: [("7E8", [0x42, 0x04, 0x00, 0x80])],
            [0x02, 0x05, 0x00]: [("7E8", [0x42, 0x05, 0x00, 0x7B])],
            [0x02, 0x0C, 0x00]: [("7E8", [0x42, 0x0C, 0x00, 0x1A, 0xF8])],
            [0x02, 0x0D, 0x00]: [("7E8", [0x7F, 0x02, 0x12])],                                   // refused: skipped
        ])
        let read = await FreezeFrame.read(package: pack, ask: ask)
        XCTAssertEqual(asked().first, [0x02, 0x02, 0x00], "the causing code is asked first")
        XCTAssertEqual(asked().count, 7, "one bitmap (its last bit is clear) and five PIDs")
        XCTAssertEqual(read.answered, ["7E8"])
        XCTAssertEqual(read.frames.count, 1)
        let frame = read.frames[0]
        XCTAssertEqual(frame.dtc, "P0171")
        XCTAssertEqual(frame.ecu, "7E8")
        XCTAssertEqual(Set(frame.items.map(\.pid)), [0x03, 0x04, 0x05, 0x0C])
        XCTAssertEqual(frame.items.first { $0.key == "rpm" }?.value.number ?? .nan, 1726, accuracy: 1e-9)
        XCTAssertEqual(frame.items.first { $0.pid == 0x05 }?.value.number, 83)
        XCTAssertEqual(frame.items.first { $0.pid == 0x04 }?.value.number ?? .nan, 128.0 * 100 / 255, accuracy: 1e-6)
    }

    func testNoFrameStoredCostsOneRequest() async {
        let (asked, ask) = car([[0x02, 0x02, 0x00]: [("7E8", [0x42, 0x02, 0x00, 0x00, 0x00])]])
        let read = await FreezeFrame.read(package: pack, ask: ask)
        XCTAssertEqual(asked(), [[0x02, 0x02, 0x00]])
        XCTAssertEqual(read.answered, ["7E8"])
        XCTAssertTrue(read.frames.isEmpty)
        XCTAssertTrue(read.problems.isEmpty)
    }

    func testNoAnswerAndRefusal() async {
        let (_, silent) = car([:])
        let none = await FreezeFrame.read(package: pack, ask: silent)
        XCTAssertEqual(none, FreezeFrameRead())

        let (_, refusing) = car([[0x02, 0x02, 0x00]: [("7E8", [0x7F, 0x02, 0x11])]])
        let refused = await FreezeFrame.read(package: pack, ask: refusing)
        XCTAssertTrue(refused.answered.isEmpty)
        XCTAssertEqual(refused.problems.first?.ecu, "7E8")
        XCTAssertTrue(refused.problems.first?.message.contains("NRC 11") ?? false)
    }

    /// Two ECUs: only the engine holds a frame; the other's answers do not leak into it.
    func testFramesArePerECU() async {
        let (_, ask) = car([
            [0x02, 0x02, 0x00]: [("7E9", [0x42, 0x02, 0x00, 0x00, 0x00]), ("7E8", [0x42, 0x02, 0x00, 0x03, 0x01])],
            [0x02, 0x00, 0x00]: [("7E9", [0x42, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00]),             // 0C on the gearbox
                                 ("7E8", [0x42, 0x00, 0x00, 0x08, 0x00, 0x00, 0x01])],           // 05, and "20 exists"
            [0x02, 0x20, 0x00]: [("7E8", [0x42, 0x20, 0x00, 0x80, 0x00, 0x00, 0x00])],           // 21
            [0x02, 0x05, 0x00]: [("7E9", [0x42, 0x05, 0x00, 0x00]), ("7E8", [0x42, 0x05, 0x00, 0x7B])],
            [0x02, 0x21, 0x00]: [("7E8", [0x42, 0x21, 0x00, 0x00, 0x64])],
        ])
        let read = await FreezeFrame.read(package: pack, ask: ask)
        XCTAssertEqual(read.answered, ["7E9", "7E8"])
        XCTAssertEqual(read.frames.map(\.ecu), ["7E8"])
        XCTAssertEqual(read.frames[0].dtc, "P0301")
        XCTAssertEqual(read.frames[0].items.map(\.pid), [0x05, 0x21])
        XCTAssertEqual(read.frames[0].items.first?.value.number, 83, "the engine's coolant, not the gearbox's -40")
        XCTAssertEqual(read.frames[0].items.last?.value.number, 100)
    }
}
