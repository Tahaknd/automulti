/// Every line exchanged with the adapter, kept in memory for the current session.
///
/// This is not a nicety: on a real car the only way to tell "the app is broken" from "the adapter answered
/// something odd" is to read what actually went over the wire. The log is the first thing to look at when a
/// connection fails, so it records the failures too.
import Foundation

struct TrafficLine: Identifiable {
    enum Direction: String {
        case tx, rx, info, error
    }

    let id = UUID()
    let at: Date
    let direction: Direction
    let text: String
}

@MainActor
final class TrafficLog: ObservableObject {
    /// What the log screen shows: the most recent lines. Bounded so a long session cannot grow without limit.
    @Published private(set) var lines: [TrafficLine] = []
    private let limit = 2000

    /// What a shared session carries: the session's first lines (handshake, discovery — kept for good) and
    /// a much longer rolling tail. `dropped` counts the lines that fell out between the two, so the payload
    /// can say it is incomplete instead of looking whole.
    private(set) var head: [TrafficLine] = []
    private(set) var tail: [TrafficLine] = []
    private(set) var dropped = 0
    // Together just under the contract's 100 000 traffic lines: a long drive reaches 30 000 in well under an hour.
    private let headLimit = 5000
    private let tailLimit = 93_000

    /// Every line of the current contact on disk, whole (`TrafficSpool`): what the head/tail above cannot keep.
    private(set) var spool: TrafficSpool?

    /// A new contact: its own spool file, named for now; `VehicleSession` renames it to the stored session.
    func startSpool() {
        spool?.close()
        spool = TrafficSpool(name: UUID().uuidString)
    }

    func record(_ direction: TrafficLine.Direction, _ text: String) {
        let line = TrafficLine(at: Date(), direction: direction, text: text)
        spool?.append(at: line.at, dir: direction.rawValue, text: text)
        lines.append(line)
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
        if head.count < headLimit {
            head.append(line)
        } else {
            tail.append(line)
            if tail.count > tailLimit + 1000 {  // trim in steps, not one element per line
                let cut = tail.count - tailLimit
                tail.removeFirst(cut)
                dropped += cut
            }
        }
    }

    /// Everything kept for sharing, in order.
    var archived: [TrafficLine] { head + tail }

    /// Callable from any context, including the adapter actor.
    nonisolated func log(_ direction: TrafficLine.Direction, _ text: String) {
        Task { @MainActor in self.record(direction, text) }
    }

    func clear() {
        spool?.close()
        spool = nil
        lines.removeAll()
        head.removeAll()
        tail.removeAll()
        dropped = 0
    }

    var asText: String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return lines.map { "\(f.string(from: $0.at))\t\($0.direction.rawValue)\t\($0.text)" }.joined(separator: "\n")
    }
}
