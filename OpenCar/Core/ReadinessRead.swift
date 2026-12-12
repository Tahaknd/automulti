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

    /// From statuses already decoded per ECU (DID F501 on an OBD-on-UDS vehicle).
    init(byECU: [String: MonitorStatus]) { self.byECU = byECU }

    /// One ECU's status with its address, for the list under the summary.
    struct Entry: Equatable, Identifiable {
        let ecu: String
        let status: MonitorStatus
        var id: String { ecu }
        /// Self-tests done and self-tests this ECU runs.
        var done: Int { status.supported.count - status.incomplete.count }
        var total: Int { status.supported.count }
    }

    /// Every other ECU that answered, lowest address first. The summary is one ECU's (the one that runs
    /// the most self-tests); a transmission or hybrid ECU has its own warning-light bit, its own count of
    /// stored codes and its own tests, and they are shown beside it rather than dropped (AUD-30).
    var others: [Entry] {
        byECU.filter { $0.key != primaryECU }.map { Entry(ecu: $0.key, status: $0.value) }.sorted { $0.ecu < $1.ecu }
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
