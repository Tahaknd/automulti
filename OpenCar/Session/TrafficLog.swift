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
    @Published private(set) var lines: [TrafficLine] = []
    /// Bounded so a long session cannot grow without limit.
    private let limit = 2000

    func record(_ direction: TrafficLine.Direction, _ text: String) {
        lines.append(TrafficLine(at: Date(), direction: direction, text: text))
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
    }

    /// Callable from any context, including the adapter actor.
    nonisolated func log(_ direction: TrafficLine.Direction, _ text: String) {
        Task { @MainActor in self.record(direction, text) }
    }

    func clear() { lines.removeAll() }

    var asText: String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return lines.map { "\(f.string(from: $0.at))\t\($0.direction.rawValue)\t\($0.text)" }.joined(separator: "\n")
    }
}
