/// Monitor status: what the vehicle says about its own emissions self-tests.
///
/// Source: SAE J1979 / ISO 15031-5, mode 01 PID 01 (since fault codes were cleared) and PID 41 (during
/// the current drive cycle). Both return four bytes with the same layout, except that byte A carries the
/// warning-light state and the stored-fault count only in PID 01.
///
/// This is the one question nearly everyone asks before an inspection, and it is answerable entirely
/// from what the car reports: is the warning light on, how many emissions faults are stored, and have
/// the self-tests finished running. It is not a verdict. Whether a vehicle passes is decided at the
/// station, against rules this app does not know, so nothing here says passed or failed.
///
/// The completeness bits are inverted in the standard: a set bit means the test has **not** finished.
/// That is decoded here once, so that nothing above this line has to remember it.
import Foundation

struct MonitorStatus: Equatable {
    enum Ignition: Equatable {
        case spark
        case compression
    }

    struct Monitor: Equatable, Identifiable {
        /// A localisation key, not a sentence.
        let key: String
        let supported: Bool
        let complete: Bool
        var id: String { key }
    }

    /// Nil for PID 41, which does not carry it.
    let milOn: Bool?
    /// Confirmed emissions-related fault codes stored. Nil for PID 41.
    let storedFaultCount: Int?
    let ignition: Ignition
    let monitors: [Monitor]

    /// Monitors this vehicle actually runs, which is the only set worth counting.
    var supported: [Monitor] { monitors.filter(\.supported) }
    var incomplete: [Monitor] { supported.filter { !$0.complete } }

    /// The three monitors every OBD vehicle carries, in byte B.
    private static let common = ["MON_MISFIRE", "MON_FUEL_SYSTEM", "MON_COMPONENTS"]

    /// Bytes C and D, for a petrol engine.
    private static let sparkMonitors = [
        "MON_CATALYST", "MON_HEATED_CATALYST", "MON_EVAP", "MON_SECONDARY_AIR",
        nil, "MON_O2_SENSOR", "MON_O2_HEATER", "MON_EGR",
    ]

    /// Bytes C and D, for a diesel engine. The standard assigns these positions differently.
    private static let compressionMonitors = [
        "MON_NMHC_CATALYST", "MON_NOX_AFTERTREATMENT", nil, "MON_BOOST_PRESSURE",
        nil, "MON_EXHAUST_SENSOR", "MON_PM_FILTER", "MON_EGR_VVT",
    ]

    /// - Parameter sinceCleared: true for PID 01, false for PID 41. Only changes whether byte A is read.
    init(data: [UInt8], sinceCleared: Bool) throws {
        guard data.count >= 4 else {
            throw ObdError.unexpected("monitor status needs 4 data bytes, got \(data.count)")
        }
        let a = data[0], b = data[1], c = data[2], d = data[3]

        milOn = sinceCleared ? (a & 0x80) != 0 : nil
        storedFaultCount = sinceCleared ? Int(a & 0x7f) : nil
        ignition = (b & 0x08) != 0 ? .compression : .spark

        var out: [Monitor] = []
        // Byte B: supported in bits 0-2, incomplete in bits 4-6.
        for (i, key) in Self.common.enumerated() {
            out.append(Monitor(
                key: key,
                supported: b & (1 << UInt8(i)) != 0,
                complete: b & (1 << UInt8(i + 4)) == 0))
        }
        // Bytes C and D: supported in C, incomplete in D, same bit position.
        let rest = ignition == .compression ? Self.compressionMonitors : Self.sparkMonitors
        for (i, key) in rest.enumerated() {
            guard let key else { continue }   // reserved positions carry no monitor
            let bit = UInt8(1 << UInt8(i))
            out.append(Monitor(
                key: key,
                supported: c & bit != 0,
                complete: d & bit == 0))
        }
        monitors = out
    }
}
