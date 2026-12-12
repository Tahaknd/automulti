import Foundation

/// Finds out how to talk to the vehicle: which ELM protocol, and whether it answers the classic OBD
/// services or only OBD on UDS.
///
/// The adapter's automatic search (`ATSP0`) is tried first. It validates a protocol with `01 00`, so on a
/// car that speaks only OBD on UDS, and on some adapters whose search simply gives up, it ends in
/// UNABLE TO CONNECT or NO DATA. Then every protocol is tried by hand in the order of the package's
/// notes (`elm327/commands.json`): `ATTP p`, `01 00`, and on a CAN protocol that acknowledged the frame
/// the OBD-on-UDS probes. Everything sent is a read or an adapter-local command.
enum ProtocolDetect {
    /// The order of the explicit sweep: CAN first (every car since 2008), then K-line, then J1850.
    static let ladder: [String] = ["6", "7", "8", "9", "3", "4", "5", "1", "2"]

    enum Dialect: String, Equatable {
        case classic
        case obdOnUds = "obd_on_uds"
    }

    struct Result: Equatable {
        /// ELM protocol number, `1`-`9`.
        let protocolID: String
        let dialect: Dialect
        /// Whether the adapter's own search found it (false: the sweep did).
        let automatic: Bool
        /// OBD on UDS: the ECUs that answered `62 F8 10` (their reply headers). Not part of equality.
        var responders: [String] = []
        /// Found on the protocol remembered for this adapter's last vehicle, before any search. Not part
        /// of equality.
        var remembered = false

        init(protocolID: String, dialect: Dialect, automatic: Bool, responders: [String] = [], remembered: Bool = false) {
            self.protocolID = protocolID
            self.dialect = dialect
            self.automatic = automatic
            self.responders = responders
            self.remembered = remembered
        }

        static func == (a: Result, b: Result) -> Bool {
            a.protocolID == b.protocolID && a.dialect == b.dialect && a.automatic == b.automatic
        }
    }

    enum Failure: Error, Equatable {
        /// Nothing answered on any protocol. `sawBus` is true when at least one CAN protocol carried
        /// frames (so the ignition is on and the wiring is fine, but no OBD ECU answered).
        case nothingAnswered(sawBus: Bool)
        /// The adapter restarted or went to sleep in the middle; it has to be set up again.
        case adapterReset(ElmFault)
    }

    /// The adapter as detection needs it.
    struct Link {
        /// Sends an adapter-local command and returns its text.
        var at: (String) async throws -> String
        /// Sends a read and parses the answer with the framing of `protocolID` (nil = whatever the
        /// adapter's search settles on, parsed as 11-bit CAN first).
        var ask: (_ payload: [UInt8], _ protocolID: String?, _ timeout: TimeInterval) async throws -> ElmReply.Parsed
        /// How long the adapter's own search may take to bring the first answer (`AdapterProfile`).
        var searchTimeout: TimeInterval = 10.0
        /// Waits between two automatic searches. A test passes one that returns at once.
        var pause: (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    }

    /// Automatic searches in all when the adapter says UNABLE TO CONNECT (often the ignition was still
    /// coming on; the package's advice for that error is a second try after a pause). The second search
    /// comes after the sweep, and only when the sweep saw no bus either: a car that speaks only OBD on UDS
    /// ends every automatic search in UNABLE TO CONNECT and is found by the sweep, so it pays for no
    /// repeat, and a connection that fails costs one more search, not two.
    static let searchAttempts = 2
    static let searchRetryPause: TimeInterval = 2.0

    static func unableToConnect(_ parsed: ElmReply.Parsed) -> Bool {
        parsed.messages.isEmpty && parsed.error?.key == "unable_to_connect"
    }

    /// `ATDPN` answer → protocol number: `6`, or `A6` when found by the automatic search. `0` = none.
    static func protocolNumber(_ text: String) -> (id: String, automatic: Bool)? {
        let line = ElmReply.lines(text).map(ElmReply.normalized).last { !$0.isEmpty && $0 != "OK" } ?? ""
        guard !line.isEmpty, line.count <= 2, Bytes.isHexDigits(line) else { return nil }
        if line.count == 2 {
            guard line.hasPrefix("A") else { return nil }
            return (String(line.suffix(1)), true)
        }
        return (line, false)
    }

