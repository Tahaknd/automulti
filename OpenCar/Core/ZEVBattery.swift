/// The traction battery of an electric vehicle (SAE J1979-3), as the Live tab shows it: state of charge,
/// state of health, pack voltage / current / power, the weakest and strongest cell, temperatures.
///
/// Every value is one the vehicle reports through `22 F4xx`; the only one worked out here is the pack
/// power, voltage × current, and it is marked as computed. What the vehicle does not announce is absent.
import Foundation

enum ZEVBattery {
    /// PIDs read about once a second on a ZEV: state of charge (5B), the hybrid/EV system data (9A),
    /// pack current (B5), pack voltage (B6), cell voltages (B9).
    static let fastPids: Set<UInt8> = [0x5B, 0x9A, 0xB5, 0xB6, 0xB9]
    /// Temperatures (B7) move slowly: every five seconds.
    static let mediumPids: Set<UInt8> = [0xB7]
    /// State of health (B2) keeps the package's slow tier.
    static let pids: Set<UInt8> = fastPids.union(mediumPids).union([0xB2])

    /// Seconds between reads of a battery PID on a ZEV; nil for a PID that keeps its own cadence.
    static func interval(pid: UInt8) -> TimeInterval? {
        fastPids.contains(pid) ? 1 : mediumPids.contains(pid) ? 5 : nil
    }

    enum Slot: String, CaseIterable {
        case stateOfCharge, stateOfHealth, voltage, current, power, cellMin, cellMax
        case tempMin, tempMax, tempAverage, coolant
    }

    /// Key of the computed power row. Never stored: it is not a reading of the vehicle.
    static let powerKey = "zev.pack_power"

    /// The reading keys that fill a slot, first one present wins. The system-level value of B5 / B6 is
    /// preferred; PID 9A's battery voltage / current stand in on a vehicle that reports only those.
    static func keys(_ slot: Slot, socKey: String) -> [String] {
        switch slot {
        case .stateOfCharge: return [socKey]
        case .stateOfHealth: return ["battery_soh"]
        case .voltage: return ["hvess_voltage", "hev_battery_voltage"]
        case .current: return ["hvess_current", "hev_battery_current"]
        case .power: return []
        case .cellMin: return ["hev_batt_cell_voltage_min"]
        case .cellMax: return ["hev_batt_cell_voltage_max"]
        case .tempMin: return ["hev_batt_cell_temp_min"]
        case .tempMax: return ["hev_batt_cell_temp_max"]
        case .tempAverage: return ["hev_batt_cell_temp_avg"]
        case .coolant: return ["hev_batt_coolant_temp"]
        }
    }

    /// Pack power in kW from volts and amperes, with the sign of the current as the vehicle reports it.
    static func powerKW(voltage: Double, current: Double) -> Double { voltage * current / 1000 }

    /// The slots that have a value, in display order, as (slot, key of the reading that fills it). Power
    /// appears when both voltage and current do, and from the same source pair.
    static func layout(present: Set<String>, socKey: String) -> [(slot: Slot, key: String)] {
        var out: [(Slot, String)] = []
        for slot in Slot.allCases {
            if slot == .power {
                let pairs = zip(keys(.voltage, socKey: socKey), keys(.current, socKey: socKey))
                if pairs.contains(where: { present.contains($0) && present.contains($1) }) { out.append((slot, powerKey)) }
            } else if let key = keys(slot, socKey: socKey).first(where: present.contains) {
                out.append((slot, key))
            }
        }
        return out
    }

    /// The voltage / current pair the power is worked out from: both from B5 / B6, or both from 9A.
    static func powerSource(present: Set<String>, socKey: String) -> (voltage: String, current: String)? {
        zip(keys(.voltage, socKey: socKey), keys(.current, socKey: socKey))
            .first { present.contains($0) && present.contains($1) }
            .map { (voltage: $0, current: $1) }
    }
}
