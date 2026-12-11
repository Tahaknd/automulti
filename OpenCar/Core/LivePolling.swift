import Foundation

/// Several Mode 01 PIDs in one request (SAE J1979 on ISO 15765-4: up to six), and what comes back.
///
/// `01 0C 0D 11 04 0B 0E` is one single frame; each ECU answers with one message, `41 0C aa bb 0D cc 11 dd …`,
/// carrying the PIDs it supports and leaving out the rest. Nothing in the answer says where one PID's data
/// ends: it is walked with each PID's length, and a PID whose length is not known ends the walk. CAN only —
/// K-line and J1850 carry one PID per request.
enum MultiPID {
    /// `01` and six PIDs are the seven bytes of one CAN single frame. A functional request may not be
    /// longer (ISO 15765-4), whatever the adapter: a plain ELM327 sends one frame, and an STN segments
    /// only physical requests.
    static let maxPerRequest = 6
    /// The longest answer asked for in one request, in bytes after `41`: five CAN frames. An ELM327 prints
    /// every frame as a line into a small buffer (`BUFFER FULL` beyond it), and a long answer costs time.
    static let maxAnswerBytes = 30

    static func request(_ pids: [UInt8]) -> [UInt8] { [0x01] + pids }

    struct Split: Equatable {
        /// PID → its data bytes, for the PIDs walked to the end.
        var data: [UInt8: [UInt8]] = [:]
        /// The whole answer was walked: no unknown PID, no PID that was not asked for, nothing cut short.
        var complete = false
    }

    /// Walks one ECU's answer (`41 …`) to a request for `requested`. `length` is the number of data bytes
    /// of a PID from this ECU, nil when not known. The walk stops at the first PID that was not asked for,
    /// is repeated, has no known length or is cut short; what was walked before it is kept.
    static func split(_ payload: [UInt8], requested: [UInt8], length: (UInt8) -> Int?) -> Split {
        var out = Split()
        guard payload.first == 0x41 else { return out }
        var at = 1
        while at < payload.count {
            let pid = payload[at]
            guard requested.contains(pid), out.data[pid] == nil, let n = length(pid), n > 0,
                  at + 1 + n <= payload.count else { return out }
            out.data[pid] = Array(payload[(at + 1)..<(at + 1 + n)])
            at += 1 + n
        }
        out.complete = !out.data.isEmpty
        return out
    }

    /// Every ECU's answer to a multi-PID request as the single-PID answers they stand for
    /// (`41 <pid> <data>` per ECU and PID), in the order asked. `complete` is false when some ECU's answer
    /// could not be walked to its end.
    static func singles(_ responses: [EcuResponse], requested: [UInt8],
                        length: (_ ecu: String, _ pid: UInt8) -> Int?) -> (byPID: [UInt8: [EcuResponse]], complete: Bool) {
        var byPID: [UInt8: [EcuResponse]] = [:]
        var complete = true
        for r in responses where r.payload.first == 0x41 {
            let split = split(r.payload, requested: requested) { length(r.source, $0) }
            if !split.complete { complete = false }
            for pid in requested {
                if let data = split.data[pid] {
                    byPID[pid, default: []].append(EcuResponse(source: r.source, payload: [0x41, pid] + data))
                }
            }
        }
        return (byPID, complete)
    }
}

/// How often each live value is asked for.
///
/// A drive recorder needs engine speed, road speed, pedal and load several times a second; a coolant
/// temperature every couple of seconds is plenty, and an odometer once in a while. Before this the poll
/// was close to a round robin, one PID per request, and on a Bluetooth clone that answers in 63 ms the
/// "fast" values came every 3.6 s.
enum LiveTier: Int, Comparable, CaseIterable {
    /// What the drive is judged by: engine speed, road speed, throttle / pedal, load, manifold pressure,
    /// ignition timing, commanded lambda and short-term trim, fuel rate, gear.
    case core
    /// Values that move in seconds: temperatures, long-term trim, voltages, oxygen sensors, torque, boost.
    case medium
    /// Values that move in minutes: fuel level, ambient, barometric pressure, distances, counters.
    case slow
    /// Values that do not move during a drive.
    case fixed

    static func < (a: LiveTier, b: LiveTier) -> Bool { a.rawValue < b.rawValue }

    /// Seconds between two readings.
    var interval: TimeInterval {
        switch self {
        case .core: return 0.4
        case .medium: return 2.0
        case .slow: return 15.0
        case .fixed: return 60.0
        }
    }

    /// Engine speed, road speed, load, throttle, pedal: with one PID per request these go first.
    static let firstFive: Set<UInt8> = [0x0C, 0x0D, 0x04, 0x11, 0x49]
    /// Their interval with one PID per request: more often would leave nothing for the rest.
    static let singleCoreInterval: TimeInterval = 1.0

