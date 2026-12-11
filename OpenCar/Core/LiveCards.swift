import Foundation

/// Which announced values get a card on the live screen.
///
/// An ECU family shared between petrol and diesel engines announces PIDs of both: the petrol Audi A3 8Y of
/// 2026-12-11 announced the diesel aftertreatment PID (8B: particulate filter regeneration, all zero).
/// Announced is announced, so the value is read, recorded and listed under "all announced values"; but a
/// card saying "DPF regeneration: 0" on a petrol car is noise at best. The data package marks each PID as
/// belonging to spark-ignition engines, compression-ignition engines, or any (`fuel`); the vehicle says
/// what it burns in PID 51. Where it does not say, nothing is hidden.
enum LiveCards {
    enum Engine: String {
        case spark, compression
    }

    /// What kind of engine a PID 51 fuel type means, where that is certain. Nil (nothing hidden) for
    /// "not reported", bi-fuel and dual-fuel diesel, and anything not listed.
    static func engine(_ fuel: FuelType?) -> Engine? {
        switch fuel {
        case .gasoline, .methanol, .ethanol, .lpg, .cng, .propane, .naturalGas,
             .bifuelGasoline, .bifuelMethanol, .bifuelEthanol, .bifuelLPG, .bifuelCNG, .bifuelPropane,
             .hybridGasoline, .hybridEthanol, .hydrogenCombustion:
            return .spark
        case .diesel, .hybridDiesel:
            return .compression
        default:
            return nil
        }
    }

    /// A pure electric or fuel-cell vehicle has neither kind of engine.
    static func noEngine(_ fuel: FuelType?) -> Bool {
        fuel == .electric || fuel == .fuelCellHydrogen
    }

    /// Signal key -> the engine kind its PID belongs to, for the PIDs the package marks.
    private static let kindByKey: [String: Engine] = {
        var out: [String: Engine] = [:]
        for s in Signals.pollable {
            guard let pid = s.pid, let kind = DataPackage.bundled.pid(pid)?.fuel.flatMap(Engine.init(rawValue:)) else { continue }
            out[s.key] = kind
        }
        return out
    }()

    /// The engine kind a signal belongs to; nil for a value any engine has.
    static func kind(ofKey key: String) -> Engine? { kindByKey[key] }

    /// The keys that get no card on this vehicle.
    static func hidden(keys: [String], fuel: FuelType?) -> Set<String> {
        if noEngine(fuel) { return Set(keys.filter { kindByKey[$0] != nil }) }
        guard let engine = engine(fuel) else { return [] }
        return Set(keys.filter { key in kindByKey[key].map { $0 != engine } ?? false })
    }
}
