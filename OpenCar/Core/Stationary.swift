import Foundation

/// Whether the vehicle is standing still, as far as the vehicle itself says.
///
/// A write to a control unit is only sent to a car that is not moving, unless `WhileDriving` lists the unit.
/// "No speed reading" used to count as
/// standing still, which is the wrong way round: a car whose speed cannot be read is a car whose speed is
/// not known. Unknown is its own answer here and it blocks, exactly like moving.
enum Stationary {
    enum Verdict: Equatable {
        case stationary
        case moving(Double)
        /// No ECU gave a road speed that could be read.
        case unknown

        var allowsWrites: Bool { self == .stationary }
    }

    /// The request: SAE J1979 Mode 01 PID 0D, vehicle speed.
    static let request: [UInt8] = [0x01, 0x0D]
    /// Below this many km/h a car counts as standing (PID 0D has a resolution of 1 km/h).
    static let limit: Double = 1
    /// How old a polled reading may be and still count.
    static let maxAge: TimeInterval = 3

    /// From the answers to a `01 0D` sent just now. Every ECU that answers is believed: if any of them
    /// reports movement, the car is moving.
    static func verdict(_ responses: [EcuResponse]) -> Verdict {
        let speeds = responses.compactMap { r -> Double? in
            guard let data = try? OBD.pidData(r.payload, pid: 0x0D), let first = data.first else { return nil }
            return Double(first)
        }
        guard let fastest = speeds.max() else { return .unknown }
        return fastest < limit ? .stationary : .moving(fastest)
    }

    /// From a polled reading: its value and when it was taken. Too old, or none at all, is unknown.
    static func verdict(speed: Double?, takenAt: Date?, now: Date = Date()) -> Verdict {
        guard let speed, let takenAt, now.timeIntervalSince(takenAt) <= maxAge, speed.isFinite else { return .unknown }
        return speed < limit ? .stationary : .moving(speed)
    }
}

/// What may be written while the car is moving (owner, 2027-01-01: a passenger may operate the app). The same rule as
/// the desktop's `services/while_driving.py`: control units known to be comfort or information units. Engine,
/// transmission, brakes, steering, airbag, driver assistance, the gateway and every unit whose role is not known
/// wait for 0 km/h, because a write there can take away drive, braking or steering assistance. An allowlist on
/// purpose. Reads and the OBD clear (Mode 04) do not depend on the speed at all.
enum WhileDriving {
    /// Parking aid, body, cluster, doors, climate, connectivity, reversing camera, infotainment.
    static let vag: Set<String> = ["70A", "70E", "714", "73E", "73F", "74A", "74B", "746", "767", "769", "773"]
    /// BDC, KOMBI, head unit, IHKA (D-CAN address).
    static let bmw: Set<String> = ["40", "60", "63", "78"]
    /// UCH, the body controller of Renault and Dacia; allowed whatever the make is known to be, as on the desktop.
    static let anyMake: Set<String> = ["745"]

    static func allows(_ request: String, family: ScanFamily?) -> Bool {
        let id = request.uppercased()
        if anyMake.contains(id) { return true }
        switch family {
        case .vag: return vag.contains(id)
        case .bmw: return id.hasPrefix("6F1:") && bmw.contains(String(id.dropFirst(4)))
        default: return false
        }
    }
}

extension Stationary.Verdict {
    /// Whether a write to `request` may go out at this speed. An unknown speed never allows one.
    func allowsWrite(to request: String, family: ScanFamily?) -> Bool {
        if case .moving = self { return WhileDriving.allows(request, family: family) }
        return allowsWrites
    }
}
