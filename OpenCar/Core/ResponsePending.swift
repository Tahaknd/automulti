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

    // MARK: - Busy, repeat request (ISO 15765-4 Figure 4)

    /// A read some ECU answered with `7F xx 21` is sent again after at least this long…
    static let busyWait: TimeInterval = 0.2
    /// …and at most this many times: a compliant ECU answers within five repeats (≈ 1250 ms worst case).
    static let busyRepeats = 5

    /// The answers of each sender, in the order the senders first appeared.
    private static func bySource(_ responses: [EcuResponse]) -> [(source: String, frames: [EcuResponse])] {
        var order: [String] = []
        var frames: [String: [EcuResponse]] = [:]
        for r in responses {
            if frames[r.source] == nil { order.append(r.source) }
            frames[r.source, default: []].append(r)
        }
        return order.map { ($0, frames[$0] ?? []) }
    }

    private static func busy(_ frames: [EcuResponse]) -> Bool {
        if case .retry = run(frames.map(\.payload)) { return true }
        return false
    }

    /// Whether any one ECU said busy, repeat request: then the request is repeated, even when others
    /// answered.
    static func anyBusy(_ responses: [EcuResponse]) -> Bool {
        bySource(responses).contains { busy($0.frames) }
    }

    /// The answers after a repeat: an ECU that answered before keeps that answer; an ECU that was busy
    /// takes what it said this time (if it said anything); an ECU heard only now is added.
    static func merge(_ kept: [EcuResponse], _ again: [EcuResponse]) -> [EcuResponse] {
        let before = bySource(kept)
        let now = Dictionary(bySource(again).map { ($0.source, $0.frames) }, uniquingKeysWith: { a, _ in a })
        var merged: [EcuResponse] = []
        for (source, frames) in before {
            merged += busy(frames) ? (now[source] ?? frames) : frames
        }
        let known = Set(before.map(\.source))
        merged += bySource(again).filter { !known.contains($0.source) }.flatMap(\.frames)
        return merged
    }

    /// Sends a read, and while any ECU says busy waits `busyWait` and sends it again, up to `busyRepeats`
    /// times, merging per ECU. Only for reads: a write is never repeated by this.
    static func repeatingBusy(_ ask: () async throws -> [EcuResponse]) async throws -> [EcuResponse] {
        var responses = try await ask()
        var repeats = 0
        while repeats < busyRepeats, anyBusy(responses) {
            try await Task.sleep(nanoseconds: UInt64(busyWait * 1_000_000_000))
            responses = merge(responses, try await ask())
            repeats += 1
        }
        return responses
    }

    /// How much longer to listen after a block that showed `count` pending frames and no final answer.
    static func extraWait(pendingSeen count: Int) -> TimeInterval {
        count > 0 && count <= maxPending ? p2Star + 0.5 : 0
    }
}
