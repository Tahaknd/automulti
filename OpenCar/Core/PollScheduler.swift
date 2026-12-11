import Foundation

/// Decides which requests the live poll sends next.
///
/// The link carries about ten requests a second and every one of them is taken from something. The
/// hand-picked signals (engine speed, road speed, trims) are what a person watches; the fifty-odd PIDs the
/// data package adds are the long tail, worth having and not worth slowing the first group for. Three rules:
///
/// - A core request goes out whenever it is due, as it always did.
/// - Long-tail requests share a budget: at most `longTailBudget` per pass, taken in turn from those that are
///   due. So the first pass after connecting does not send all of them at once, and on a saturated link
///   they cost one slot per pass instead of doubling its length.
/// - A request counts as asked when it is handed out, not when it is answered, and an identifier the ECU
///   announced but does not answer is asked less and less: after `missLimit` misses in a row its interval
///   is multiplied by `backoff` until it answers again.
struct PollScheduler {
    struct Entry: Equatable {
        let request: [UInt8]
        /// Seconds between two requests when it answers.
        let interval: TimeInterval
        let longTail: Bool
    }

    private struct State {
        var lastSent: Date?
        var misses = 0
        var refusals = 0
        var dropped = false
    }

    let entries: [Entry]
    let longTailBudget: Int
    let missLimit: Int
    let backoff: Double
    private var state: [[UInt8]: State] = [:]
    /// Where the round-robin over the long tail continues.
    private var cursor = 0

    init(entries: [Entry], longTailBudget: Int = 1, missLimit: Int = 3, backoff: Double = 10) {
        // One entry per request; the first definition wins.
        var seen = Set<[UInt8]>()
        self.entries = entries.filter { seen.insert($0.request).inserted }
        self.longTailBudget = max(0, longTailBudget)
        self.missLimit = max(1, missLimit)
        self.backoff = max(1, backoff)
    }

    /// The interval in force for a request: its own, or the backed-off one while it stays silent.
    func effectiveInterval(_ entry: Entry) -> TimeInterval {
        (state[entry.request]?.misses ?? 0) >= missLimit ? entry.interval * backoff : entry.interval
    }

    func isDue(_ entry: Entry, at now: Date) -> Bool {
        if state[entry.request]?.dropped == true { return false }
        guard let last = state[entry.request]?.lastSent else { return true }
        return now.timeIntervalSince(last) >= effectiveInterval(entry)
    }

    /// The requests of one pass, in definition order: every core request that is due, then at most
    /// `longTailBudget` long-tail requests that are due. Each is marked as asked at `now`.
    mutating func nextPass(at now: Date) -> [[UInt8]] {
        var out: [[UInt8]] = []
        for entry in entries where !entry.longTail && isDue(entry, at: now) {
            out.append(entry.request)
        }
        let tail = entries.filter(\.longTail)
        if !tail.isEmpty, longTailBudget > 0 {
            var taken = 0
            var looked = 0
            while taken < longTailBudget, looked < tail.count {
                let entry = tail[cursor % tail.count]
                cursor = (cursor + 1) % tail.count
                looked += 1
                if isDue(entry, at: now) {
                    out.append(entry.request)
                    taken += 1
                }
            }
        }
        for request in out { state[request, default: State()].lastSent = now }
        return out
    }

    /// The request was answered with something that belongs to it.
    mutating func answered(_ request: [UInt8]) {
        state[request, default: State()].misses = 0
        state[request, default: State()].refusals = 0
    }

    /// The request got no usable answer (silence, an adapter error, a refusal).
    mutating func missed(_ request: [UInt8]) {
        state[request, default: State()].misses += 1
    }

    func misses(_ request: [UInt8]) -> Int { state[request]?.misses ?? 0 }

    /// The ECU itself said it does not have this identifier ("request out of range"), or left it out of an
    /// answer it gave. Counted apart from `missed`: silence, a busy ECU, an adapter error and a refusal
    /// that depends on the vehicle's state (ignition, engine running) never add up to a drop. After
    /// `missLimit` of these with no answer in between the request is dropped; true when this call did it.
    @discardableResult
    mutating func refused(_ request: [UInt8]) -> Bool {
        state[request, default: State()].refusals += 1
        guard state[request]?.dropped != true, (state[request]?.refusals ?? 0) >= missLimit else { return false }
        drop(request)
        return true
    }

    func refusals(_ request: [UInt8]) -> Int { state[request]?.refusals ?? 0 }

    /// Not asked again by this scheduler (which lives as long as one connection). For a request the ECU
    /// keeps turning down while it answers the others: asking less often would only repeat the refusal.
    mutating func drop(_ request: [UInt8]) {
        state[request, default: State()].dropped = true
    }

    func isDropped(_ request: [UInt8]) -> Bool { state[request]?.dropped == true }
}
