import Foundation

/// What to do with the frames one ECU sends in answer to one request (ISO 14229-1, NRC 0x78 and 0x21).
///
/// `7F <sid> 78` is not an answer: the ECU is saying it needs longer. The request is never sent again
/// while that is outstanding — the ECU is working on it, and a second copy of a write would be a second
/// write. `7F <sid> 21` is the opposite: the ECU did not start, and the same request may be repeated
/// (a read, here; a write is not repeated blindly).
enum ResponsePending {
    enum Step: Equatable {
        /// Response pending: keep listening, up to P2* more.
        case wait
        /// Busy, repeat request: send the same request again.
        case retry
        /// The answer, positive or negative.
        case final([UInt8])
    }

    enum Outcome: Equatable {
        case final([UInt8], pendingCount: Int)
        /// The frame that asked for a repeat; the caller sends the request again.
        case retry(after: [UInt8], pendingCount: Int)
        /// Pending was announced and nothing followed within P2*. Not a refusal: the outcome is unknown.
        case timedOut(pendingCount: Int)
        case nothing
    }

    /// P2*server: how long an ECU may take after each response-pending frame (ISO 14229-2 default).
    static let p2Star: TimeInterval = 5.0
    /// Pending frames tolerated for one request before giving up on it; an ECU that keeps asking for
    /// more time for half a minute is not going to answer a diagnostic read.
    static let maxPending = 6

    static func step(_ frame: [UInt8]) -> Step {
        guard frame.count >= 3, frame[0] == 0x7F else { return .final(frame) }
        switch frame[2] {
        case 0x78: return .wait
        case 0x21: return .retry
        default: return .final(frame)
        }
    }

    /// Runs the frames of one ECU in the order they arrived.
    static func run(_ frames: [[UInt8]]) -> Outcome {
        var pending = 0
        for frame in frames {
            switch step(frame) {
            case .wait: pending += 1
            case .retry: return .retry(after: frame, pendingCount: pending)
            case .final(let answer): return .final(answer, pendingCount: pending)
            }
        }
        return pending > 0 ? .timedOut(pendingCount: pending) : .nothing
    }

    /// How much longer to listen after a block that showed `count` pending frames and no final answer.
    static func extraWait(pendingSeen count: Int) -> TimeInterval {
        count > 0 && count <= maxPending ? p2Star + 0.5 : 0
    }
}
