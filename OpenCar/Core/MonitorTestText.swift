import Foundation

/// One monitor test as text: what was tested, the value, its limits, where it came from.
struct MonitorTestText: Equatable {
    let title: String
    let value: String
    let min: String
    let max: String
    let source: String

    init(_ test: MonitorTest, package: DataPackage = .bundled) {
        let monitor = test.monitorName(package) ?? "Monitor \(Bytes.hx(Int(test.mid)))"
        let name = test.testName(package) ?? "Test \(Bytes.hx(Int(test.tid)))"
        title = "\(monitor) · \(name)"
        func show(_ scaled: Double?, _ raw: Int) -> String {
            // Without a scaling the raw word is shown as what it is: hex, not a quantity.
            guard let scaled else { return String(format: "0x%04X", raw) }
            return test.unit.isEmpty ? DecodedText.number(scaled) : "\(DecodedText.number(scaled)) \(test.unit)"
        }
        value = show(test.value, test.rawValue)
        min = show(test.min, test.rawMin)
        max = show(test.max, test.rawMax)
        source = "06 \(Bytes.hx(Int(test.mid))) · TID \(Bytes.hx(Int(test.tid))) · UAS \(Bytes.hx(Int(test.unitID)))"
    }
}
