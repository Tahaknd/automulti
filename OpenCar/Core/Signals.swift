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
    /// For an enumerated value: what each number means. Nil for a measured quantity.
    var labels: [String: String]? = nil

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

    /// One byte at a fixed offset.
    private static func at(_ i: Int, _ f: @escaping (Double) -> Double) -> ([UInt8]) throws -> Double {
        { d in
            guard d.count > i else { throw ObdError.unexpected("expected \(i + 1) data bytes") }
            return f(Double(d[i]))
        }
    }

    /// Two big-endian bytes at a fixed offset.
    private static func u16at(_ i: Int, _ f: @escaping (Double) -> Double) -> ([UInt8]) throws -> Double {
        { d in
            guard d.count > i + 1 else { throw ObdError.unexpected("expected \(i + 2) data bytes") }
            return f(Double(Int(d[i]) << 8 | Int(d[i + 1])))
        }
    }

    /// Like `u16at`, but FFFF means "not available" (SAE J1979-DA): no value, never a number near the top.
    private static func u16atAvailable(_ i: Int, _ f: @escaping (Double) -> Double) -> ([UInt8]) throws -> Double {
        { d in
            guard d.count > i + 1 else { throw ObdError.unexpected("expected \(i + 2) data bytes") }
            guard d[i] != 0xFF || d[i + 1] != 0xFF else { throw ObdError.unexpected("not available (FFFF)") }
            return f(Double(Int(d[i]) << 8 | Int(d[i + 1])))
        }
    }

    /// Two big-endian bytes at a fixed offset, read as signed.
    private static func s16at(_ i: Int, _ f: @escaping (Double) -> Double) -> ([UInt8]) throws -> Double {
        { d in
            guard d.count > i + 1 else { throw ObdError.unexpected("expected \(i + 2) data bytes") }
            let raw = Int(d[i]) << 8 | Int(d[i + 1])
            return f(Double(raw >= 0x8000 ? raw - 0x10000 : raw))
        }
    }

    /// Several of the later PIDs put a support bitmask in byte A and only then the fields it announces.
    /// A field whose bit is clear was not reported, which is not the same as a field that read zero, so
    /// it throws and the poll loop simply records nothing for it.
    private static func gated(_ mask: UInt8, _ inner: @escaping ([UInt8]) throws -> Double) -> ([UInt8]) throws -> Double {
        { d in
            guard let support = d.first else { throw ObdError.unexpected("expected a support byte") }
            guard support & mask != 0 else { throw ObdError.unexpected("field not supported by this ECU") }
            return try inner(d)
        }
    }

    /// A field that shares its PID with other fields. The poll loop asks for each PID once and hands the
    /// same payload to every signal that reads from it.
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

    private static let core: [SignalDef] = [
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
        // --- The rest of the standard Mode 01 set ---
        //
        // Twenty PIDs was too few. SAE J1979 defines around a hundred and a modern car supports forty to
        // sixty of them, so a vehicle would report far more than this app ever asked for. Every formula
        // below is from J1979 / ISO 15031-5 and is written next to the signal, because a wrong conversion
        // produces a confident wrong number, which is the one failure this app must not have.
        pidSignal("fuel_pressure", "Fuel pressure (gauge)", "fuel", 0x0a, a { $0 * 3 }, "uint8", "A*3", "kPa", 2.0, 0, 765),
        pidSignal("stft_b2", "Short-term fuel trim, bank 2", "fuel", 0x08, a { $0 * 100 / 128 - 100 }, "uint8", "A*100/128-100", "%", 0.5, -100, 99.2),
        pidSignal("ltft_b2", "Long-term fuel trim, bank 2", "fuel", 0x09, a { $0 * 100 / 128 - 100 }, "uint8", "A*100/128-100", "%", 2.0, -100, 99.2),
        pidSignal("distance_mil", "Distance travelled with the warning light on", "other", 0x21, ab { $0 }, "uint16", "256A+B", "km", 10.0, 0, 65535),
        pidSignal("fuel_rail_gauge", "Fuel rail pressure (relative to manifold)", "fuel", 0x22, ab { $0 * 0.079 }, "uint16", "0.079*(256A+B)", "kPa", 1.0, 0, 5177),
        pidSignal("egr_commanded", "Commanded EGR", "engine", 0x2c, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 1.0, 0, 100),
        pidSignal("egr_error", "EGR error", "engine", 0x2d, a { $0 * 100 / 128 - 100 }, "uint8", "A*100/128-100", "%", 1.0, -100, 99.2),
        pidSignal("evap_purge", "Commanded evaporative purge", "fuel", 0x2e, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 2.0, 0, 100),
        pidSignal("fuel_level", "Fuel tank level", "other", 0x2f, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 10.0, 0, 100),
        pidSignal("warmups_since_clear", "Warm-ups since codes were cleared", "other", 0x30, a { $0 }, "uint8", "A", "count", 30.0, 0, 255),
        pidSignal("distance_since_clear", "Distance since codes were cleared", "other", 0x31, ab { $0 }, "uint16", "256A+B", "km", 30.0, 0, 65535),
        pidSignal("catalyst_t_b1s1", "Catalyst temperature, bank 1 sensor 1", "engine", 0x3c, ab { $0 / 10 - 40 }, "uint16", "(256A+B)/10-40", "°C", 5.0, -40, 6513),
        pidSignal("catalyst_t_b2s1", "Catalyst temperature, bank 2 sensor 1", "engine", 0x3d, ab { $0 / 10 - 40 }, "uint16", "(256A+B)/10-40", "°C", 5.0, -40, 6513),
        pidSignal("catalyst_t_b1s2", "Catalyst temperature, bank 1 sensor 2", "engine", 0x3e, ab { $0 / 10 - 40 }, "uint16", "(256A+B)/10-40", "°C", 5.0, -40, 6513),
        pidSignal("catalyst_t_b2s2", "Catalyst temperature, bank 2 sensor 2", "engine", 0x3f, ab { $0 / 10 - 40 }, "uint16", "(256A+B)/10-40", "°C", 5.0, -40, 6513),
        pidSignal("absolute_load", "Absolute load value", "engine", 0x43, ab { $0 * 100 / 255 }, "uint16", "(256A+B)*100/255", "%", 1.0, 0, 25700),
        pidSignal("throttle_relative", "Relative throttle position", "engine", 0x45, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 0.5, 0, 100),
        pidSignal("throttle_b", "Absolute throttle position B", "engine", 0x47, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 1.0, 0, 100),
        pidSignal("throttle_c", "Absolute throttle position C", "engine", 0x48, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 1.0, 0, 100),
        pidSignal("pedal_d", "Accelerator pedal position D", "engine", 0x49, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 0.5, 0, 100),
        pidSignal("pedal_e", "Accelerator pedal position E", "engine", 0x4a, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 0.5, 0, 100),
        pidSignal("pedal_f", "Accelerator pedal position F", "engine", 0x4b, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 1.0, 0, 100),
        pidSignal("throttle_actuator", "Commanded throttle actuator", "engine", 0x4c, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 1.0, 0, 100),
        pidSignal("time_mil_on", "Time run with the warning light on", "other", 0x4d, ab { $0 }, "uint16", "256A+B", "min", 30.0, 0, 65535),
        pidSignal("time_since_clear", "Time since codes were cleared", "other", 0x4e, ab { $0 }, "uint16", "256A+B", "min", 30.0, 0, 65535),
        pidSignal("ethanol_percent", "Ethanol fuel percentage", "fuel", 0x52, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 30.0, 0, 100),
        pidSignal("pedal_relative", "Relative accelerator pedal position", "engine", 0x5a, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 0.5, 0, 100),
        pidSignal("hybrid_battery_life", "Hybrid battery pack remaining life", "electrical", 0x5b, a { $0 * 100 / 255 }, "uint8", "A*100/255", "%", 30.0, 0, 100),
        pidSignal("injection_timing", "Fuel injection timing", "engine", 0x5d, ab { $0 / 128 - 210 }, "uint16", "(256A+B)/128-210", "°", 1.0, -210, 302),
        pidSignal("fuel_rate", "Engine fuel rate", "fuel", 0x5e, ab { $0 / 20 }, "uint16", "(256A+B)/20", "L/h", 1.0, 0, 3277),
        pidSignal("torque_demanded", "Driver's demanded engine torque", "engine", 0x61, a { $0 - 125 }, "uint8", "A-125", "%", 1.0, -125, 130),
        pidSignal("torque_actual", "Actual engine torque", "engine", 0x62, a { $0 - 125 }, "uint8", "A-125", "%", 1.0, -125, 130),
        pidSignal("torque_reference", "Engine reference torque", "engine", 0x63, ab { $0 }, "uint16", "256A+B", "N·m", 30.0, 0, 65535),
        misfire(1), misfire(2), misfire(3), misfire(4),
        SignalDef(
            key: "rough_running", name: "Cylinder-specific rough-running values (BMW DME)", category: "fuel",
            identifier: nil, dataType: "—", formula: "—", unit: "—",
            reference: "Manufacturer-specific; no verified, licensable identifier is available",
            status: .unavailable, defaultInterval: 0, pid: nil, mid: nil, tid: nil,
            lo: nil, hi: nil, decoder: nil,
            notes: "Would require a verified BMW DID and conversion. Never polled until verified on a vehicle."),
    ]

    // MARK: - Oxygen sensors
    //
    // Three blocks of eight, one per sensor. Which of them a vehicle answers is discovered from the
    // support bitmaps as usual; a four-cylinder with two sensors answers two of the twenty-four.

    /// PIDs 0x14-0x1B: voltage in byte A, and the short-term trim that goes with it in byte B. A trim
    /// byte of 0xFF means the sensor is not used in trim, so it is reported as absent rather than as
    /// the -100% that the formula would otherwise produce.
    private static let o2Narrow: [SignalDef] = (1...8).flatMap { n -> [SignalDef] in
        let pid = UInt8(0x13 + n)
        return [
            pidSignal("o2s\(n)_voltage", "O2 sensor \(n) voltage", "fuel", pid,
                      at(0) { $0 / 200 }, "uint8", "A/200", "V", 1.0, 0, 1.275),
            pidSignal("o2s\(n)_stft", "O2 sensor \(n) short-term fuel trim", "fuel", pid,
                      { d in
                          guard d.count > 1 else { throw ObdError.unexpected("expected 2 data bytes") }
                          guard d[1] != 0xFF else { throw ObdError.unexpected("sensor not used in trim") }
                          return Double(d[1]) * 100 / 128 - 100
                      },
                      "uint8", "B*100/128-100", "%", 1.0, -100, 99.2,
                      "B = 0xFF means this sensor does not take part in trim."),
        ]
    }

    /// PIDs 0x24-0x2B: wide-band sensors reporting equivalence ratio and voltage.
    private static let o2WideVoltage: [SignalDef] = (1...8).flatMap { n -> [SignalDef] in
        let pid = UInt8(0x23 + n)
        return [
            pidSignal("o2s\(n)_wr_lambda", "O2 sensor \(n) equivalence ratio (wide-band)", "fuel", pid,
                      u16atAvailable(0) { $0 * 2 / 65536 }, "uint16", "2/65536*(256A+B)", "λ", 0.5, 0, 2),
            pidSignal("o2s\(n)_wr_voltage", "O2 sensor \(n) voltage (wide-band)", "fuel", pid,
                      u16at(2) { $0 * 8 / 65536 }, "uint16", "8/65536*(256C+D)", "V", 0.5, 0, 8),
        ]
    }

    /// PIDs 0x34-0x3B: the same sensors reporting ratio and current instead of voltage.
    private static let o2WideCurrent: [SignalDef] = (1...8).flatMap { n -> [SignalDef] in
        let pid = UInt8(0x33 + n)
        return [
            pidSignal("o2s\(n)_lambda", "O2 sensor \(n) equivalence ratio (wide-band)", "fuel", pid,
                      u16atAvailable(0) { $0 * 2 / 65536 }, "uint16", "2/65536*(256A+B)", "λ", 0.5, 0, 2),
            pidSignal("o2s\(n)_current", "O2 sensor \(n) current (wide-band)", "fuel", pid,
                      u16atAvailable(2) { $0 / 256 - 128 }, "uint16", "(256C+D)/256-128", "mA", 0.5, -128, 128),
        ]
    }

    // MARK: - Later PIDs
    //
    // Ported from the desktop engine's J1979 decoders so the two apps read the same things the same way.

    private static let extended: [SignalDef] = [
        pidSignal("evap_vapor_pressure", "Evaporative system vapour pressure", "fuel", 0x32,
                  s16at(0) { $0 / 4 }, "int16", "(256A+B signed)/4", "Pa", 4.0, -8192, 8192),
        pidSignal("evap_abs_pressure", "Absolute evaporative vapour pressure", "fuel", 0x53,
                  u16at(0) { $0 / 200 }, "uint16", "(256A+B)/200", "kPa", 4.0, 0, 328),
        pidSignal("evap_vapor_pressure_wide", "Evaporative vapour pressure (wide range)", "fuel", 0x54,
                  s16at(0) { $0 }, "int16", "256A+B signed", "Pa", 4.0, -32767, 32768),
        pidSignal("fuel_rail_abs_pressure", "Fuel rail absolute pressure", "fuel", 0x59,
                  u16at(0) { $0 * 10 }, "uint16", "10*(256A+B)", "kPa", 4.0, 0, 655350),
        pidSignal("exhaust_flow", "Engine exhaust flow rate", "engine", 0x9e,
                  u16at(0) { $0 * 0.2 }, "uint16", "0.2*(256A+B)", "kg/h", 1.0, 0, 13107),
        pidSignal("cylinder_fuel_rate", "Cylinder fuel rate", "fuel", 0xa2,
                  u16at(0) { $0 / 32 }, "uint16", "(256A+B)/32", "mg/stroke", 1.0, 0, 2048),
        pidSignal("torque_friction", "Engine friction percent torque", "engine", 0x8e,
                  a { $0 - 125 }, "uint8", "A-125", "%", 4.0, -125, 130),

        // Secondary oxygen sensor trims. Two banks per PID.
        pidSignal("o2s2_stft_b1", "Secondary O2 short-term trim, bank 1", "fuel", 0x55,
                  at(0) { $0 * 100 / 128 - 100 }, "uint8", "A*100/128-100", "%", 4.0, -100, 99.2),
        pidSignal("o2s2_stft_b3", "Secondary O2 short-term trim, bank 3", "fuel", 0x55,
                  at(1) { $0 * 100 / 128 - 100 }, "uint8", "B*100/128-100", "%", 4.0, -100, 99.2),
        pidSignal("o2s2_ltft_b1", "Secondary O2 long-term trim, bank 1", "fuel", 0x56,
                  at(0) { $0 * 100 / 128 - 100 }, "uint8", "A*100/128-100", "%", 4.0, -100, 99.2),
        pidSignal("o2s2_ltft_b3", "Secondary O2 long-term trim, bank 3", "fuel", 0x56,
                  at(1) { $0 * 100 / 128 - 100 }, "uint8", "B*100/128-100", "%", 4.0, -100, 99.2),
        pidSignal("o2s2_stft_b2", "Secondary O2 short-term trim, bank 2", "fuel", 0x57,
                  at(0) { $0 * 100 / 128 - 100 }, "uint8", "A*100/128-100", "%", 4.0, -100, 99.2),
        pidSignal("o2s2_stft_b4", "Secondary O2 short-term trim, bank 4", "fuel", 0x57,
                  at(1) { $0 * 100 / 128 - 100 }, "uint8", "B*100/128-100", "%", 4.0, -100, 99.2),
        pidSignal("o2s2_ltft_b2", "Secondary O2 long-term trim, bank 2", "fuel", 0x58,
                  at(0) { $0 * 100 / 128 - 100 }, "uint8", "A*100/128-100", "%", 4.0, -100, 99.2),
        pidSignal("o2s2_ltft_b4", "Secondary O2 long-term trim, bank 4", "fuel", 0x58,
                  at(1) { $0 * 100 / 128 - 100 }, "uint8", "B*100/128-100", "%", 4.0, -100, 99.2),

        // Sensor pairs. Byte A says which of the pair the ECU is reporting.
        pidSignal("maf_a", "Mass air flow sensor A", "engine", 0x66,
                  gated(0x01, u16at(1) { $0 / 32 }), "uint16", "(256B+C)/32", "g/s", 1.0, 0, 2048),
        pidSignal("maf_b", "Mass air flow sensor B", "engine", 0x66,
                  gated(0x02, u16at(3) { $0 / 32 }), "uint16", "(256D+E)/32", "g/s", 1.0, 0, 2048),
        pidSignal("coolant_temp_a", "Coolant temperature sensor A", "engine", 0x67,
                  gated(0x01, at(1) { $0 - 40 }), "uint8", "B-40", "°C", 4.0, -40, 215),
        pidSignal("coolant_temp_b", "Coolant temperature sensor B", "engine", 0x67,
                  gated(0x02, at(2) { $0 - 40 }), "uint8", "C-40", "°C", 4.0, -40, 215),
        pidSignal("iat_a", "Intake air temperature sensor A", "engine", 0x68,
                  gated(0x01, at(1) { $0 - 40 }), "uint8", "B-40", "°C", 4.0, -40, 215),
        pidSignal("iat_b", "Intake air temperature sensor B", "engine", 0x68,
                  gated(0x02, at(2) { $0 - 40 }), "uint8", "C-40", "°C", 4.0, -40, 215),

        // Fuel pressure control.
        pidSignal("rail_pressure_commanded", "Commanded fuel rail pressure", "fuel", 0x6d,
                  gated(0x01, u16at(1) { $0 * 10 }), "uint16", "10*(256B+C)", "kPa", 4.0, 0, 655350),
        pidSignal("rail_pressure_actual", "Actual fuel rail pressure", "fuel", 0x6d,
                  gated(0x02, u16at(3) { $0 * 10 }), "uint16", "10*(256D+E)", "kPa", 4.0, 0, 655350),
        pidSignal("fuel_temp", "Fuel temperature", "fuel", 0x6d,
                  gated(0x04, at(5) { $0 - 40 }), "uint8", "F-40", "°C", 4.0, -40, 215),

        // Forced induction.
        pidSignal("turbo_inlet_pressure_a", "Turbocharger compressor inlet pressure A", "engine", 0x6f,
                  gated(0x01, at(1) { $0 }), "uint8", "B", "kPa", 1.0, 0, 255),
        pidSignal("turbo_inlet_pressure_b", "Turbocharger compressor inlet pressure B", "engine", 0x6f,
                  gated(0x02, at(2) { $0 }), "uint8", "C", "kPa", 1.0, 0, 255),
        pidSignal("boost_commanded_a", "Commanded boost pressure A", "engine", 0x70,
                  gated(0x01, u16at(1) { $0 * 0.03125 }), "uint16", "0.03125*(256B+C)", "kPa", 1.0, 0, 2048),
        pidSignal("boost_actual_a", "Actual boost pressure A", "engine", 0x70,
                  gated(0x02, u16at(3) { $0 * 0.03125 }), "uint16", "0.03125*(256D+E)", "kPa", 1.0, 0, 2048),
        pidSignal("wastegate_commanded", "Commanded wastegate position", "engine", 0x72,
                  gated(0x01, at(1) { $0 * 100 / 255 }), "uint8", "B*100/255", "%", 1.0, 0, 100),
        pidSignal("wastegate_actual", "Actual wastegate position", "engine", 0x72,
                  gated(0x02, at(2) { $0 * 100 / 255 }), "uint8", "C*100/255", "%", 1.0, 0, 100),

        // Particulate filter.
        pidSignal("pf_delta_pressure", "Particulate filter differential pressure, bank 1", "engine", 0x7a,
                  gated(0x01, s16at(1) { $0 * 0.01 }), "int16", "0.01*(256B+C signed)", "kPa", 4.0, -327, 327),
        pidSignal("pf_inlet_temp", "Particulate filter inlet temperature", "engine", 0x7c,
                  gated(0x01, u16at(1) { $0 / 10 - 40 }), "uint16", "(256B+C)/10-40", "°C", 4.0, -40, 6513),
        pidSignal("pf_outlet_temp", "Particulate filter outlet temperature", "engine", 0x7c,
                  gated(0x02, u16at(3) { $0 / 10 - 40 }), "uint16", "(256D+E)/10-40", "°C", 4.0, -40, 6513),

        // Run time, in seconds, as four bytes each.
        pidSignal("engine_total_run_time", "Total engine run time", "other", 0x7f,
                  gated(0x01, { d in
                      guard d.count >= 5 else { throw ObdError.unexpected("expected 5 data bytes") }
                      return Double(Int(d[1]) << 24 | Int(d[2]) << 16 | Int(d[3]) << 8 | Int(d[4]))
                  }), "uint32", "256^3*B+256^2*C+256*D+E", "s", 20.0, 0, 4294967295),
        pidSignal("engine_idle_run_time", "Engine run time at idle", "other", 0x7f,
                  gated(0x02, { d in
                      guard d.count >= 9 else { throw ObdError.unexpected("expected 9 data bytes") }
                      return Double(Int(d[5]) << 24 | Int(d[6]) << 16 | Int(d[7]) << 8 | Int(d[8]))
                  }), "uint32", "256^3*F+256^2*G+256*H+I", "s", 20.0, 0, 4294967295),

        // Mass fuel rate, engine and vehicle.
        pidSignal("engine_fuel_rate_mass", "Engine fuel rate (mass)", "fuel", 0x9d,
                  u16at(0) { $0 * 0.02 }, "uint16", "0.02*(256A+B)", "g/s", 1.0, 0, 1311),
        pidSignal("vehicle_fuel_rate_mass", "Vehicle fuel rate (mass)", "fuel", 0x9d,
                  u16at(2) { $0 * 0.02 }, "uint16", "0.02*(256C+D)", "g/s", 1.0, 0, 1311),

        // Transmission. Byte A says which of the two the ECU reports: bit 0 the gear, bit 1 the ratio.
        // (These two masks were the other way round until the data package's parity check; its PID A4
        // entry follows the published table, where the ratio is valid when A1 is set.)
        pidSignal("transmission_gear", "Transmission actual gear", "other", 0xa4,
                  gated(0x01, at(1) { Double(UInt8($0) >> 4) }), "uint8", "B>>4", "gear", 1.0, 0, 15),
        pidSignal("transmission_gear_ratio", "Transmission gear ratio", "other", 0xa4,
                  gated(0x02, u16at(2) { $0 / 1000 }), "uint16", "(256C+D)/1000", "ratio", 1.0, 0, 65),

        // Static maxima the ECU reports once.
        pidSignal("max_lambda", "Maximum equivalence ratio", "fuel", 0x4f,
                  at(0) { $0 }, "uint8", "A", "λ", 300.0, 0, 255),
        pidSignal("max_o2_voltage", "Maximum oxygen sensor voltage", "fuel", 0x4f,
                  at(1) { $0 }, "uint8", "B", "V", 300.0, 0, 255),
        pidSignal("max_o2_current", "Maximum oxygen sensor current", "fuel", 0x4f,
                  at(2) { $0 }, "uint8", "C", "mA", 300.0, 0, 255),
        pidSignal("max_map", "Maximum manifold absolute pressure", "engine", 0x4f,
                  at(3) { $0 * 10 }, "uint8", "10D", "kPa", 300.0, 0, 2550),
        pidSignal("max_maf", "Maximum mass air flow", "engine", 0x50,
                  at(0) { $0 * 10 }, "uint8", "10A", "g/s", 300.0, 0, 2550),

        // Percent torque at five defined points.
        pidSignal("torque_idle", "Engine percent torque at idle", "engine", 0x64,
                  at(0) { $0 - 125 }, "uint8", "A-125", "%", 20.0, -125, 130),
        pidSignal("torque_point1", "Engine percent torque, point 1", "engine", 0x64,
                  at(1) { $0 - 125 }, "uint8", "B-125", "%", 20.0, -125, 130),
        pidSignal("torque_point2", "Engine percent torque, point 2", "engine", 0x64,
                  at(2) { $0 - 125 }, "uint8", "C-125", "%", 20.0, -125, 130),
        pidSignal("torque_point3", "Engine percent torque, point 3", "engine", 0x64,
                  at(3) { $0 - 125 }, "uint8", "D-125", "%", 20.0, -125, 130),
        pidSignal("torque_point4", "Engine percent torque, point 4", "engine", 0x64,
                  at(4) { $0 - 125 }, "uint8", "E-125", "%", 20.0, -125, 130),
    ]

    /// The registry written out above: 149 Mode 01 signals over 102 PIDs, the misfire monitors and the
    /// placeholder. Its keys are what recordings are stored under and do not change.
    static let builtin: [SignalDef] = core + o2Narrow + o2WideVoltage + o2WideCurrent + extended

    // MARK: - Every other documented PID, from the data package
    //
    // The data package defines every Mode 01 PID with a known layout, which is about fifty more than are
    // written out above: the diesel after-treatment set, EGR, the turbocharger and exhaust-temperature
    // banks, NOx sensors, fuel system status. Those are decoded straight from the package's formulas, so
    // a vehicle that supports them shows and records them. The PIDs above keep their closures for now;
    // a test holds each one equal to the package's formula for the same field.

    /// How often a package-defined signal is asked for, by the package's own note of how fast it moves.
    /// Slower than the hand-picked intervals above on purpose: these are the long tail, and every extra
    /// request on a 10-per-second link is taken from the signals a person is actually watching.
    static let packIntervals: [String: TimeInterval] = ["fast": 2.0, "medium": 10.0, "slow": 60.0, "static": 600.0]
    /// The package's PIDs beyond the hand-picked set join the poll in the slow tier at the fastest, and
    /// share the scheduler's long-tail budget: more identifiers, not more traffic.
    static let packFloor: TimeInterval = 60.0

    /// PIDs read once for the vehicle's identity (`VehicleID`), not polled.
    static let identityPids: Set<UInt8> = [0x13, 0x1c, 0x1d, 0x51]

    /// Signals for the package's PIDs that `builtin` does not cover. Numbers and enumerations only: a bit
    /// set or a text field is not one value on a gauge (`DataDecode.decodeFields` reads those).
    static func packSignals(_ package: DataPackage, excluding taken: [SignalDef]) -> [SignalDef] {
        let coveredPids = Set(taken.compactMap { $0.pid }).union(identityPids)
        var keys = Set(taken.map { $0.key })
        var out: [SignalDef] = []
        for pid in package.pids where !coveredPids.contains(pid.id) {
            for field in pid.fields where field.formula != nil && field.flags == nil && field.text == nil {
                // A key is an identity in stored recordings: never let a second definition take one.
                guard keys.insert(field.key).inserted else { continue }
                var def = SignalDef(
                    key: field.key, name: AppLanguage.pick(field.name, field.nameTR),
                    category: pid.category ?? "other", identifier: "01 \(Bytes.hx(Int(pid.id)))",
                    dataType: field.labels == nil ? "formula" : "enum", formula: field.formula ?? "",
                    unit: field.unit ?? "", reference: pid.source ?? j1979,
                    status: .standard, defaultInterval: max(packIntervals[pid.tier ?? ""] ?? 10.0, packFloor),
                    pid: pid.id, mid: nil, tid: nil, lo: field.min, hi: field.max,
                    decoder: { data in
                        // Absent (support bit clear, not-used marker, short answer) is not zero: throw, and
                        // the poll loop records nothing, exactly as the hand-written decoders do.
                        guard let value = try DataDecode.decodeField(field, data)?.number else {
                            throw ObdError.unexpected("field not reported")
                        }
                        return value
                    },
                    notes: field.notes ?? pid.notes ?? "")
                def.labels = field.shownLabels
                out.append(def)
            }
        }
        return out
    }

    static let packOnly: [SignalDef] = packSignals(DataPackage.bundled, excluding: builtin)

    static let all: [SignalDef] = builtin + packOnly

    static let byKey: [String: SignalDef] = Dictionary(all.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

    /// A signal by the key a recording was stored under: this app's own key, or the key the data package
    /// (and the desktop) uses for the same value — `distance_with_mil` finds `distance_mil`.
    static func resolve(_ key: String) -> SignalDef? {
        if let hit = byKey[key] { return hit }
        guard let field = DataPackage.bundled.field(key)?.field else { return nil }
        return ([field.key] + field.aliases).lazy.compactMap { byKey[$0] }.first
    }

    /// The text for an enumerated value (fuel system status, for one). Nil for an ordinary number.
    static func label(_ s: SignalDef, _ value: Double) -> String? {
        guard let labels = s.labels, value.isFinite, abs(value) < 1e15, value == value.rounded() else { return nil }
        return labels[String(Int64(value))]
    }

    /// The key of commanded lambda (PID 44).
    static let lambdaKey = "lambda_commanded"

    /// What to say beside a number that is the end of its PID's range rather than a measurement.
    ///
    /// PID 44 (commanded equivalence ratio) is two bytes, 0 to just under 2. An engine in overrun fuel
    /// cut-off commands no mixture at all, and ECUs send the top of the range (`FF FF`) for it: on the
    /// Audi A3 8Y sessions of 2026-12-11 the value stood at 2.0 on every lift-off. Shown bare, that reads
    /// as an absurdly lean mixture. Only the exact top value is labelled; 1.99 is a number like any other.
    static func rangeNote(_ s: SignalDef, data: [UInt8]) -> String? {
        guard s.key == lambdaKey, s.pid == 0x44, data.count >= 2, data[0] == 0xFF, data[1] == 0xFF else { return nil }
        return String(localized: "LAMBDA_FUEL_CUT")
    }

    static let pollable: [SignalDef] = all.filter { $0.status != .unavailable }

    /// Decodes a full positive response (`41 PID ...` / `46 MID ...`).
    static func decode(_ s: SignalDef, _ payload: [UInt8]) throws -> Double {
        if let mid = s.mid {
            // The same decoder as the monitor-test screen: a record for another monitor in the same answer
            // is skipped, and the value is scaled by its Unit-and-Scaling ID (24 = counts, as sent).
            guard let tid = s.tid, let test = try Mode06.tests(payload, mid: mid).first(where: { $0.tid == tid }) else {
                throw ObdError.unexpected("MID 0x\(Bytes.hx(Int(mid))) has no TID 0x\(Bytes.hx(Int(s.tid ?? 0)))")
            }
            return test.value ?? Double(test.rawValue)
        }
        guard let pid = s.pid, let decoder = s.decoder else {
            throw ObdError.unexpected("signal '\(s.key)' has no decoder")
        }
        return try decoder(try OBD.pidData(payload, pid: pid))
    }

    static var registeredPids: Set<UInt8> { Set(pollable.compactMap { $0.pid }) }
    static var registeredMids: Set<UInt8> { Set(pollable.compactMap { $0.mid }) }
}

