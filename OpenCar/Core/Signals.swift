/// Signal registry: the only place where diagnostic identifiers and conversion formulas are defined.
///
/// Every definition cites its source. `standard` means the identifier and formula come from a public standard;
/// whether a particular vehicle supports it is discovered at runtime from the Mode 01 support bitmaps. Values
/// needed for a diagnosis but without a verified identifier are listed as `unavailable` and are never polled.
/// We do not guess manufacturer identifiers.
///
/// Port of opencar/core/signals/registry.ts. Deliberately identical to the desktop registry — the same keys,
/// PIDs and formulas — so recordings and analyses stay comparable between the apps. Adding a signal here
/// means adding it there too.
import Foundation

enum SignalStatus: String {
    case standard
    case unavailable
}

struct SignalDef: Identifiable {
    let key: String
    let name: String
    /// engine | fuel | electrical | other
    let category: String
    let identifier: String?
    let dataType: String
    let formula: String
    let unit: String
    let reference: String
    let status: SignalStatus
    let defaultInterval: TimeInterval
    let pid: UInt8?
    let mid: UInt8?
    let tid: UInt8?
    /// Plausible display range, not a validity check.
    let lo: Double?
    let hi: Double?
    let decoder: (([UInt8]) throws -> Double)?
    let notes: String

    var id: String { key }
}

enum Signals {
    static let j1979 = "SAE J1979 / ISO 15031-5, Mode 01 PID"
    static let j1979m06 = "SAE J1979 / ISO 15031-5, Mode 06 misfire monitor (MID A2-A5, TID 0C, UASID 24 = counts)"

    /// One-byte decoder.
    private static func a(_ f: @escaping (Double) -> Double) -> ([UInt8]) throws -> Double {
        { d in
            guard let first = d.first else { throw ObdError.unexpected("expected 1 data byte") }
            return f(Double(first))
        }
    }

    /// Two-byte big-endian decoder.
    private static func ab(_ f: @escaping (Double) -> Double) -> ([UInt8]) throws -> Double {
        { d in
            guard d.count >= 2 else { throw ObdError.unexpected("expected 2 data bytes") }
            return f(Double(Int(d[0]) << 8 | Int(d[1])))
        }
    }

    private static func pidSignal(
        _ key: String, _ name: String, _ cat: String, _ pid: UInt8,
        _ decoder: @escaping ([UInt8]) throws -> Double,
        _ dtype: String, _ formula: String, _ unit: String,
        _ interval: TimeInterval, _ lo: Double, _ hi: Double, _ notes: String = ""
    ) -> SignalDef {
        SignalDef(
            key: key, name: name, category: cat, identifier: "01 \(Bytes.hx(Int(pid)))",
            dataType: dtype, formula: formula, unit: unit, reference: j1979,
            status: .standard, defaultInterval: interval, pid: pid, mid: nil, tid: nil,
            lo: lo, hi: hi, decoder: decoder, notes: notes)
    }

    private static func misfire(_ cyl: Int) -> SignalDef {
        let mid = UInt8(0xa1 + cyl)
        return SignalDef(
            key: "misfire_cyl\(cyl)",
            name: "Misfire count, cylinder \(cyl) (current/last cycle)",
            category: "fuel",
            identifier: "06 \(Bytes.hx(Int(mid))) / TID 0C",
            dataType: "uint16", formula: "value (UASID 0x24, counts)", unit: "count",
            reference: j1979m06, status: .standard, defaultInterval: 5.0,
            pid: nil, mid: mid, tid: 0x0c, lo: 0, hi: 50, decoder: nil,
            notes: "Accumulated by the ECU's misfire monitor. Not every ECU reports Mode 06 on every cylinder.")
    }