    /// The core set, by Mode 01 PID.
    static let corePIDs: Set<UInt8> = [
        0x0C, 0x0D,             // engine speed, vehicle speed
        0x11, 0x49, 0x5A,       // throttle, accelerator pedal D, relative pedal
        0x04, 0x0B, 0x10,       // load, manifold pressure, mass air flow
        0x0E,                   // ignition timing
        0x06, 0x08, 0x44,       // short-term trims, commanded lambda
        0x5E, 0xA4,             // fuel rate, gear
    ]

    /// The tier of a Mode 01 PID: the core set, otherwise by the data package's note of how fast the
    /// value moves (`fast` / `medium` → seconds, `slow` → minutes, `static` → fixed).
    static func of(pid: UInt8, package: DataPackage = .bundled) -> LiveTier {
        if corePIDs.contains(pid) { return .core }
        switch package.pid(pid)?.tier {
        case "slow": return .slow
        case "static": return .fixed
        default: return .medium
        }
    }
}

/// Decides what the live poll asks next: one request at a time, the one whose reading is due soonest, and
/// on CAN up to six PIDs of one ECU together.
///
/// - Every entry has an interval (`LiveTier`). Of the entries that are due, the one that is latest in
///   terms of its own interval goes first, so when the link cannot carry everything all values get later
///   by the same factor instead of the slow ones never being read.
/// - With multi-PID requests switched on, the request for that entry is filled with other PIDs of the
///   same ECU that are due (or nearly: `earlyShare`, so a tier stays together), in the same order, up to
///   `MultiPID.maxPerRequest` and `MultiPID.maxAnswerBytes`.
/// - A PID joins a multi-PID request only once it has answered alone, which is also where its length from
///   that ECU is learnt (`learned`): PIDs 06–09 are one or two bytes depending on the ECU.
/// - A request counts as asked when it is handed out. An entry that stays unanswered is asked less often
///   after `missLimit` misses in a row (`backoff` times its interval, `longestBackoff` at most) and at its own pace again from its
///   next answer. It is never dropped: with the ignition on and the engine off half the PIDs answer
///   nothing, and they must be back when the engine runs.
struct LiveScheduler {
    struct Entry: Equatable {
        /// `01 <pid>` or `06 <mid>`.
        let request: [UInt8]
        let interval: TimeInterval
        /// The ECU whose answer is used, for a Mode 01 PID. Only PIDs of one ECU share a request.
        var ecu: String? = nil
    }

    enum Capability: Equatable {
        /// Not tried yet on this connection.
        case unknown
        case works
        /// Tried and not usable (the car or the adapter), or not CAN: one PID per request.
        case off
    }

    private struct State {
        var lastSent: Date?
        var misses = 0
        /// Data bytes of this PID from its ECU, once it has answered alone.
        var length: Int?
        /// Left out of multi-PID answers while it answers alone: asked alone from then on.
        var solo = false
        var leftOut = 0
    }

    let entries: [Entry]
    let missLimit: Int
    let backoff: Double
    /// An entry due within this share of its interval may ride along with one that is due now.
    let earlyShare: Double
    private(set) var capability: Capability
    private var state: [[UInt8]: State] = [:]
    /// Multi-PID requests that nobody answered while a PID of them then answered alone.
    private var strikes = 0
    /// One PID per request: the last request handed out was one of the first five.
    private var lastWasFirst = false
    static let strikeLimit = 2

    init(entries: [Entry], multiPID: Bool, missLimit: Int = 3, backoff: Double = 10, earlyShare: Double = 0.25) {
        var seen = Set<[UInt8]>()
        self.entries = entries.filter { seen.insert($0.request).inserted }
        self.capability = multiPID ? .unknown : .off
        self.missLimit = max(1, missLimit)
        self.backoff = max(1, backoff)
        self.earlyShare = earlyShare
    }

    /// With one PID per request (multi-PID not possible, or found not to work): the five values a drive is
    /// judged by go first when due, about once a second, and take turns with whatever else is waiting, so
    /// they use at most every other request. Seen on the owner's Audi A3 8Y (2026-12-11), where some sixty
    /// values took near-equal turns and engine speed came every 5–9 s.
    func isFirst(_ entry: Entry) -> Bool {
        capability == .off && entry.request.count == 2 && entry.request[0] == 0x01 && LiveTier.firstFive.contains(entry.request[1])
    }

    private func baseInterval(_ entry: Entry) -> TimeInterval {
        isFirst(entry) ? max(entry.interval, LiveTier.singleCoreInterval) : entry.interval
    }

    func effectiveInterval(_ entry: Entry) -> TimeInterval {
        let base = baseInterval(entry)
        guard (state[entry.request]?.misses ?? 0) >= missLimit else { return base }
        return min(base * backoff, max(base, Self.longestBackoff))
    }
    /// A silent entry is never asked less often than this (or than its own interval): when the engine is
    /// started, its values are back within seconds.
    static let longestBackoff: TimeInterval = 20

    /// When the entry's next reading is due; the distant past when it was never asked.
    func due(_ entry: Entry) -> Date {
        guard let last = state[entry.request]?.lastSent else { return .distantPast }
        return last.addingTimeInterval(effectiveInterval(entry))
    }