/// An ECU's own maximum values (PIDs 4F and 50, SAE J1979-DA): a non-zero byte replaces the default
/// scaling of the PIDs it covers; 00 keeps the default. Read once per ECU at discovery.
///
/// - lambda of 24–2B, 34–3B and 44 = raw × 4F.A / 65535
/// - O2 voltage of 24–2B = raw × 4F.B / 65535 V; O2 current of 34–3B = (raw − 32768) × 4F.C / 32768 mA
/// - MAP (0B) = raw × 4F.D × 10 / 255 kPa; MAF (10) = raw × 50.A × 10 / 65535 g/s
struct ScalingOverride: Equatable {
    var lambda: UInt8 = 0
    var o2Voltage: UInt8 = 0
    var o2Current: UInt8 = 0
    var map: UInt8 = 0
    var maf: UInt8 = 0

    init(pid4F: [UInt8]?, pid50: [UInt8]?) {
        if let d = pid4F, d.count >= 4 { (lambda, o2Voltage, o2Current, map) = (d[0], d[1], d[2], d[3]) }
        if let d = pid50, let a = d.first { maf = a }
    }

    var isDefault: Bool { lambda == 0 && o2Voltage == 0 && o2Current == 0 && map == 0 && maf == 0 }

    /// The value of signal `key` on `pid` from the PID's data bytes under this ECU's scaling; nil when the
    /// default applies (the signal's own decoder stands). FFFF stays "not available".
    func value(pid: UInt8, key: String, _ d: [UInt8]) -> Double? {
        func u16(_ i: Int) -> Double? {
            guard d.count > i + 1, d[i] != 0xFF || d[i + 1] != 0xFF else { return nil }
            return Double(Int(d[i]) << 8 | Int(d[i + 1]))
        }
        switch pid {
        case 0x0B where map != 0:
            return d.first.map { Double($0) * Double(map) * 10 / 255 }
        case 0x10 where maf != 0:
            guard d.count > 1 else { return nil }
            return Double(Int(d[0]) << 8 | Int(d[1])) * Double(maf) * 10 / 65535
        case 0x24...0x2B:
            if key.hasSuffix("_lambda"), lambda != 0 { return u16(0).map { $0 * Double(lambda) / 65535 } }
            if key.hasSuffix("_voltage"), o2Voltage != 0, d.count > 3 {
                return Double(Int(d[2]) << 8 | Int(d[3])) * Double(o2Voltage) / 65535
            }
            return nil
        case 0x34...0x3B:
            if key.hasSuffix("_lambda"), lambda != 0 { return u16(0).map { $0 * Double(lambda) / 65535 } }
            if key.hasSuffix("_current"), o2Current != 0 { return u16(2).map { ($0 - 32768) * Double(o2Current) / 32768 } }
            return nil
        case 0x44 where lambda != 0:
            guard d.count > 1 else { return nil }
            return Double(Int(d[0]) << 8 | Int(d[1])) * Double(lambda) / 65535
        default:
            return nil
        }
    }
}
