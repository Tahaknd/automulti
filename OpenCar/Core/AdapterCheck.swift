/// What the adapter between the phone and the car is actually capable of.
///
/// Every reading in this app arrives through a twenty-lira clone or a hundred-euro interface, and the two
/// are not the same instrument. A clone answers slowly, drops requests under load, and — the one that
/// matters most — often cannot carry a reply longer than a single frame, which is why a fault-code read
/// can come back empty on a car that plainly has codes.
///
/// So this measures the adapter, not the vehicle. It is the honest companion to "we report what the car
/// said": before trusting a reading, know whether the thing carrying it is sound. Nothing here writes to
/// the car — it is standard reads and adapter-local commands only.
import Foundation

struct AdapterCheck: Equatable {
    /// One capability, and what its absence costs.
    enum Outcome: Equatable {
        case worked(String)
        case failed(String)

        var ok: Bool { if case .worked = self { return true }; return false }
        var detail: String {
            switch self {
            case .worked(let s), .failed(let s): return s
            }
        }
    }

    struct Latency: Equatable {
        let samples: [TimeInterval]
        let unanswered: Int

        var attempted: Int { samples.count + unanswered }
        var fastest: TimeInterval? { samples.min() }
        var slowest: TimeInterval? { samples.max() }
        var median: TimeInterval? {
            guard !samples.isEmpty else { return nil }
            let s = samples.sorted()
            return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        }
        /// Requests per second this adapter could sustain, if nothing else got in the way.
        var perSecond: Double? { median.map { $0 > 0 ? 1 / $0 : 0 } }
    }

    /// What the adapter calls itself. Clones routinely claim a version they do not implement, so this is
    /// recorded as a claim rather than as a fact about the hardware.
    let device: String?
    let claimedProtocol: String?
    let latency: Latency
    /// A reply longer than one frame, tested with the VIN. The thing cheap clones fail.
    let multiFrame: Outcome
    /// Addressing one ECU instead of broadcasting, which is what reading a specific module needs.
    let targeted: Outcome
    let at: Date

    /// A single line for the top of the screen, in order of how much it would hurt to be wrong about.
    /// It describes the adapter's behaviour and stops there — what to buy instead is not ours to say.
    var headlineKey: String {
        if !multiFrame.ok { return "ADAPTER_VERDICT_NO_MULTIFRAME" }
        if !targeted.ok { return "ADAPTER_VERDICT_NO_TARGETED" }
        if latency.unanswered > 0 { return "ADAPTER_VERDICT_DROPS" }
        if let m = latency.median, m > 0.25 { return "ADAPTER_VERDICT_SLOW" }
        return "ADAPTER_VERDICT_GOOD"
    }

    var headlineTone: HeadlineTone {
        if !multiFrame.ok || !targeted.ok { return .bad }
        if latency.unanswered > 0 { return .mixed }
        if let m = latency.median, m > 0.25 { return .mixed }
        return .good
    }

    enum HeadlineTone { case good, mixed, bad }
}