    static func isPositive(_ parsed: ElmReply.Parsed, to request: [UInt8]) -> Bool {
        guard let service = request.first else { return false }
        return parsed.messages.contains { $0.payload.first == service &+ 0x40 }
    }

    /// The bus carried the request: an ECU answered something (a refusal counts) or the adapter reported
    /// plain silence. A CAN error, a failed bus initialisation or UNABLE TO CONNECT means it did not.
    static func busAcknowledged(_ parsed: ElmReply.Parsed) -> Bool {
        if !parsed.messages.isEmpty { return true }
        guard let error = parsed.error else { return false }
        return error.action == "no_data"
    }

    /// The bit rate of each CAN protocol on the ladder, kbit/s: 6/7 at 500, 8/9 at 250.
    static let canBitRate: [String: Int] = ["6": 500, "7": 500, "8": 250, "9": 250]

    /// How long to wait for the first answer on a protocol: K-line initialisation alone takes seconds.
    static func firstAnswerTimeout(_ def: ElmProtocolDef?) -> TimeInterval {
        (def?.bus ?? "can") == "can" ? 6.0 : 12.0
    }

    /// The protocol stored as the person's choice (`UserDefaults` key), nil = automatic.
    static let choiceKey = "obd.protocol"

    /// A stored choice that can be used: one of the ladder's protocols. Anything else means automatic.
    static func chosen(_ stored: String?) -> String? {
        guard let id = stored?.uppercased(), ladder.contains(id) else { return nil }
        return id
    }

