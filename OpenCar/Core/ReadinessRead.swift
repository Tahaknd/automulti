import Foundation

/// Monitor status from every ECU that answered, and the one to show.
///
/// Several ECUs answer `01 01`. A transmission ECU reports the three continuous monitors at most and no
/// catalyst, evaporative or oxygen-sensor monitor at all; shown instead of the engine ECU's answer it
/// reads as a car with almost nothing to test. The answer shown is therefore the one from the ECU that
/// runs the most monitors — in practice the engine — and the lowest address when two run the same number.
struct ReadinessRead: Equatable {
    /// Reply header → that ECU's decoded status. Answers that do not decode are left out.
    let byECU: [String: MonitorStatus]

    init(_ responses: [EcuResponse], pid: UInt8) {
        var out: [String: MonitorStatus] = [:]
        for r in responses where out[r.source] == nil {
            guard let data = try? OBD.pidData(r.payload, pid: pid),
                  let status = try? MonitorStatus(data: data, sinceCleared: pid == 0x01)
            else { continue }
            out[r.source] = status
        }
        byECU = out
    }

    /// The ECU whose answer is shown.
    var primaryECU: String? {
        byECU.sorted { ($1.value.supported.count, $0.key) < ($0.value.supported.count, $1.key) }.first?.key
    }

    var primary: MonitorStatus? { primaryECU.flatMap { byECU[$0] } }

    /// Other ECUs that command the warning light on or hold confirmed codes: worth a line in the log,
    /// because the summary above is one ECU's.
    var othersWithFaults: [String] {
        byECU.filter { $0.key != primaryECU && ($0.value.milOn == true || ($0.value.storedFaultCount ?? 0) > 0) }
            .map(\.key).sorted()
    }
}
