import Foundation

/// The gauge dashboard: which readings get a dial, their scales, normal ranges and thresholds, and the
/// statistics of the last readings. The same table as the desktop app's `lib/gauges.ts`.
///
/// The ranges are general guidance, not the manufacturer's limits for a given engine; the detail screen says so.
enum Gauges {
    enum Level: Equatable { case normal, warning, critical, unknown }

    struct Threshold: Equatable {
        var above: Double? = nil
        var below: Double? = nil
    }

    struct Spec: Identifiable, Equatable {
        let key: String // a signal key, or `boost` (derived from MAP and barometric pressure)
        let nameKey: String // localization key
        let unit: String
        let min: Double
        let max: Double
        let ticks: [Double]
        let normal: ClosedRange<Double>
        var warn = Threshold()
        var critical = Threshold()
        let digits: Int
        let aboutKey: String
        var dial = true
        var id: String { key }
    }

    static let atmosphereKPa = 101.3

    static let dials: [Spec] = [
        Spec(key: "rpm", nameKey: "GAUGE_RPM", unit: "rpm", min: 0, max: 8000, ticks: [0, 2000, 4000, 6000, 8000],
             normal: 600...4500, warn: .init(above: 5500), critical: .init(above: 6500), digits: 0, aboutKey: "GAUGE_RPM_ABOUT"),
        Spec(key: "vehicle_speed", nameKey: "GAUGE_SPEED", unit: "km/h", min: 0, max: 220, ticks: [0, 40, 80, 120, 160, 200],
             normal: 0...130, digits: 0, aboutKey: "GAUGE_SPEED_ABOUT"),
        Spec(key: "coolant_temp", nameKey: "GAUGE_COOLANT", unit: "°C", min: -20, max: 130, ticks: [-20, 30, 90, 130],
             normal: 75...105, warn: .init(above: 108, below: 60), critical: .init(above: 115), digits: 0, aboutKey: "GAUGE_COOLANT_ABOUT"),
        Spec(key: "boost", nameKey: "GAUGE_BOOST", unit: "bar", min: -1, max: 2, ticks: [-1, 0, 1, 2],
             normal: -1...1.3, warn: .init(above: 1.6), critical: .init(above: 1.9), digits: 2, aboutKey: "GAUGE_BOOST_ABOUT"),
    ]

    static let bars: [Spec] = [
        Spec(key: "throttle", nameKey: "GAUGE_THROTTLE", unit: "%", min: 0, max: 100, ticks: [], normal: 0...100, digits: 0, aboutKey: "GAUGE_THROTTLE_ABOUT", dial: false),
        Spec(key: "engine_load", nameKey: "GAUGE_LOAD", unit: "%", min: 0, max: 100, ticks: [], normal: 0...90, digits: 0, aboutKey: "GAUGE_LOAD_ABOUT", dial: false),
        Spec(key: "module_voltage", nameKey: "GAUGE_BATTERY", unit: "V", min: 10, max: 16, ticks: [], normal: 12.2...14.8,
             warn: .init(above: 15.0, below: 12.0), critical: .init(above: 15.5, below: 11.5), digits: 1, aboutKey: "GAUGE_BATTERY_ABOUT", dial: false),
        Spec(key: "intake_air_temp", nameKey: "GAUGE_INTAKE", unit: "°C", min: -20, max: 80, ticks: [], normal: -20...60,
             warn: .init(above: 65), digits: 0, aboutKey: "GAUGE_INTAKE_ABOUT", dial: false),
        Spec(key: "oil_temp", nameKey: "GAUGE_OIL", unit: "°C", min: 0, max: 150, ticks: [], normal: 70...120,
             warn: .init(above: 130), critical: .init(above: 140), digits: 0, aboutKey: "GAUGE_OIL_ABOUT", dial: false),
    ]

    static func level(_ v: Double?, _ spec: Spec) -> Level {
        guard let v, v.isFinite else { return .unknown }
        let c = spec.critical, w = spec.warn
        if let a = c.above, v >= a { return .critical }
        if let b = c.below, v <= b { return .critical }
        if let a = w.above, v >= a { return .warning }
        if let b = w.below, v <= b { return .warning }
        return .normal
    }

    /// 0...1 of the sweep, clamped.
    static func fraction(_ v: Double, _ spec: Spec) -> Double {
        guard spec.max > spec.min else { return 0 }
        return Swift.min(1, Swift.max(0, (v - spec.min) / (spec.max - spec.min)))
    }

    /// Boost in bar from MAP and barometric pressure (kPa); standard atmosphere when the car gives no baro.
    static func boost(map: Double?, baro: Double?) -> Double? {
        guard let map else { return nil }
        return (map - (baro ?? atmosphereKPa)) / 100
    }

    /// The current value of a gauge from the latest readings by key.
    static func value(_ spec: Spec, _ latest: [String: Double]) -> Double? {
        spec.key == "boost" ? boost(map: latest["map"], baro: latest["baro"]) : latest[spec.key]
    }

    /// Whether the car gives what the gauge needs.
    static func available(_ spec: Spec, keys: Set<String>) -> Bool {
        spec.key == "boost" ? keys.contains("map") : keys.contains(spec.key)
    }

    struct Stats: Equatable {
        var min: Double?
        var max: Double?
        var avg: Double?
        var now: Double?
        var last: [Double] = []
    }

    static func stats(_ values: [Double], last n: Int = 60) -> Stats {
        let v = Array(values.filter(\.isFinite).suffix(n))
        guard let first = v.first else { return Stats() }
        return Stats(min: v.min(), max: v.max(), avg: v.reduce(0, +) / Double(v.count), now: v.last ?? first, last: v)
    }

    /// Keeps the last `capacity` values of each gauge; fed from the readings as they arrive.
    struct History: Equatable {
        var capacity = 60
        private(set) var values: [String: [Double]] = [:]
        private var lastAt: [String: Date] = [:]

        init(capacity: Int = 60) { self.capacity = capacity }

        /// Adds a value once per reading time (the same reading seen twice is not counted twice).
        mutating func add(_ key: String, _ value: Double, at: Date) {
            if let prev = lastAt[key], prev >= at { return }
            lastAt[key] = at
            var arr = values[key, default: []]
            arr.append(value)
            if arr.count > capacity { arr.removeFirst(arr.count - capacity) }
            values[key] = arr
        }

        func series(_ key: String) -> [Double] { values[key] ?? [] }
    }
}
