import Foundation

/// One on-board monitor test result (Mode 06), in physical units.
///
/// A Mode 06 record carries a value and the two limits the ECU tests it against, all three as 16-bit
/// words whose meaning is given by the record's Unit-and-Scaling ID: a scale, an offset, a unit, and
/// whether the word is two's complement (IDs 81-FE). Read as plain unsigned numbers — which is all
/// `OBD.monitorTests` does — a signed result of -1 is 65535, and a test well inside its limits looks like
/// one far outside them. This type applies the scaling from the data package's unit table and only then
/// says pass or fail.
struct MonitorTest: Equatable {
    let mid: UInt8
    let tid: UInt8
    let unitID: UInt8
    /// The three words as sent.
    let rawValue: Int
    let rawMin: Int
    let rawMax: Int
    /// Scaled; nil when the Unit-and-Scaling ID is not in the table.
    let value: Double?
    let min: Double?
    let max: Double?
    let unit: String

    enum Verdict: Equatable {
        case passed
        case failed
        /// Value and both limits are zero: the monitor has not completed since the codes were cleared.
        case notRun
        /// A signed scaling this app has no entry for; comparing the raw words would be a guess.
        case unknownScaling
    }
    let verdict: Verdict

    /// The monitor's and the test's names from the package, where it has them.
    func monitorName(_ package: DataPackage = .bundled) -> String? {
        package.monitor(mid).map { AppLanguage.pick($0.name, $0.nameTR) }
    }
    func testName(_ package: DataPackage = .bundled) -> String? {
        package.test(tid, mid: mid).map { AppLanguage.pick($0.name, $0.nameTR) }
    }
}

enum Mode06 {
    /// `06 <mid>`.
    static func request(mid: UInt8) -> [UInt8] { [0x06, mid] }

    /// Decodes a CAN Mode 06 answer: `46` then nine-byte records `MID TID UASID value(2) min(2) max(2)`.
    /// Records for another monitor are skipped rather than failing the whole answer; trailing bytes that do
    /// not make a record are ignored. Throws for anything that is not a Mode 06 answer.
    static func tests(_ payload: [UInt8], mid: UInt8? = nil, package: DataPackage = .bundled) throws -> [MonitorTest] {
        try OBD.check(payload, 0x06)
        var out: [MonitorTest] = []
        var i = 1
        while i + 9 <= payload.count {
            defer { i += 9 }
            if let mid, payload[i] != mid { continue }
            out.append(test(mid: payload[i], tid: payload[i + 1], unitID: payload[i + 2],
                            value: Bytes.uint(payload, i + 3, 2), min: Bytes.uint(payload, i + 5, 2),
                            max: Bytes.uint(payload, i + 7, 2), unit: package.mode06Unit(payload[i + 2])))
        }
        return out
    }

    /// One record. `unit` is the package's entry for `unitID`, nil when it has none.
    static func test(mid: UInt8, tid: UInt8, unitID: UInt8, value: Int, min: Int, max: Int, unit: Mode06Unit?) -> MonitorTest {
        let verdict: MonitorTest.Verdict
        var scaled: (Double, Double, Double)?
        if value == 0 && min == 0 && max == 0 {
            verdict = .notRun
            scaled = unit.map { (DataDecode.mode06Value(0, unit: $0), DataDecode.mode06Value(0, unit: $0), DataDecode.mode06Value(0, unit: $0)) }
        } else if let unit {
            let v = DataDecode.mode06Value(value, unit: unit)
            let lo = DataDecode.mode06Value(min, unit: unit)
            let hi = DataDecode.mode06Value(max, unit: unit)
            scaled = (v, lo, hi)
            verdict = lo <= v && v <= hi ? .passed : .failed
        } else if unitID < 0x80 {
            // Unsigned IDs scale all three words alike, so their order is the same raw as scaled.
            verdict = min <= value && value <= max ? .passed : .failed
        } else {
            verdict = .unknownScaling
        }
        return MonitorTest(mid: mid, tid: tid, unitID: unitID, rawValue: value, rawMin: min, rawMax: max,
                           value: scaled?.0, min: scaled?.1, max: scaled?.2, unit: unit?.unit ?? "", verdict: verdict)
    }
}