    /// `chosen` (one of `ladder`) tries that protocol only, as the person set it: no search, no sweep, so
    /// a car the automatic search gets wrong is not second-guessed. Nil is the automatic search.
    ///
    /// `retrySkippedRate`: the escape hatch for an adapter whose "no answer" cannot be trusted. The walk
    /// skips the other CAN bit rate once one rate acknowledged a frame (ISO 15765-4), and it takes NO DATA
    /// for that acknowledgement — which is what a real ELM327 prints only when the frame was acknowledged.
    /// A clone may print NO DATA where the real chip prints CAN ERROR, at the wrong rate; the car at the
    /// other rate is then never asked. So when the whole walk found nothing, the CAN protocols that were
    /// skipped are tried once, at the very end. Not on an STN, whose report of the bus is its own
    /// measurement: there the skipped rate stays skipped.
    ///
    /// `remembered` (one of `ladder`): the protocol this adapter's last vehicle used. It is tried first,
    /// with one `01 00` (and on CAN the OBD-on-UDS probes); when nothing answers there the adapter goes
    /// back to automatic and the search runs as if nothing had been remembered. Ignored with `chosen`.
    ///
    /// `searchAttempts`: how many times the automatic search runs in all. The first is followed by the
    /// sweep; a further one is made only when the first ended in UNABLE TO CONNECT and the sweep found no
    /// bus (the ignition may have come on meanwhile), `searchRetryPause` after the sweep. Bounded, and no
    /// second sweep follows.
    static func run(_ link: Link, protocols: [ElmProtocolDef], chosen: String? = nil,
                    retrySkippedRate: Bool = false, remembered: String? = nil,
                    searchAttempts: Int = 1) async throws -> Result {
        func def(_ id: String) -> ElmProtocolDef? { protocols.first { $0.id == id } }
        func isCAN(_ id: String) -> Bool { def(id).map { $0.bus == "can" } ?? ["6", "7", "8", "9"].contains(id) }
        func check(_ parsed: ElmReply.Parsed) throws {
            if let error = parsed.error, !error.isStatus, error.action == "reinit" {
                throw Failure.adapterReset(ElmFault(error))
            }
        }
        /// `01 00`, repeated while any ECU answers busy (`7F 01 21`): after 200 ms, up to five times, with
        /// the answers merged per ECU (ISO 15765-4 Figure 4). Busy is an answer from a classic OBD ECU,
        /// not a sign that there is none.
        func askOBD(_ id: String?, _ timeout: TimeInterval) async throws -> ElmReply.Parsed {
            var parsed = try await link.ask([0x01, 0x00], id, timeout)
            try check(parsed)
            var repeats = 0
            while repeats < ResponsePending.busyRepeats, ResponsePending.anyBusy(parsed.messages) {
                try await Task.sleep(nanoseconds: UInt64(ResponsePending.busyWait * 1_000_000_000))
                let again = try await link.ask([0x01, 0x00], id, timeout)
                try check(again)
                parsed.messages = ResponsePending.merge(parsed.messages, again.messages)
                repeats += 1
            }
            return parsed
        }
        /// The OBD-on-UDS probes on a protocol that is already selected: the ECUs that confirmed, nil when
        /// none did. ECUs still starting may answer `F810` busy (`7F 22 21`) up to five times; the probe is
        /// repeated after 200 ms meanwhile, as for `01 00`.
        func udsResponders(_ id: String) async throws -> [String]? {
            for probe in ObdOnUds.probes {
                var parsed = try await link.ask(probe, id, 3.0)
                try check(parsed)
                var repeats = 0
                while repeats < ResponsePending.busyRepeats, ResponsePending.anyBusy(parsed.messages) {
                    try await Task.sleep(nanoseconds: UInt64(ResponsePending.busyWait * 1_000_000_000))
                    let again = try await link.ask(probe, id, 3.0)
                    try check(again)
                    parsed.messages = ResponsePending.merge(parsed.messages, again.messages)
                    repeats += 1
                }
                let confirmed = parsed.messages.filter { ObdOnUds.confirms($0.payload, probe: probe) }.map(\.source)
                var seen = Set<String>()
                if !confirmed.isEmpty { return confirmed.filter { seen.insert($0).inserted } }
            }
            return nil
        }

        // 0. A protocol the person chose.
        if let id = Self.chosen(chosen) {
            guard let reply = try? await link.at("ATTP\(id)"), ElmReply.normalized(reply).contains("OK") else {
                throw Failure.nothingAnswered(sawBus: false)
            }
            let parsed = try await askOBD(id, firstAnswerTimeout(def(id)))
            if isPositive(parsed, to: [0x01, 0x00]) { return Result(protocolID: id, dialect: .classic, automatic: false) }
            let bus = isCAN(id) && busAcknowledged(parsed)
            if bus, let who = try await udsResponders(id) { return Result(protocolID: id, dialect: .obdOnUds, automatic: false, responders: who) }
            _ = try? await link.at("ATSP0")
            throw Failure.nothingAnswered(sawBus: bus)
        }

        // The bit rate at which the bus acknowledged a frame. Once one has, the bus runs at that rate and
        // the other is not tried: a frame at the wrong rate disturbs a running bus (ISO 15765-4 Figure 3).
        // Only a CAN or bus error (no acknowledgement) leaves the other rate open.
        var ackedRate: Int?

        // 0b. The protocol this adapter's last vehicle used.
        if let id = Self.chosen(remembered) {
            if let reply = try? await link.at("ATTP\(id)"), ElmReply.normalized(reply).contains("OK") {
                var parsed: ElmReply.Parsed?
                do {
                    parsed = try await askOBD(id, firstAnswerTimeout(def(id)))
                } catch let failure as Failure {
                    throw failure
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    parsed = nil   // silence on the remembered protocol is not a failed connection
                }
                if let parsed {
                    if isPositive(parsed, to: [0x01, 0x00]) {
                        return Result(protocolID: id, dialect: .classic, automatic: false, remembered: true)
                    }
                    if isCAN(id), busAcknowledged(parsed), let who = try await udsResponders(id) {
                        return Result(protocolID: id, dialect: .obdOnUds, automatic: false, responders: who, remembered: true)
                    }
                }
            }
            // Not there (another vehicle, or the ignition is off): back to automatic, then the full search.
            _ = try? await link.at("ATSP0")
        }

        // 1. The adapter's own search.
        /// One automatic search and what it settled on. `unable`: it ended in UNABLE TO CONNECT.
        func automatic() async throws -> (found: Result?, unable: Bool) {
            let first = try await askOBD(nil, link.searchTimeout)
            let found = protocolNumber((try? await link.at("ATDPN")) ?? "")
            guard let found, found.id != "0", ladder.contains(found.id) else { return (nil, unableToConnect(first)) }
            if isPositive(first, to: [0x01, 0x00]) {
                return (Result(protocolID: found.id, dialect: .classic, automatic: true), false)
            }
            // The first answer was read before the protocol was known. If the search settled on K-line
            // or J1850, the same lines mean something else: ask once more and read them that way.
            if !isCAN(found.id) {
                let again = try await askOBD(found.id, firstAnswerTimeout(def(found.id)))
                if isPositive(again, to: [0x01, 0x00]) {
                    return (Result(protocolID: found.id, dialect: .classic, automatic: true), false)
                }
            }
            // The search settled on a CAN protocol and nobody answered the classic request.
            if isCAN(found.id), busAcknowledged(first) {
                if ackedRate == nil { ackedRate = canBitRate[found.id] }
                if let who = try await udsResponders(found.id) {
                    return (Result(protocolID: found.id, dialect: .obdOnUds, automatic: true, responders: who), false)
                }
            }
            return (nil, unableToConnect(first))
        }
        let search = try await automatic()
        if let found = search.found { return found }

        // 2. Every protocol by hand.
        var sawBus = false
        var skipped: [String] = []
        /// One rung: the classic request, and on a CAN protocol that acknowledged it the OBD-on-UDS probes.
        func tryProtocol(_ id: String) async throws -> Result? {
            // `ATTP` tries the protocol without storing it in the adapter. An adapter that does not know
            // the number answers `?`.
            guard let reply = try? await link.at("ATTP\(id)"), ElmReply.normalized(reply).contains("OK") else { return nil }
            let parsed = try await askOBD(id, firstAnswerTimeout(def(id)))
            if isPositive(parsed, to: [0x01, 0x00]) {
                return Result(protocolID: id, dialect: .classic, automatic: false)
            }
            guard isCAN(id), busAcknowledged(parsed) else { return nil }
            sawBus = true
            if ackedRate == nil { ackedRate = canBitRate[id] }
            if let who = try await udsResponders(id) {
                return Result(protocolID: id, dialect: .obdOnUds, automatic: false, responders: who)
            }
            return nil
        }
        for id in ladder {
            try Task.checkCancellation()
            if let acked = ackedRate, let rate = canBitRate[id], rate != acked {
                skipped.append(id)
                continue
            }
            if let found = try await tryProtocol(id) { return found }
        }
        // 3. Nothing anywhere: the rate that was skipped, once, when the adapter's NO DATA may not have
        // been an acknowledgement at all.
        if retrySkippedRate {
            for id in skipped {
                try Task.checkCancellation()
                if let found = try await tryProtocol(id) { return found }
            }
        }
        // Leave the adapter searching by itself again, as it was found.
        _ = try? await link.at("ATSP0")
        // 4. No bus anywhere and the search had said UNABLE TO CONNECT: the ignition may have been off or
        // still coming on. The search once more after a pause (`searchAttempts` in all), and no sweep after it.
        var searches = 1
        while search.unable, !sawBus, searches < max(1, searchAttempts) {
            try Task.checkCancellation()
            try await link.pause(searchRetryPause)
            let again = try await automatic()
            if let found = again.found { return found }
            searches += 1
            _ = try? await link.at("ATSP0")
            if !again.unable { break }
        }
        throw Failure.nothingAnswered(sawBus: sawBus)
    }

    /// The parser settings of a protocol.
    static func settings(_ id: String?, protocols: [ElmProtocolDef]) -> ElmReply.Settings {
        var settings = ElmReply.Settings()
        guard let id else { return settings }
        let def = protocols.first { $0.id == id }
        settings.can = def.map { $0.bus == "can" } ?? ["6", "7", "8", "9"].contains(id)
        settings.idBits = def?.canIDBits ?? (["7", "9"].contains(id) ? 29 : 11)
        return settings
    }
}
