/// Two recorded sessions side by side: for each signal, what each session measured and how far apart the
/// two are. Built from the per-signal figures a session report already holds (count, lowest, highest,
/// mean of the stored samples); nothing is read from a vehicle and nothing is stored for it.
///
/// A difference is a difference between two recordings, not a finding: the sessions may have been a cold
/// start and a motorway run. The screen says so.
import Foundation

enum SessionCompare {
    struct Stats: Equatable {
        let count: Int
        let min: Double
        let max: Double
        let mean: Double

        init(_ s: ReportInput.SignalSummary) {
            count = s.count
            min = s.min
            max = s.max
            mean = s.mean
        }
    }

    struct Row: Identifiable, Equatable {
        let key: String
        let name: String
        let unit: String
        let identifier: String?
        /// Nil where that session has no sample of the signal.
        let first: Stats?
        let second: Stats?
        var id: String { key }

        var inBoth: Bool { first != nil && second != nil }
        /// Second minus first, of the means. Nil unless both sessions measured the signal.
        var meanDelta: Double? {
            guard let first, let second else { return nil }
            return second.mean - first.mean
        }
    }

    /// Signals both sessions measured first, in the first session's order; then those only the first has,
    /// then those only the second has. A signal is matched by its key, which is an identity in storage.
    static func rows(first: [ReportInput.SignalSummary], second: [ReportInput.SignalSummary]) -> [Row] {
        let inSecond = Dictionary(second.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let firstKeys = Set(first.map(\.key))
        func row(_ a: ReportInput.SignalSummary?, _ b: ReportInput.SignalSummary?) -> Row? {
            guard let any = a ?? b else { return nil }
            return Row(key: any.key, name: any.name, unit: any.unit, identifier: any.identifier,
                       first: a.map(Stats.init), second: b.map(Stats.init))
        }
        let both = first.filter { inSecond[$0.key] != nil }.compactMap { row($0, inSecond[$0.key]) }
        let onlyFirst = first.filter { inSecond[$0.key] == nil }.compactMap { row($0, nil) }
        let onlySecond = second.filter { !firstKeys.contains($0.key) }.compactMap { row(nil, $0) }
        return both + onlyFirst + onlySecond
    }

    /// A signed difference for the screen: "+1.5", "-20", "0". Never padded with precision it has not got.
    static func signed(_ delta: Double) -> String {
        let text = DecodedText.number(abs(delta))
        if delta == 0 || Double(text) == 0 { return "0" }
        return (delta > 0 ? "+" : "-") + text
    }

    struct FaultDiff: Equatable {
        /// Codes (with ECU) held in both, only in the first, only in the second.
        let both: [String]
        let onlyFirst: [String]
        let onlySecond: [String]
    }

    /// The fault codes of the two sessions, by code and ECU. A code read several times in a session is one.
    static func faults(first: [ReportInput.Fault], second: [ReportInput.Fault]) -> FaultDiff {
        func label(_ f: ReportInput.Fault) -> String { f.ecu.isEmpty ? f.code : "\(f.code) · ECU \(f.ecu)" }
        func unique(_ list: [ReportInput.Fault]) -> [String] {
            var seen = Set<String>()
            return list.map(label).filter { seen.insert($0).inserted }.sorted()
        }
        let a = unique(first), b = unique(second)
        let setA = Set(a), setB = Set(b)
        return FaultDiff(both: a.filter(setB.contains), onlyFirst: a.filter { !setB.contains($0) },
                         onlySecond: b.filter { !setA.contains($0) })
    }
}
