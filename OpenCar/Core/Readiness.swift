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
        /// False for a bit whose meaning is not certain on this vehicle: shown, not counted.
        var counted = true
        var id: String { key }
    }

    /// Nil for PID 41, which does not carry it.
    let milOn: Bool?
    /// Confirmed emissions-related fault codes stored. Nil for PID 41.
    let storedFaultCount: Int?
    let ignition: Ignition
    let monitors: [Monitor]

    /// Monitors this vehicle actually runs, which is the only set worth counting.
    var supported: [Monitor] { monitors.filter { $0.supported && $0.counted } }
    /// Bits that are set but not counted, because what they mean depends on the vehicle's age.
    var uncounted: [Monitor] { monitors.filter { $0.supported && !$0.counted } }

    /// The first model year for which spark bit 4 is read as the gasoline particulate filter.
    static let gpfFromModelYear = 2010

    /// The same status read for a vehicle of a known model year. Bit 4 of the spark-ignition set was the
    /// A/C refrigerant monitor in the older revision of the standard and is the gasoline particulate filter
    /// now; on a car older than `gpfFromModelYear` it is named for what it was and left out of the total,
    /// so a 2005 car does not gain a particulate filter it never had. Unknown year: unchanged.
    func adjusted(modelYear: Int?) -> MonitorStatus {
        guard ignition == .spark, let modelYear, modelYear < Self.gpfFromModelYear else { return self }
        return MonitorStatus(milOn: milOn, storedFaultCount: storedFaultCount, ignition: ignition, monitors: monitors.map {
            $0.key == "MON_GPF"
                ? Monitor(key: "MON_AC_REFRIGERANT_OLD", supported: $0.supported, complete: $0.complete, counted: false)
                : $0
        })
    }

    private init(milOn: Bool?, storedFaultCount: Int?, ignition: Ignition, monitors: [Monitor]) {
        self.milOn = milOn
        self.storedFaultCount = storedFaultCount
        self.ignition = ignition
        self.monitors = monitors
    }
    var incomplete: [Monitor] { supported.filter { !$0.complete } }

    /// The three monitors every OBD vehicle carries, in byte B.
    private static let common = ["MON_MISFIRE", "MON_FUEL_SYSTEM", "MON_COMPONENTS"]

    /// Bytes C and D, for a petrol engine. Bit 4 is the gasoline particulate filter, as the data package
    /// decodes it (`pids/sae_j1979_mode01.json`, PID 01). That bit depends on the revision of the standard
    /// — A/C refrigerant in J1979 2002, reserved later — so it is only to be trusted on recent model years;
    /// it was skipped here before, which hid the monitor on the cars that do have it.
    private static let sparkMonitors = [
        "MON_CATALYST", "MON_HEATED_CATALYST", "MON_EVAP", "MON_SECONDARY_AIR",
        "MON_GPF", "MON_O2_SENSOR", "MON_O2_HEATER", "MON_EGR",
    ]

    /// Bytes C and D, for a diesel engine. The standard assigns these positions differently.
    private static let compressionMonitors = [
        "MON_NMHC_CATALYST", "MON_NOX_AFTERTREATMENT", nil, "MON_BOOST_PRESSURE",
        nil, "MON_EXHAUST_SENSOR", "MON_PM_FILTER", "MON_EGR_VVT",
    ]

    /// This type's keys against the data package's (`DataDecode.monitorStatus`), which a test holds equal
    /// bit for bit. The decoder below stays self-contained so `tools/readiness-check` builds from this file.
    static let packageKeys: [String: String] = [
        "MON_MISFIRE": "misfire", "MON_FUEL_SYSTEM": "fuel_system", "MON_COMPONENTS": "components",
        "MON_CATALYST": "catalyst", "MON_HEATED_CATALYST": "heated_catalyst", "MON_EVAP": "evap_system",
        "MON_SECONDARY_AIR": "secondary_air", "MON_GPF": "gasoline_particulate_filter",
        "MON_O2_SENSOR": "oxygen_sensor", "MON_O2_HEATER": "oxygen_sensor_heater", "MON_EGR": "egr_vvt",
        "MON_NMHC_CATALYST": "nmhc_catalyst", "MON_NOX_AFTERTREATMENT": "nox_aftertreatment",
        "MON_BOOST_PRESSURE": "boost_pressure", "MON_EXHAUST_SENSOR": "exhaust_gas_sensor",
        "MON_PM_FILTER": "pm_filter", "MON_EGR_VVT": "egr_vvt",
    ]

    /// DID F501 (SAE J1979-DA Annex B), I/M readiness of an OBD-on-UDS ECU: byte A MIL + DTC count, then
    /// five bytes of four monitors each, low nibble supported, high nibble not complete. The keys follow
    /// the package's flag order for `F501` (`pids/j1979_2_dids.json`), which a test holds them to.
    static let f501Monitors: [[String]] = [
        ["MON_MISFIRE", "MON_FUEL_SYSTEM", "MON_COMPONENTS", "MON_ENGINE_COOLING"],
        ["MON_CATALYST", "MON_HEATED_CATALYST", "MON_NMHC_CATALYST", "MON_NOX_CATALYST"],
        ["MON_EVAP", "MON_SECONDARY_AIR", "MON_BOOST_PRESSURE", "MON_PM_FILTER"],
        ["MON_EXHAUST_SENSOR", "MON_PCV", "MON_EGR", "MON_VVT"],
        ["MON_DOR", "MON_COLD_START", "MON_NOX_ADSORBER", "MON_OTHER"],
    ]

    init(f501 data: [UInt8]) throws {
        guard data.count >= 6 else {
            throw ObdError.unexpected("F501 readiness needs 6 data bytes, got \(data.count)")
        }
        var out: [Monitor] = []
        for (n, keys) in Self.f501Monitors.enumerated() {
            let byte = data[n + 1]
            for (i, key) in keys.enumerated() {
                let supported = byte & (1 << UInt8(i)) != 0
                out.append(Monitor(key: key, supported: supported, complete: supported && byte & (1 << UInt8(i + 4)) == 0))
            }
        }
        // Compression ignition when a diesel-only monitor is supported (NMHC / NOx catalyst, NOx adsorber).
        let diesel = out.contains { $0.supported && ["MON_NMHC_CATALYST", "MON_NOX_CATALYST", "MON_NOX_ADSORBER"].contains($0.key) }
        self.init(milOn: data[0] & 0x80 != 0, storedFaultCount: Int(data[0] & 0x7F),
                  ignition: diesel ? .compression : .spark, monitors: out)
    }

    /// - Parameter sinceCleared: true for PID 01, false for PID 41. Only changes whether byte A is read.
    ///   For PID 41 the same bits mean "enabled this drive cycle" and "completed this drive cycle".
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
            // A monitor the vehicle does not have is not a completed one.
            let supported = b & (1 << UInt8(i)) != 0
            out.append(Monitor(
                key: key,
                supported: supported,
                complete: supported && b & (1 << UInt8(i + 4)) == 0))
        }
        // Bytes C and D: supported in C, incomplete in D, same bit position.
        let rest = ignition == .compression ? Self.compressionMonitors : Self.sparkMonitors
        for (i, key) in rest.enumerated() {
            guard let key else { continue }   // reserved positions carry no monitor
            let bit = UInt8(1 << UInt8(i))
            out.append(Monitor(
                key: key,
                supported: c & bit != 0,
                complete: c & bit != 0 && d & bit == 0))
        }
        monitors = out
    }
}