    /// Whether the entry can share a request: a Mode 01 PID with an ECU, answered alone before, not
    /// marked solo, and answering at the moment.
    private func groupable(_ entry: Entry) -> Bool {
        guard entry.request.count == 2, entry.request[0] == 0x01, entry.ecu != nil,
              let s = state[entry.request], s.length != nil, !s.solo, s.misses == 0 else { return false }
        return true
    }

    /// The next request: `[]` when nothing is due, one entry's request, or several Mode 01 PIDs of one
    /// ECU (each as `01 <pid>`) to be asked in one multi-PID request. Marked as asked at `now`.
    ///
    /// While the capability is unknown the first group has two PIDs: that is the probe, and its result is
    /// reported with `probed`.
    mutating func next(at now: Date) -> [[UInt8]] {
        // Never asked first (in definition order), then by how late the reading is, measured in its own
        // intervals: when the link cannot carry everything, every value gets later by the same factor and
        // the core set stays the most frequent.
        func lateness(_ entry: Entry) -> Double {
            guard state[entry.request]?.lastSent != nil else { return .infinity }
            return now.timeIntervalSince(due(entry)) / effectiveInterval(entry)
        }
        func ranked(_ list: [(offset: Int, element: Entry)]) -> [Entry] {
            list.map { (offset: $0.offset, element: $0.element, late: lateness($0.element)) }
                .sorted { $0.late != $1.late ? $0.late > $1.late : $0.offset < $1.offset }
                .map(\.element)
        }
        let indexed = entries.enumerated().map { (offset: $0.offset, element: $0.element) }
        let waiting = indexed.filter { due($0.element) <= now }
        var pool = waiting
        if capability == .off {
            let first = waiting.filter { isFirst($0.element) }, rest = waiting.filter { !isFirst($0.element) }
            if !first.isEmpty, !rest.isEmpty {
                pool = lastWasFirst ? rest : first
            }
            lastWasFirst = pool.first.map { isFirst($0.element) } ?? false
        }
        guard let head = ranked(pool).first else { return [] }
        var out = [head.request]
        if capability != .off, groupable(head) {
            let limit = capability == .unknown ? 2 : MultiPID.maxPerRequest
            var bytes = 1 + (state[head.request]?.length ?? 0)
            // A rider may be a little early (`earlyShare` of its interval): that is what keeps a tier in
            // step, so that the same PIDs share a request every time and their values carry one time.
            let riders = ranked(indexed.filter {
                $0.element.request != head.request && $0.element.ecu == head.ecu && groupable($0.element)
                    && due($0.element) <= now.addingTimeInterval(effectiveInterval($0.element) * earlyShare)
            })
            for rider in riders where out.count < limit {
                let size = 1 + (state[rider.request]?.length ?? 0)
                guard bytes + size <= MultiPID.maxAnswerBytes else { continue }
                bytes += size
                out.append(rider.request)
            }
        }
        for request in out { state[request, default: State()].lastSent = now }
        return out
    }

    /// The earliest moment at which something is due, for a poll that has nothing to ask right now.
    func nextDue() -> Date? { entries.map(due).min() }

    /// The entry answered alone with `length` data bytes (nil for a Mode 06 monitor).
    mutating func answered(_ request: [UInt8], length: Int? = nil) {
        state[request, default: State()].misses = 0
        if let length, length > 0 { state[request, default: State()].length = length }
    }

    /// The entry answered inside a multi-PID request.
    mutating func answeredInGroup(_ request: [UInt8]) {
        state[request, default: State()].misses = 0
        state[request, default: State()].leftOut = 0
    }

    mutating func missed(_ request: [UInt8]) {
        state[request, default: State()].misses += 1
    }

    func misses(_ request: [UInt8]) -> Int { state[request]?.misses ?? 0 }
    func length(_ request: [UInt8]) -> Int? { state[request]?.length }
    func isSolo(_ request: [UInt8]) -> Bool { state[request]?.solo ?? false }

    /// The PID was missing from a multi-PID answer and then answered alone. The second time it is asked
    /// alone from then on; true when this call decided that.
    @discardableResult
    mutating func leftOutButAnswersAlone(_ request: [UInt8]) -> Bool {
        state[request, default: State()].leftOut += 1
        guard state[request]?.solo != true, (state[request]?.leftOut ?? 0) >= 2 else { return false }
        state[request, default: State()].solo = true
        return true
    }

    /// The result of the probe (the first two-PID request).
    mutating func probed(works: Bool) {
        guard capability == .unknown else { return }
        capability = works ? .works : .off
    }

    /// A multi-PID request got no usable answer from anybody, and one of its PIDs then answered alone:
    /// the request is the problem, not the car. After `strikeLimit` of these multi-PID requests are
    /// switched off for the connection; true when this call did it.
    @discardableResult
    mutating func groupFailedButSingleAnswers() -> Bool {
        strikes += 1
        guard capability != .off, strikes >= Self.strikeLimit else { return false }
        capability = .off
        return true
    }

    /// A multi-PID request was answered as asked.
    mutating func groupWorked() { strikes = 0 }
}
