import XCTest
@testable import OpenCar

/// AUD-05: Mode 06 results are scaled by their Unit-and-Scaling ID before they are judged.
final class Mode06Tests: XCTestCase {
    private var pack: DataPackage { TestData.package }

    /// `46` + records. Each record: MID TID UASID value min max.
    private func answer(_ records: [(UInt8, UInt8, UInt8, Int, Int, Int)]) -> [UInt8] {
        var out: [UInt8] = [0x46]
        for r in records {
            out += [r.0, r.1, r.2]
            for word in [r.3, r.4, r.5] { out += [UInt8(word >> 8 & 0xFF), UInt8(word & 0xFF)] }
        }
        return out
    }

    func testUnsignedVoltageIsScaled() throws {
        // Unit 0A: 0.122 mV per bit, unsigned. O2 sensor monitor, bank 1 sensor 1.
        let unit = try XCTUnwrap(pack.mode06Unit(0x0A))
        let tests = try Mode06.tests(answer([(0x01, 0x01, 0x0A, 0x0E68, 0x0000, 0xFFFF)]), package: pack)
        let t = try XCTUnwrap(tests.first)
        XCTAssertEqual(tests.count, 1)
        XCTAssertEqual(t.value ?? .nan, Double(0x0E68) * unit.scale + unit.offset, accuracy: 1e-9)
        XCTAssertEqual(t.unit, unit.unit)
        XCTAssertEqual(t.verdict, .passed)
        XCTAssertNotNil(t.monitorName(pack))
        XCTAssertNotNil(t.testName(pack))
    }

    /// The defect: a signed word read as unsigned. -1 lies between -10 and +10; 65535 does not lie
    /// between 65526 and 10.
    func testSignedResultInsideItsLimitsPasses() throws {
        let unit = try XCTUnwrap(pack.mode06Unit(0x81))
        XCTAssertTrue(unit.signed)
        let t = try XCTUnwrap(Mode06.tests(answer([(0x21, 0x80, 0x81, 0xFFFF, 0xFFF6, 0x000A)]), package: pack).first)
        XCTAssertEqual(t.value ?? .nan, -1 * unit.scale + unit.offset, accuracy: 1e-9)
        XCTAssertEqual(t.min ?? .nan, -10 * unit.scale + unit.offset, accuracy: 1e-9)
        XCTAssertEqual(t.max ?? .nan, 10 * unit.scale + unit.offset, accuracy: 1e-9)
        XCTAssertEqual(t.verdict, .passed)
        XCTAssertEqual(t.rawValue, 0xFFFF, "the words as sent are kept")
    }

    func testResultOutsideItsLimitsFails() throws {
        let high = try XCTUnwrap(Mode06.tests(answer([(0x21, 0x80, 0x81, 0x0014, 0xFFF6, 0x000A)]), package: pack).first)
        XCTAssertEqual(high.verdict, .failed)
        let low = try XCTUnwrap(Mode06.tests(answer([(0x01, 0x01, 0x0A, 0x0001, 0x0010, 0x0020)]), package: pack).first)
        XCTAssertEqual(low.verdict, .failed)
    }

    func testAllZeroMeansTheMonitorHasNotRun() throws {
        let t = try XCTUnwrap(Mode06.tests(answer([(0xA2, 0x0C, 0x24, 0, 0, 0)]), package: pack).first)
        XCTAssertEqual(t.verdict, .notRun)
    }

    /// The package's rule for a Unit-and-Scaling ID it does not list.
    func testUnknownScaling() throws {
        let unsigned = try XCTUnwrap((0x01...0x7F).map(UInt8.init).first { pack.mode06Unit($0) == nil })
        let signed = try XCTUnwrap((0x81...0xFE).map(UInt8.init).first { pack.mode06Unit($0) == nil })
        let a = try XCTUnwrap(Mode06.tests(answer([(0x01, 0x01, unsigned, 5, 1, 9)]), package: pack).first)
        XCTAssertNil(a.value)
        XCTAssertEqual(a.verdict, .passed, "unsigned: the raw words order the same as the scaled values")
        let b = try XCTUnwrap(Mode06.tests(answer([(0x01, 0x01, signed, 5, 1, 9)]), package: pack).first)
        XCTAssertEqual(b.verdict, .unknownScaling, "signed and unlisted: no verdict rather than a guess")
        // Without a package nothing is scaled, and nothing signed is judged.
        let none = try XCTUnwrap(Mode06.tests(answer([(0x21, 0x80, 0x81, 0xFFFF, 0xFFF6, 0x000A)]), package: DataPackage(root: nil)).first)
        XCTAssertEqual(none.verdict, .unknownScaling)
    }

    func testSeveralRecordsAndTheMonitorFilter() throws {
        let payload = answer([(0xA2, 0x0B, 0x24, 3, 0, 100), (0xA2, 0x0C, 0x24, 7, 0, 100), (0xA3, 0x0C, 0x24, 9, 0, 100)]) + [0x00, 0x00]
        XCTAssertEqual(try Mode06.tests(payload, package: pack).count, 3, "trailing padding is not a record")
        let one = try Mode06.tests(payload, mid: 0xA2, package: pack)
        XCTAssertEqual(one.map(\.tid), [0x0B, 0x0C])
        XCTAssertEqual(one.last?.value, 7)
    }

    func testNotAMode06AnswerThrows() {
        XCTAssertThrowsError(try Mode06.tests([0x7F, 0x06, 0x11], package: pack))
        XCTAssertThrowsError(try Mode06.tests([0x41, 0x0C, 0x00, 0x00], package: pack))
        XCTAssertEqual(try Mode06.tests([0x46], package: pack).count, 0)
    }

    /// The live misfire counts go through the same decoder (AUD-38): a record for another monitor in the
    /// answer is skipped instead of failing the read, and the test is found by its own ID.
    func testLiveMisfireCountReadsPastAnotherMonitorsRecord() throws {
        let signal = try XCTUnwrap(Signals.byKey["misfire_cyl1"])
        XCTAssertEqual(signal.mid, 0xA2)
        XCTAssertEqual(try Signals.decode(signal, answer([(0xA2, 0x0C, 0x24, 7, 0, 100)])), 7)
        XCTAssertEqual(try Signals.decode(signal, answer([(0xA1, 0x0C, 0x24, 99, 0, 100), (0xA2, 0x0B, 0x24, 3, 0, 100),
                                                          (0xA2, 0x0C, 0x24, 7, 0, 100)])), 7)
        XCTAssertThrowsError(try Signals.decode(signal, answer([(0xA2, 0x0B, 0x24, 3, 0, 100)])), "no such test: absent, not zero")
        XCTAssertThrowsError(try Signals.decode(signal, [0x7F, 0x06, 0x12]))
    }
}