    static let all: [SignalDef] = [
        pidSignal("rpm", "Engine speed", "engine", 0x0c, ab { $0 / 4 }, "uint16", "(256A+B)/4", "rpm", 0.25, 0, 8000),
        pidSignal("coolant_temp", "Coolant temperature", "engine", 0x05, a { $0 - 40 }, "uint8", "A-40", "°C", 2.0, -40, 215),
        pidSignal("intake_air_temp", "Intake air temperature", "engine", 0x0f, a { $0 - 40 }, "uint8", "A-40", "°C", 2.0, -40, 215),
        pidSignal("engine_load", "Calculated engine load", "engine", 0x04, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 1.0, 0, 100),
        pidSignal("throttle", "Throttle position", "engine", 0x11, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 0.5, 0, 100),
        pidSignal("map", "Intake manifold absolute pressure", "engine", 0x0b, a { $0 }, "uint8", "A", "kPa", 0.5, 0, 255),
        pidSignal("timing_advance", "Ignition timing advance (cyl 1)", "engine", 0x0e, a { $0 / 2 - 64 }, "uint8", "A/2-64", "° BTDC", 1.0, -64, 63.5),
        pidSignal("maf", "Mass air flow", "engine", 0x10, ab { $0 / 100 }, "uint16", "(256A+B)/100", "g/s", 1.0, 0, 655),
        pidSignal("fuel_rail_pressure", "Fuel rail pressure (gauge)", "engine", 0x23, ab { $0 * 10 }, "uint16", "10*(256A+B)", "kPa", 1.0, 0, 655350),
        pidSignal("stft_b1", "Short-term fuel trim, bank 1", "fuel", 0x06, a { $0 * 100 / 128 - 100 }, "uint8", "A*100/128-100", "%", 0.5, -100, 99.2),
        pidSignal("ltft_b1", "Long-term fuel trim, bank 1", "fuel", 0x07, a { $0 * 100 / 128 - 100 }, "uint8", "A*100/128-100", "%", 2.0, -100, 99.2),
        pidSignal("lambda_commanded", "Commanded equivalence ratio", "fuel", 0x44, ab { $0 * 2 / 65536 }, "uint16", "2/65536*(256A+B)", "λ", 1.0, 0, 2),
        pidSignal("o2s1_lambda", "O2 sensor 1 equivalence ratio (wide-band)", "fuel", 0x34, ab { $0 * 2 / 65536 }, "uint16", "2/65536*(256A+B)", "λ", 0.5, 0, 2, "Bytes C-D carry sensor current; only the ratio is decoded."),
        pidSignal("module_voltage", "Control module voltage", "electrical", 0x42, ab { $0 / 1000 }, "uint16", "(256A+B)/1000", "V", 1.0, 0, 65.5),
        pidSignal("vehicle_speed", "Vehicle speed", "other", 0x0d, a { $0 }, "uint8", "A", "km/h", 1.0, 0, 255),
        pidSignal("oil_temp", "Engine oil temperature", "engine", 0x5c, a { $0 - 40 }, "uint8", "A-40", "°C", 5.0, -40, 210),
        pidSignal("ambient_temp", "Ambient air temperature", "other", 0x46, a { $0 - 40 }, "uint8", "A-40", "°C", 10.0, -40, 215),
        pidSignal("baro", "Barometric pressure", "other", 0x33, a { $0 }, "uint8", "A", "kPa", 10.0, 0, 255),
        pidSignal("run_time", "Run time since engine start", "other", 0x1f, ab { $0 }, "uint16", "256A+B", "s", 5.0, 0, 65535),
        pidSignal("odometer", "Odometer", "other", 0xa6, { d in
            guard d.count >= 4 else { throw ObdError.unexpected("expected 4 data bytes") }
            return Double(Bytes.uint(d, 0, 4)) / 10
        }, "uint32", "(A..D)/10", "km", 30.0, 0, 429_496_729,
            "PID A6 was added in later J1979 revisions; many vehicles do not report it."),
        misfire(1), misfire(2), misfire(3), misfire(4),
        SignalDef(
            key: "rough_running", name: "Cylinder-specific rough-running values (BMW DME)", category: "fuel",
            identifier: nil, dataType: "—", formula: "—", unit: "—",
            reference: "Manufacturer-specific; no verified, licensable identifier is available",
            status: .unavailable, defaultInterval: 0, pid: nil, mid: nil, tid: nil,
            lo: nil, hi: nil, decoder: nil,
            notes: "Would require a verified BMW DID and conversion. Never polled until verified on a vehicle."),
    ]

    static let byKey: [String: SignalDef] = Dictionary(uniqueKeysWithValues: all.map { ($0.key, $0) })

    static let pollable: [SignalDef] = all.filter { $0.status != .unavailable }

    /// Decodes a full positive response (`41 PID ...` / `46 MID ...`).
    static func decode(_ s: SignalDef, _ payload: [UInt8]) throws -> Double {
        if let mid = s.mid {
            let tests = try OBD.monitorTests(payload, mid: mid)
            guard let tid = s.tid, let rec = tests[tid] else {
                throw ObdError.unexpected("MID 0x\(Bytes.hx(Int(mid))) has no TID 0x\(Bytes.hx(Int(s.tid ?? 0)))")
            }
            return Double(rec.1)
        }
        guard let pid = s.pid, let decoder = s.decoder else {
            throw ObdError.unexpected("signal '\(s.key)' has no decoder")
        }
        return try decoder(try OBD.pidData(payload, pid: pid))
    }

    static var registeredPids: Set<UInt8> { Set(pollable.compactMap { $0.pid }) }
    static var registeredMids: Set<UInt8> { Set(pollable.compactMap { $0.mid }) }

    /// Idle diagnostics defaults. Only those the vehicle actually reports get polled.
    static let idleSignals = [
        "rpm", "coolant_temp", "module_voltage", "engine_load", "stft_b1", "ltft_b1", "timing_advance",
        "maf", "o2s1_lambda", "vehicle_speed", "intake_air_temp",
        "misfire_cyl1", "misfire_cyl2", "misfire_cyl3", "misfire_cyl4",
    ]
}
