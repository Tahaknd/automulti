import Foundation

/// Whether the vehicle is standing still, as far as the vehicle itself says.
///
/// A write or a clear is only sent to a car that is not moving. "No speed reading" used to count as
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
