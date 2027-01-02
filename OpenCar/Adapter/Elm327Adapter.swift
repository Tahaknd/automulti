/// ELM327/STN adapter over any byte stream (Bluetooth LE, Wi-Fi TCP).
///
/// Initialisation uses adapter-local AT commands, which do not reach the vehicle: ATZ, ATE0, ATL0, ATS0,
/// ATH1, ATSP0. The first OBD request (01 00) lets the adapter detect the bus protocol; when its own search
/// fails, every protocol is tried by hand and a CAN bus that stays silent is asked the OBD-on-UDS probes
/// (`ProtocolDetect`). K-line and J1850 vehicles are read too; the per-module features need CAN.
///
/// Every request to the vehicle leaves through one function, `transmit`, and that function asks
/// `WritePolicy.permits` first. Adapter-local commands go through `at`, which refuses anything that is not
/// an AT/ST command. There is no third way onto the wire.
///
/// Port of opencar/src/adapters/elm327.ts. An `actor` because every command is a request/response pair on one
/// serial line: two overlapping commands would read each other's replies.
import Foundation

actor Elm327Adapter {
    /// What the broadcast path (`exchange`, `exchangeTargeted`) carries: the OBD read services, and the two
    /// UDS reads the app uses functionally. Narrower than the policy on purpose — the policy decides what
    /// may be sent at all (`transmit`), this only keeps the broadcast path to what it is for.
    static let readOnlyServices: Set<UInt8> = [0x01, 0x02, 0x03, 0x06, 0x07, 0x09, 0x0a, 0x19, 0x22]

    /// Who stands behind a request. A read needs nobody; anything else needs the user's confirmation of
    /// that very action, and the Pro-mode switch as it was at that moment.
    enum Grant: Equatable {
        case read
        case approved(pro: Bool)
    }

    private let stream: ByteStream
    private let log: TrafficLog
    private var identity: [String: String] = [:]
    /// How the adapter prints answers on the detected protocol.
    private(set) var settings = ElmReply.Settings()
    /// CAN id width in hex digits (3 or 8). Meaningless when `isCAN` is false.
    var headerLen: Int { settings.headerLen }
    var isCAN: Bool { settings.can }
    /// Classic OBD services, or the same questions asked through UDS (`ObdOnUds`).
    private(set) var dialect: ProtocolDetect.Dialect = .classic
    /// OBD on UDS: the reply headers of the ECUs that answered `22 F8 10`. Requests J1979-2 does not allow
    /// functionally go to each of them on its physical id.
    private(set) var udsResponders: [String] = []
    /// OBD on UDS: each responder's OBD requirement (`22 F4 1C`, PID 1C's value), read after detection.
    private(set) var udsRequirements: [String: UInt8] = [:]
    private(set) var protocolID: String?
    private(set) var connected = false
    /// The adapter said it restarted or went to sleep (`LV RESET`, `LP ALERT`, `ERR94`, or its `ELM327 vX`
    /// banner where nobody asked for one): every setting it held is gone — echo, headers, protocol, request
    /// header, receive filter, flow control. They are all sent again before the next request, and nothing
    /// that was cached about them is believed in the meantime.
    private var needsSetup = false
    /// Where the adapter is known to be pointed. `unknown` after a restart, a failed set-up or a failed
    /// restore: a request is only sent when this equals what its caller expects, and it is only ever set
    /// from the adapter's own `OK`.
    enum Addressing: Equatable {
        case unknown
        case broadcast
        case module(tx: String, rx: String, ext: String?)
    }
    private(set) var addressing: Addressing = .unknown
    /// What kind of adapter this is and what follows from it: its timeouts, whether its own wait can be
    /// changed, whether its NO DATA is to be believed (`AdapterProfile`). Worked out in `openAdapter`.
    private(set) var profile: AdapterProfile
    /// The adapter sends a request longer than one CAN frame as a multi-frame ISO-TP message itself. Only
    /// an STN chip (it names itself to `STI`) is known to; an ELM327 or a clone sends one frame and drops
    /// or garbles the rest, so a longer request is refused before anything goes out (AUD-11).
    var segmentsLongRequests: Bool { profile.segmentsLongRequests }
    /// The adapter's own wait as last set outside the long timeout (`ATST hh`), and whether the long one
    /// (`ATSTFF`, adaptive timing off) is on now. Both are void after a restart.
    private var baseST = AdapterProfile.defaultST
    private var slow = false

    /// The longest request one CAN single frame carries: 7 bytes, 6 with extended addressing (ISO 15765-2).
    static func singleFrameLimit(extended: Bool) -> Int { extended ? 6 : 7 }

    /// Whether a request of `length` bytes can leave through this adapter on the given addressing.
    func fitsOneRequest(_ length: Int, extended: Bool) -> Bool {
        length <= Self.singleFrameLimit(extended: extended) || segmentsLongRequests
    }
    /// Requests to the vehicle that reached `stream.write`. A caller that must know whether a failed write
    /// was sent at all compares this before and after.
    private var requestsWritten = 0
    /// A frame arrived that did not answer the request before it: the reply stream may be one answer
    /// behind. The adapter is brought back in step before the next request.
    private var outOfStep = false
    /// The adapter restarted and no request that is not a read has been told so yet. The next one is
    /// refused once, even though the settings have been sent again by then: whoever asked for it decided
    /// on what the screen showed before the restart, and decides again.
    private var restartUnreported = false
    /// `ATRV` gives a voltage on this adapter (every real ELM327 does). `resync` recognises its own answer
    /// by it; on a clone without it, any answer that is not `STOPPED` has to do.
    private var voltageAnswers = true
    private let errors: [ElmErrorDef]
    private let protocols: [ElmProtocolDef]
    /// Cheap clones overrun their own buffers if hammered; the desktop allows 10 requests/s.
    ///
    /// The pacing has two parts. A request is not sent sooner than `settleShare` of this after the
    /// adapter's last prompt, nor sooner than `quickShare` of it after the request before: an adapter that
    /// has printed its prompt is idle, so the full tenth of a second between two requests — which on a
    /// clone that answers in 63 ms was 38 ms of waiting after every answer — is kept only for an adapter
    /// that has shown it needs it (`cautious`): one that printed `BUFFER FULL`, `STOPPED` or a receive
    /// error, or was found out of step, is paced at the full interval for the rest of the connection.
    static let defaultMinInterval: TimeInterval = 0.1
    static let quickShare = 0.6
    static let settleShare = 0.1
    private let minInterval: TimeInterval
    private var lastRequest = Date.distantPast
    private var lastPrompt = Date.distantPast
    private(set) var cautious = false

    /// How long to wait before the next request may be written.
    static func pacing(minInterval: TimeInterval, cautious: Bool, sinceRequest: TimeInterval,
                       sincePrompt: TimeInterval) -> TimeInterval {
        guard minInterval > 0 else { return 0 }
        if cautious { return max(0, minInterval - sinceRequest) }
        return max(0, minInterval * quickShare - sinceRequest, minInterval * settleShare - sincePrompt)
    }

    /// From now on the adapter gets the full interval between requests.
    private func beCautious(_ why: String) {
        guard !cautious else { return }
        cautious = true
        if minInterval > 0 {
            log.log(.info, "adapter: \(why); requests are paced at \(Int(minInterval * 1000)) ms from here on")
        }
    }

    /// `minInterval` is the pacing between requests. The app always uses the default; a test that walks
    /// thousands of scripted rows may pass less, because a scripted stream has no buffer to overrun.
    init(stream: ByteStream, log: TrafficLog, minInterval: TimeInterval = Elm327Adapter.defaultMinInterval) {
        self.minInterval = minInterval
        self.stream = stream
        self.log = log
        self.identity = ["transport": stream.streamDescription]
        let table = DataPackage.bundled.elmErrors
        self.errors = table.isEmpty ? ElmReply.fallbackErrors : table
        self.protocols = DataPackage.bundled.elmProtocols
        self.profile = AdapterProfile.unprobed()
    }

    func currentIdentity() -> [String: String] { identity }

    // MARK: - Raw command

    /// One command at a time, start to finish.
    ///
    /// Being an actor is not enough. Swift actors are reentrant: at every `await` inside an actor method
    /// another call may start running. `cmd` awaits between writing the request and reading the reply, so
    /// without this a poll and a fault-code read interleave on one serial line and each reads the other's
    /// answer. That showed up as a vehicle reporting no fault codes while the adapter was plainly sending
    /// one.
    private var commandInFlight = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private func acquire() async {
        while commandInFlight {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                waiting.append(c)
            }
        }
        commandInFlight = true
    }

    private func release() {
        commandInFlight = false
        if !waiting.isEmpty { waiting.removeFirst().resume() }
    }

    private func cmd(_ command: String, timeout: TimeInterval? = nil) async throws -> String {
        await acquire()
        defer { release() }
        return try await at(command, timeout: timeout)
    }

    /// An adapter-local command (`AT…`, or `ST…` on an STN chip). Caller already holds the queue. Refuses
    /// anything else, so a request to the vehicle cannot be sent from here by mistake: those go through
    /// `transmit`, which asks the policy.
    ///
    /// The command is letters and digits only. Several are built from data (a module's CAN ids, a protocol
    /// number); a carriage return or anything else in one of those would be a second command.
    private func at(_ command: String, timeout: TimeInterval? = nil) async throws -> String {
        let timeout = timeout ?? profile.timeouts.command
        let upper = command.uppercased()
        guard upper.hasPrefix("AT") || upper.hasPrefix("ST") else {
            throw TransportError.failed("'\(command)' is not an adapter command and will not be sent")
        }
        guard Self.isPlainCommand(upper) else {
            throw TransportError.failed("the adapter command is not letters and digits only and will not be sent")
        }
        // After ATZ whatever was on the line is void anyway; everything else must start on a quiet line.
        if Self.resetCommands.contains(upper) { _ = stream.discardBuffered() } else { try await quietLine() }
        let text = try await rawCommand(command, timeout: timeout)
        if !Self.printsBanner(upper), let sign = resetSign(in: text) {
            noteRestart(sign)
            throw ElmError.adapter("the adapter restarted (\(sign)) while answering \(command)")
        }
        return text
    }

    /// Writes one adapter command and reads to the prompt. No checks: `at` and `resync` build on it.
    ///
    /// Every command waits for its own prompt. When it does not get that far — the write was not
    /// acknowledged in time, or no prompt came — the command may still have reached the adapter, and its
    /// answer may still arrive: the line is marked out of step, so the next command starts by bringing
    /// the adapter back to a known prompt (`quietLine`) instead of reading this command's late answer as
    /// its own. Only a link that is gone needs nothing of the kind.
    private func rawCommand(_ command: String, timeout: TimeInterval) async throws -> String {
        log.log(.tx, command)
        let raw: [UInt8]
        do {
            try await stream.write(Bytes.ascii(command + "\r"))
            raw = try await stream.readUntil(elmPrompt, timeout: timeout)
        } catch {
            if !Self.isLinkLost(error) {
                outOfStep = true
                log.log(.info, "\(command): not answered (\(error.localizedDescription)); its answer may still come, the line is brought back in step before the next command")
            }
            throw error
        }
        let text = Bytes.asciiString(raw)
        log.log(.rx, text.replacingOccurrences(of: "\r", with: " ").trimmingCharacters(in: .whitespacesAndNewlines))
        return text
    }

    /// An adapter command whose answer must be `OK`. A `?` (or anything else) means the setting was not
    /// taken, and what is sent next would go out with the old one. Frames or `STOPPED` where an `OK`
    /// belongs are another command's answer: the line is out of step and is brought back before the next.
    @discardableResult
    private func atOK(_ command: String) async throws -> String {
        let text = try await at(command)
        let lines = ElmReply.lines(text).map(ElmReply.normalized)
        guard lines.contains("OK") else {
            if !lines.contains("?") { outOfStep = true }
            throw ElmError.adapter("the adapter did not accept \(command)")
        }
        return text
    }

    /// Whether an error means the link itself is gone (nothing more will come over it).
    static func isLinkLost(_ error: Error) -> Bool {
        (error as? TransportError)?.isLinkLost ?? false
    }

    static func isPlainCommand(_ command: String) -> Bool {
        !command.isEmpty && command.count <= 24 && command.unicodeScalars.allSatisfy {
            ("A"..."Z").contains($0) || ("0"..."9").contains($0)
        }
    }

    /// Commands that print the `ELM327 vX` banner because they were asked to.
    private static func printsBanner(_ upper: String) -> Bool {
        ["ATZ", "ATI", "ATWS"].contains(upper)
    }

    /// The line that shows the adapter restarted, if `text` has one: an entry of the error table whose
    /// action is `reinit` (`LV RESET`, `LP ALERT`, `ERR94`, `ERRxx`), or the start-up banner.
    private func resetSign(in text: String) -> String? {
        for line in ElmReply.lines(text) {
            let normal = ElmReply.normalized(line)
            if normal.hasPrefix("ELM327") { return line }
            if let entry = ElmReply.classify(normal, errors: errors), entry.action == "reinit" { return line }
        }
        return nil
    }

    private func noteRestart(_ sign: String) {
        needsSetup = true
        restartUnreported = true
        addressing = .unknown
        // Its wait is the default again, with adaptive timing on.
        slow = false
        baseST = AdapterProfile.defaultST
        log.log(.info, "adapter restarted (\(sign)): its settings are gone and will be sent again")
    }

    /// Makes sure nothing unread is on the line before a command is written. Caller holds the queue.
    ///
    /// Bytes that are here were not asked for by the command about to be sent: a late answer to an earlier
    /// request, a second prompt, or a line the adapter printed by itself (a restart). Read as the next
    /// answer they would put every later answer one behind — which is how a speed of zero from one request
    /// ends up approving another. They are discarded, a restart among them is noted, and the adapter is
    /// brought back to a known prompt.
    private func quietLine() async throws {
        let stale = stream.discardBuffered()
        let text = Bytes.asciiString(stale)
        let empty = text.unicodeScalars.allSatisfy { " \r\n\t\u{0}\u{FFFD}".unicodeScalars.contains($0) }
        if empty && !outOfStep { return }
        if !empty {
            log.log(.info, "discarded unasked input: "
                + text.replacingOccurrences(of: "\r", with: " ").trimmingCharacters(in: .whitespacesAndNewlines))
            if let sign = resetSign(in: text) { noteRestart(sign) }
        }
        try await resync()
    }

    /// The only way a request reaches the vehicle. Caller holds the queue.
    ///
    /// The policy is asked here and nowhere else on the way out: a read (or a read session) passes, anything
    /// else needs `grant` to carry the user's confirmation and, except Mode 04, Pro mode.
    ///
    /// `on` is where the caller needs the adapter to be pointed. The request is sent only when the adapter
    /// is known to be pointed there (`addressing`, set from the adapter's own `OK` and forgotten on any
    /// restart). A read on the broadcast address has the addressing restored for it; anything else is
    /// refused, so a request meant for one module can never leave on the functional header 7DF after the
    /// adapter lost its settings. After a restart the settings are sent again first, and a request that is
    /// not a read is then refused once: it is for the user to send it again, never for this code.
    ///
    /// The answer is read up to the prompt. When the adapter is still waiting because an ECU answered
    /// "response pending" (`7F <sid> 78`), the wait is extended — by P2* for each pending frame seen, a
    /// bounded number of times — and the request is never sent a second time. A wait that ends without a
    /// prompt leaves the adapter stopped and back at a known prompt before the timeout is reported.
    ///
    /// A request that is not a read goes out with the adapter's own wait at its longest (`longTimeout`):
    /// a module that answers a write with "response pending" and then a final answer longer than one
    /// frame is only heard to the end by an adapter that is still listening, and it is the adapter that
    /// sends the flow control. `long` asks for the same for a read (`afterPending`).
    ///
    /// A request longer than one single frame (possible only on an STN, `segmentsLongRequests`) goes out
    /// between `STCSEGT1` and `STCSEGT0`: the STN segments transmissions only while that is on, and it is
    /// off by default. A functional (broadcast) request must be one single frame (ISO 15765-4 §10.3.2), so
    /// a long one is refused whatever the adapter.
    private func transmit(_ payload: [UInt8], grant: Grant, timeout: TimeInterval, on expected: Addressing,
                          extRx: UInt8? = nil, long: Bool = false) async throws -> String {
        let extended: Bool = { if case .module(_, _, let ext) = expected { return ext != nil }; return false }()
        guard payload.count > Self.singleFrameLimit(extended: extended) else {
            return try await transmitFrames(payload, grant: grant, timeout: timeout, on: expected, extRx: extRx,
                                            segmented: false, long: long)
        }
        if case .module = expected {} else {
            throw TransportError.failed(String(format: String(localized: "ADAPTER_REQUEST_TOO_LONG"),
                                               payload.count, Self.singleFrameLimit(extended: false)))
        }
        do {
            let text = try await transmitFrames(payload, grant: grant, timeout: timeout, on: expected, extRx: extRx,
                                                segmented: true, long: long)
            _ = try? await at("STCSEGT0")
            return text
        } catch {
            _ = try? await at("STCSEGT0")
            throw error
        }
    }

    private func transmitFrames(_ payload: [UInt8], grant: Grant, timeout: TimeInterval, on expected: Addressing,
                                extRx: UInt8?, segmented: Bool, long: Bool) async throws -> String {
        let approved: Bool, pro: Bool
        switch grant {
        case .read: (approved, pro) = (false, false)
        case .approved(let p): (approved, pro) = (true, p)
        }
        guard WritePolicy.permits(payload, pro: pro, approved: approved) else {
            throw TransportError.failed(
                "service 0x\(Bytes.hx(Int(payload.first ?? 0))) is not a read and was not approved; it will not be sent")
        }
        let isRead = WritePolicy.isAllowedWithoutApproval(payload)
        let command = Bytes.hex(payload)
        let extended: Bool = { if case .module(_, _, let ext) = expected { return ext != nil }; return false }()
        guard fitsOneRequest(payload.count, extended: extended) else {
            throw TransportError.failed(String(format: String(localized: "ADAPTER_REQUEST_TOO_LONG"),
                                               payload.count, Self.singleFrameLimit(extended: extended)))
        }
        try await quietLine()
        if needsSetup { try await setUpAgain() }
        if !isRead, restartUnreported {
            restartUnreported = false
            throw ElmError.adapter("the adapter restarted; \(command) was not sent. Check the vehicle, then do it again if it is still wanted")
        }
        if addressing != expected {
            if expected == .broadcast, isRead { await restoreBroadcast() }
            guard addressing == expected else {
                throw ElmError.adapter("the adapter is not set up for this request any more; \(command) was not sent")
            }
        }
        // The adapter's own wait: long for whatever is not a read (and for a read asked again after
        // "response pending"), back to what it was for everything else. CAN only; adapter-local commands.
        let wantLong = settings.can && (!isRead || long)
        if wantLong != slow { await longTimeout(wantLong) }
        if segmented {
            guard (try await at("STCSEGT1")).contains("OK") else {
                throw ElmError.adapter("the adapter did not switch on segmented sending (STCSEGT1); \(command) was not sent")
            }
        }
        let wait = Self.pacing(minInterval: minInterval, cautious: cautious,
                               sinceRequest: Date().timeIntervalSince(lastRequest),
                               sincePrompt: Date().timeIntervalSince(lastPrompt))
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        // The pacing wait is an await too: look once more, with no await between this and the write.
        if !stream.buffered().isEmpty { try await quietLine() }
        guard !needsSetup, addressing == expected, isRead || !restartUnreported else {
            if !isRead { restartUnreported = false }
            throw ElmError.adapter("the adapter restarted; \(command) was not sent")
        }
        lastRequest = Date()

        log.log(.tx, command)
        requestsWritten += 1
        do {
            try await stream.write(Bytes.ascii(command + "\r"))
        } catch {
            // Not acknowledged is not the same as not sent: the answer may still come (see `rawCommand`).
            if !Self.isLinkLost(error) { outOfStep = true }
            throw error
        }
        var framing = settings
        framing.extRx = extRx
        var granted = 0
        // An adapter that listens for a second after the last frame must not be given up on before that.
        var patience = slow ? max(timeout, profile.readTimeout(st: AdapterProfile.longST)) : timeout
        while true {
            do {
                let text = Bytes.asciiString(try await stream.readUntil(elmPrompt, timeout: patience))
                lastPrompt = Date()
                log.log(.rx, text.replacingOccurrences(of: "\r", with: " ").trimmingCharacters(in: .whitespacesAndNewlines))
                if let sign = resetSign(in: text) {
                    noteRestart(sign)
                    // A request that is not a read and was in flight learns of it from its own answer.
                    if !isRead { restartUnreported = false }
                }
                // `OK`, `STOPPED` or a bare prompt is not what a request to the vehicle is answered with:
                // it is the answer to another command. Whatever was asked, the line is resynchronised
                // before anything else is sent; only a read is then asked again (`askRead`).
                if ElmReply.isOutOfStep(text) {
                    outOfStep = true
                    beCautious("out of step")
                    log.log(.info, "\(command): answered with what belongs to another command; the adapter is out of step")
                }
                return text
            } catch TransportError.timeout(let message) {
                // No prompt yet. If what has arrived so far shows another pending frame for this request,
                // the ECU is working and the adapter is waiting for it: so do we. Otherwise it is a timeout
                // like any other.
                let seen = ElmReply.pendingCount(Bytes.asciiString(stream.buffered()), settings: framing,
                                                 service: payload.first)
                let extra = seen > granted ? ResponsePending.extraWait(pendingSeen: seen) : 0
                guard extra > 0 else {
                    // The adapter may still be busy, or its answer may arrive late: either way the line is
                    // brought back to a known prompt now, not by whatever command happens to come next.
                    try await resync()
                    throw TransportError.timeout(message)
                }
                granted = seen
                patience = extra
                log.log(.info, "\(command): response pending (\(seen)); waiting, not sending again")
            }
        }
    }

    // MARK: - The adapter's own wait

    /// Sets how long the adapter itself waits for an answer (`ATST hh`, 4 ms steps). Caller holds the
    /// queue. An adapter that answers `?` cannot be told (some v1.5 clones): that is remembered, nothing
    /// more is asked of it, and its wait stays at the default — which `profile.readTimeout` then assumes.
    private func setWait(_ hex: String) async throws {
        guard profile.setTimeout else { return }
        // Already what the adapter has (and it said OK to it): one command less per module of a scan.
        if hex == baseST, !slow, !needsSetup { return }
        let lines = ElmReply.lines(try await at("ATST\(hex)")).map(ElmReply.normalized)
        if lines.contains("OK") {
            baseST = hex
        } else if lines.contains("?") {
            profile.setTimeout = false
            log.log(.info, "the adapter does not take ATST: its own wait stays at the default (about 0.2 s)")
        } else {
            throw ElmError.adapter("the adapter did not accept ATST\(hex)")
        }
    }

    /// Switches the adapter between its longest wait (`ATSTFF`, about 1 s after the last frame, with
    /// adaptive timing off so quick frames do not shorten it again) and what it had before (`baseST`,
    /// adaptive timing on). Caller holds the queue.
    ///
    /// With the long wait the adapter keeps listening across an ECU's "response pending" frames and
    /// collects the final answer itself — sending flow control, so a final answer longer than one frame
    /// completes. As the desktop does (`adapters/elm327.py`, `_long_timeout`), with one difference: there
    /// every UDS and Mode 09 request gets it beforehand; here only what is not a read does, and a read
    /// gets it when it is asked a second time after a pending-only answer (`afterPending`). A read may be
    /// asked twice and a write may not, and a second of waiting on every live `22 F4xx` read of an
    /// OBD-on-UDS car would cost more than it buys.
    ///
    /// Nothing here throws: an adapter that will not take the commands is driven as before.
    private func longTimeout(_ on: Bool) async {
        guard on != slow else { return }
        if on {
            guard profile.setTimeout else { return }
            let lines = ((try? await at("ATST\(AdapterProfile.longST)")).map(ElmReply.lines) ?? []).map(ElmReply.normalized)
            guard lines.contains("OK") else {
                if lines.contains("?") { profile.setTimeout = false }
                return
            }
            slow = true
            if profile.adaptiveTiming {
                let answer = ((try? await at("ATAT0")).map(ElmReply.lines) ?? []).map(ElmReply.normalized)
                if answer.contains("?") { profile.adaptiveTiming = false }
            }
        } else {
            slow = false
            _ = try? await at("ATST\(baseST)")
            if profile.adaptiveTiming { _ = try? await at("ATAT1") }
        }
    }

    /// One read and its parsed answer. Caller holds the queue.
    ///
    /// Two things a read gets that a write never does, each once:
    /// - a transient adapter error with nothing usable in the block (`BUS BUSY`, `STOPPED`, `BUFFER FULL`,
    ///   `<RX ERROR` … — the package's `retry` / `retry_slower` actions) is followed by one more try after
    ///   300 ms (AUD-35);
    /// - an answer that is only "response pending" from some ECU is followed by one more try with the
    ///   adapter's long wait (`afterPending`).
    private func askRead(_ payload: [UInt8], timeout: TimeInterval, on expected: Addressing,
                         extRx: UInt8? = nil) async throws -> ElmReply.Parsed {
        guard WritePolicy.isAllowedWithoutApproval(payload) else {
            throw TransportError.failed("\(Bytes.hex(payload)) is not a read and is not sent through the read path")
        }
        // Legislated OBD is the functional request; an answer from one addressed module is not checked
        // for DLC 8 (a manufacturer's ECU may send short frames).
        let legislated = expected == .broadcast
        var parsed = parse(try await transmit(payload, grant: .read, timeout: timeout, on: expected, extRx: extRx),
                           request: payload, extRx: extRx, dlc8: legislated)
        if parsed.messages.isEmpty, outOfStep, !needsSetup {
            // The answer was another command's (`OK`, `STOPPED`, a bare prompt, frames that answer
            // something else): this read's own answer is still on its way or lost. The adapter is brought
            // back to a known prompt, what arrived meanwhile is thrown away, and the read — a read, so it
            // may be — is asked once more. Not a second time.
            log.log(.info, "\(Bytes.hex(payload)): out of step; resynchronising and asking this read once more")
            try await resync()
            if needsSetup { try await setUpAgain() }
            // The settings sent before this read reached the adapter (it answered each, one late); only
            // where it points is no longer taken on trust for a request to one module.
            guard addressing == expected else {
                throw ElmError.adapter("the adapter was out of step; \(Bytes.hex(payload)) was not asked again")
            }
            parsed = parse(try await transmit(payload, grant: .read, timeout: timeout, on: expected, extRx: extRx),
                           request: payload, extRx: extRx, dlc8: legislated)
        } else if parsed.messages.isEmpty, let error = parsed.error, ElmFault(error).isTransient, !needsSetup {
            log.log(.info, "adapter: \(error.key); asking \(Bytes.hex(payload)) once more")
            try await Task.sleep(nanoseconds: 300_000_000)
            parsed = parse(try await transmit(payload, grant: .read, timeout: timeout, on: expected, extRx: extRx),
                           request: payload, extRx: extRx, dlc8: legislated)
        }
        return try await afterPending(parsed, payload: payload, timeout: timeout, on: expected, extRx: extRx)
    }

    /// The services an ECU answers with "response pending": UDS, and Mode 09 (a CVN being computed).
    static func mayPend(_ payload: [UInt8]) -> Bool {
        guard let service = payload.first else { return false }
        return service == 0x09 || service >= 0x10
    }

    /// A read came back with nothing but `7F xx 78` from some ECU: the adapter returned to its prompt
    /// before that ECU's final answer (an ELM327 before v2.1 and most clones wait only their normal 0.2 s
    /// after the pending frame). The read is asked once more with the adapter's long wait, and each ECU
    /// keeps its final answer from either try.
    ///
    /// When the second try brings no final answer from anyone either, that is said in so many words
    /// (`tooSlow`): the ECU is slower than this adapter can be made to wait, which is neither a refusal
    /// nor silence, and a generic "NRC 78" or "no data" would send the reader looking in the wrong place.
    /// When some ECU did answer, its answer is returned and the slow one's pending frame stays beside it.
    private func afterPending(_ parsed: ElmReply.Parsed, payload: [UInt8], timeout: TimeInterval,
                              on expected: Addressing, extRx: UInt8?) async throws -> ElmReply.Parsed {
        guard settings.can, Self.mayPend(payload), profile.setTimeout, !needsSetup,
              parsed.messages.contains(where: { ElmReply.isPending($0.payload) }) else { return parsed }
        log.log(.info, "\(Bytes.hex(payload)): only \"response pending\" before the adapter stopped listening; "
            + "asking this read once more with the adapter's long timeout")
        var settled = parsed
        if let text = try? await transmit(payload, grant: .read, timeout: timeout, on: expected, extRx: extRx, long: true) {
            let again = parse(text, request: payload, extRx: extRx)
            settled.messages = Self.settle(parsed.messages, with: again.messages)
            settled.partial = parsed.partial || again.partial
        }
        await longTimeout(false)
        let slow = settled.messages.filter { ElmReply.isPending($0.payload) }.map(\.source)
        if !slow.isEmpty {
            log.log(.error, "\(Bytes.hex(payload)): \(slow.joined(separator: ", ")) still only \"response pending\" with the adapter's longest wait (\(profile.chip.rawValue))")
            if slow.count == settled.messages.count { throw Self.tooSlow(slow) }
        }
        return settled
    }

    /// "ECU too slow for this adapter": the read was answered with "response pending" twice, the second
    /// time with the adapter's longest wait, and no final answer arrived. The value is unknown.
    static func tooSlow(_ ecus: [String]) -> ElmError {
        .adapter(String(format: String(localized: "ECU_TOO_SLOW"), ecus.filter { !$0.isEmpty }.joined(separator: ", ")))
    }

    /// Per sender, the answer that is not "response pending" where either try has one — the second try's
    /// first — in the order the senders first appeared.
    static func settle(_ first: [EcuResponse], with second: [EcuResponse]) -> [EcuResponse] {
        func finals(_ list: [EcuResponse], _ source: String) -> [EcuResponse] {
            list.filter { $0.source == source && !ElmReply.isPending($0.payload) }
        }
        var sources: [String] = []
        for message in first + second where !sources.contains(message.source) { sources.append(message.source) }
        return sources.flatMap { source -> [EcuResponse] in
            let later = finals(second, source)
            if !later.isEmpty { return later }
            let earlier = finals(first, source)
            if !earlier.isEmpty { return earlier }
            return (second + first).first { $0.source == source }.map { [$0] } ?? []
        }
    }

    /// Collapses a run of the same adapter error into one line and a count (`RepeatedAdapterNote`).
    private var repeatedNote = RepeatedAdapterNote()

    /// Parses an answer with the framing of the detected protocol and keeps only what answers `request`:
    /// the positive response to that very service and identifier, or `7F <that service> <nrc>`. Anything
    /// else is a late frame for an earlier request; it is discarded and the line is marked out of step.
    private func parse(_ text: String, request: [UInt8], extRx: UInt8? = nil, dlc8: Bool = false) -> ElmReply.Parsed {
        var framing = settings
        framing.extRx = extRx
        framing.dlc8 = dlc8 && settings.can
        var parsed = ElmReply.parse(text, request: Bytes.hex(request), settings: framing, errors: errors)
        if parsed.shortDLC {
            // Noted with the connection, once per sender; the answers are read like any other.
            let known = Set((identity["short_dlc"] ?? "").split(separator: " ").map(String.init))
            let all = known.union(parsed.shortSenders)
            if all != known {
                identity["short_dlc"] = all.sorted().joined(separator: " ")
                log.log(.info, "frames shorter than 8 bytes from \(parsed.shortSenders.joined(separator: ", ")) (ISO 15765-4 asks for DLC 8): not conformant, read anyway")
            }
        }
        let error = parsed.error.flatMap { $0.isStatus ? nil : $0 }
        for line in repeatedNote.note(error?.key) { log.log(.info, line) }
        if let error {
            // An adapter that loses data or is interrupted is given more time between requests.
            if ["buffer_full", "rx_error", "data_error_line", "stopped"].contains(error.key) { beCautious(error.key) }
        }
        let mine = parsed.messages.filter { ElmReply.answers($0.payload, to: request) }
        if mine.count != parsed.messages.count {
            let stale = parsed.messages.filter { !ElmReply.answers($0.payload, to: request) }
            log.log(.info, "discarded \(stale.count) frame(s) that do not answer \(Bytes.hex(request)): "
                + stale.map { "\($0.source) \(Bytes.hex($0.payload))" }.joined(separator: ", "))
            parsed.messages = mine
            parsed.partial = true
            outOfStep = true
        }
        return parsed
    }

    /// Sends every setting again after the adapter lost them, and points it back at the broadcast address.
    /// Caller holds the queue. Throws when the adapter does not take them: nothing is sent to the vehicle
    /// through an adapter in an unknown state.
    private func setUpAgain() async throws {
        log.log(.info, "the adapter restarted; sending its settings again")
        addressing = .unknown
        needsSetup = false
        do {
            for c in ["ATE0", "ATL0", "ATS0", "ATH1"] { try await atOK(c) }
            // ERR94 and LV RESET block the CAN protocols until the events are forgotten (ELM327 1.3a+;
            // an older chip answers `?`, which is fine).
            _ = try? await at("ATFE")
            if let protocolID { try await atOK("ATTP\(protocolID)") }
            slow = false
            baseST = AdapterProfile.defaultST
            if profile.setTimeout { _ = try? await at("ATST\(AdapterProfile.defaultST)") }
            await restoreBroadcast()
            guard addressing == .broadcast, !needsSetup else {
                throw ElmError.adapter("the adapter restarted and did not take its settings again")
            }
        } catch {
            needsSetup = true
            addressing = .unknown
            throw error
        }
    }

    // MARK: - Connect

    func connect() async throws {
        try await openAdapter()
        try await detectVehicle()
    }

    /// The last `detectVehicle` failed because the adapter answers and no vehicle does.
    private(set) var vehicleSilent = false

    /// Opens the transport and initialises the adapter. Adapter-local AT commands only; nothing reaches the car.
    /// `patience`: how long to wait for an adapter that is out of range (`ByteStream.open(patience:)`).
    func openAdapter(patience: TimeInterval = 0) async throws {
        do {
            try await stream.open(patience: patience)
            for (k, v) in stream.details { identity[k] = v }
            identity["transport"] = stream.streamDescription
            log.log(.info, "link up: \(stream.streamDescription)")

            profile = AdapterProfile.unprobed()
            let banner = try await reset()
            identity["elm_version"] = banner.first(where: { $0.uppercased().contains("ELM") }) ?? banner.last ?? "unknown"

            for c in ["ATE0", "ATL0", "ATS0", "ATH1", "ATSP0"] {
                let reply = Elm327.cleanLines(try await cmd(c))
                if reply.last == "?" { throw TransportError.failed("the adapter rejected \(c)") }
            }
            let sti = Elm327.cleanLines(try await cmd("STI"))
            if let v = sti.last, v != "?" { identity["stn_version"] = v }
            // The two timing commands a real chip has and some clones lack. Both are the power-on
            // defaults, so asking leaves the adapter as it was (the package's clone probes).
            var takes: [String: Bool] = [:]
            for probe in ["ATAT1", "ATST\(AdapterProfile.defaultST)"] {
                takes[probe] = ElmReply.lines(try await cmd(probe)).map(ElmReply.normalized).contains("OK")
            }
            profile = AdapterProfile.classify(banner: identity["elm_version"], sti: sti.last,
                                              atat1: takes["ATAT1"] ?? false,
                                              atst32: takes["ATST\(AdapterProfile.defaultST)"] ?? false)
            slow = false
            baseST = AdapterProfile.defaultST
            identity["adapter_class"] = profile.chip.rawValue
            if !profile.tells.isEmpty { identity["adapter_tells"] = profile.tells.joined(separator: "; ") }
            log.log(.info, "adapter class: \(profile.chip.rawValue)"
                + (profile.tells.isEmpty ? "" : " (\(profile.tells.joined(separator: "; ")))"))
            let voltage = Elm327.parseVoltage(try await cmd("ATRV"))
            if let v = voltage { identity["voltage_v"] = String(format: "%.1f", v) }
            voltageAnswers = voltage != nil
            // Fresh from ATZ: the functional header, the automatic receive filter, no flow-control override.
            needsSetup = false
            outOfStep = false
            restartUnreported = false
            addressing = .broadcast
        } catch {
            await disconnect()
            throw error
        }
    }

    /// The resets tried at connect, in order: the full reset, the warm start, the defaults without a
    /// restart. Each is sent once: three commands at most, never a loop.
    static let resetCommands = ["ATZ", "ATWS", "ATD"]

    /// Brings the adapter to a known state: `ATZ`, and where that gets no answer or a `?`, `ATWS` and
    /// then `ATD`. Returns the banner lines; `identity["reset"]` names the command that worked. `ATD`
    /// prints no banner, so the version is then asked for with `ATI`.
    ///
    /// Only the first reset waits the long reset timeout (link set-up plus a cold start). Once one has
    /// gone unanswered the link is up and the adapter is either not there or not restarting: the others
    /// get the ordinary command timeout, so an adapter that says nothing is given up on in
    /// reset + 2 × command, not 2 × reset + command. A link that is gone ends it at once.
    private func reset() async throws -> [String] {
        var silent: Error?
        for command in Self.resetCommands {
            // BT clones: link setup plus reset took 3.7 s on the reference hardware, so the reset gets a long timeout.
            let timeout = command == "ATD" || silent != nil ? profile.timeouts.command : profile.timeouts.reset
            let text: String
            do {
                text = try await cmd(command, timeout: timeout)
            } catch {
                silent = silent ?? error
                log.log(.info, "reset: no answer to \(command)")
                if let lost = error as? TransportError, lost.isLinkLost { break }
                continue
            }
            let all = ElmReply.lines(text).filter { ElmReply.normalized($0) != command }   // echo is still on
            let lines = Elm327.cleanLines(all.joined(separator: "\r"))
            let refused = all.contains { ElmReply.normalized($0) == "?" }
                || (command == "ATD" ? !all.contains { ElmReply.normalized($0) == "OK" } : lines.isEmpty)
            if refused {
                log.log(.info, "reset: \(command) refused")
                continue
            }
            identity["reset"] = command
            if command != "ATZ" { log.log(.info, "reset: the adapter did not take ATZ; \(command) worked") }
            guard command == "ATD" else { return lines }
            return Elm327.cleanLines((try? await cmd("ATI")) ?? "")
        }
        if let silent {
            // The advice is translated; the underlying error stays as the system reported it.
            throw TransportError.failed(String(localized: "ADAPTER_SILENT") + " (\(silent.localizedDescription))")
        }
        throw TransportError.failed(String(localized: "ADAPTER_REFUSED_RESET"))
    }

    /// Finds the protocol and the dialect (`ProtocolDetect`): the adapter's own search first, then every
    /// protocol by hand, and on a CAN bus that carries frames but no classic answer, the OBD-on-UDS probes.
    /// `chosen`: a protocol the person picked (`ProtocolDetect.chosen`), tried alone; nil searches.
    /// `remembered`: the protocol this adapter's last vehicle used (`ProtocolMemory`), tried first.
    /// `keepLinkIfSilent`: when no vehicle answers (the ignition is off) the link stays up, and this can be
    /// asked again; `vehicleSilent` tells that failure from the others, which always hang up.
    func detectVehicle(chosen: String? = nil, remembered: String? = nil, keepLinkIfSilent: Bool = false) async throws {
        connected = true
        vehicleSilent = false
        do {
            let link = ProtocolDetect.Link(
                at: { try await self.cmd($0) },
                ask: { payload, id, timeout in try await self.probe(payload, protocolID: id, timeout: timeout) },
                searchTimeout: profile.timeouts.search)
            let pause = minInterval > 0 ? ProtocolDetect.searchRetryPause : 0
            let found: ProtocolDetect.Result
            do {
                var paced = link
                paced.pause = { _ in try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) }
                found = try await ProtocolDetect.run(paced, protocols: protocols, chosen: chosen,
                                                     retrySkippedRate: !profile.trustsNoData, remembered: remembered,
                                                     searchAttempts: ProtocolDetect.searchAttempts)
            } catch ProtocolDetect.Failure.nothingAnswered(let sawBus) {
                // A bus that carries frames with no OBD ECU on it, or no bus at all (ignition off).
                vehicleSilent = true
                throw TransportError.failed(String(localized: sawBus ? "NO_VEHICLE" : "NO_BUS"))
            } catch ProtocolDetect.Failure.adapterReset(let fault) {
                throw TransportError.failed(fault.meaning)
            } catch TransportError.timeout(let message) {
                // Not "the connection timed out": the adapter itself stopped answering during the search.
                throw TransportError.failed("the adapter stopped answering while the vehicle's protocol was being searched (\(message))")
            }
            protocolID = found.protocolID
            settings = ProtocolDetect.settings(found.protocolID, protocols: protocols)
            dialect = found.dialect
            udsResponders = found.dialect == .obdOnUds ? found.responders : []
            udsRequirements = [:]
            // The CAN descriptions keep their old wording: screens and stored sessions match on it.
            let name = found.protocolID.first.flatMap { Elm327.canProtocols[$0]?.0 }
                ?? protocols.first { $0.id == found.protocolID }?.name
                ?? "ELM protocol \(found.protocolID)"
            identity["protocol"] = name
            identity["protocol_id"] = found.protocolID
            identity["protocol_search"] = found.remembered ? "remembered" : found.automatic ? "automatic"
                : chosen != nil ? "chosen by hand" : "manual sweep"
            if chosen == nil, ProtocolDetect.chosen(remembered) != nil {
                identity["protocol_memory"] = found.remembered ? "hit" : "miss"
            }
            identity["obd_dialect"] = found.dialect.rawValue
            log.log(.info, "protocol: \(name) (\(found.automatic ? "found by the adapter" : "found by trying each protocol")), "
                + (found.dialect == .obdOnUds ? "OBD on UDS" : "classic OBD"))
            if found.dialect == .obdOnUds { await readRequirements() }
        } catch {
            if !(keepLinkIfSilent && vehicleSilent) { await disconnect() }
            throw error
        }
    }

    /// `22 F4 1C` to each OBD-on-UDS responder, physically: the OBD requirement it is certified to, which
    /// tells a ZEVonUDS ECU (J1979-3) from a combustion one (J1979-2).
    private func readRequirements() async {
        for ecu in udsResponders {
            guard let answers = try? await readUDS(ObdOnUds.readRequest([ObdOnUds.requirementDID]), ecu: ecu),
                  let p = answers.first(where: { $0.payload.count >= 4 && $0.payload[0] == 0x62 && $0.payload[1] == 0xF4 && $0.payload[2] == 0x1C })?.payload
            else { continue }
            udsRequirements[ecu] = p[3]
            identity["obd_requirement_\(ecu)"] = String(p[3])
        }
        if !udsRequirements.isEmpty {
            log.log(.info, "OBD requirement per ECU (F41C): " + udsRequirements.sorted { $0.key < $1.key }
                .map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        }
    }

    /// True when a responder reported a ZEV requirement (`ObdOnUds.zevRequirements`): SAE J1979-3.
    var isZEV: Bool { udsRequirements.values.contains { ObdOnUds.zevRequirements.contains($0) } }

    /// One read during detection, parsed with the framing of the protocol being tried. A read the adapter
    /// does not finish in time (a K-line initialisation can hang) is stopped and counts as no answer.
    private func probe(_ payload: [UInt8], protocolID id: String?, timeout: TimeInterval) async throws -> ElmReply.Parsed {
        await acquire()
        defer { release() }
        settings = ProtocolDetect.settings(id, protocols: protocols)
        let text: String
        do {
            text = try await transmit(payload, grant: .read, timeout: timeout, on: .broadcast)
        } catch TransportError.timeout {
            // `transmit` has already stopped the adapter and brought it back to its prompt.
            return ElmReply.Parsed()
        }
        var parsed = parse(text, request: payload)
        // The automatic search may land on a 29-bit bus: read the same text that way before giving up.
        if id == nil, parsed.messages.isEmpty, parsed.partial {
            settings.idBits = 29
            parsed = parse(text, request: payload)
        }
        return parsed
    }

    func disconnect() async {
        connected = false
        await stream.close()
        log.log(.info, "link closed")
    }

    // MARK: - Exchange

    /// Sends one OBD request and returns every ECU's reassembled answer.
    ///
    /// On an OBD-on-UDS vehicle the request is asked through UDS and the answers are handed back in the
    /// classic shape, so the caller does not need to know. When any ECU answers "busy, repeat request"
    /// (`7F xx 21`) the read is repeated after 200 ms, up to five times, and the answers are merged per ECU
    /// (ISO 15765-4 Figure 4). Only read-only services come through here, so nothing else is repeated.
    func exchange(_ payload: [UInt8], search: Bool = false) async throws -> [EcuResponse] {
        guard let service = payload.first, Self.readOnlyServices.contains(service) else {
            throw TransportError.failed(
                "service 0x\(Bytes.hx(Int(payload.first ?? 0))) is not a read-only OBD service and will not be sent")
        }
        let wire = try onTheWire(payload)
        await acquire()
        defer { release() }
        if dialect == .obdOnUds, !udsResponders.isEmpty, !ObdOnUds.isFunctional(wire) {
            // J1979-2: only four requests may go functionally; the rest is asked of each ECU on its own id.
            var all: [EcuResponse] = []
            for ecu in udsResponders {
                guard let request = ObdOnUds.requestID(forReply: ecu) else { continue }
                let patience = profile.timeouts.read
                all += (try? await ResponsePending.repeatingBusy {
                    try await self.targetedLocked(wire, to: request, from: ecu, timeout: patience)
                }) ?? []
            }
            if all.isEmpty { throw ElmError.noData("no answer to \(Bytes.hex(wire))") }
            return try asAsked(all, classic: payload, wire: wire)
        }
        var first = true
        let responses = try await ResponsePending.repeatingBusy {
            let isFirst = first
            first = false
            do {
                return try await self.askRead(wire, timeout: isFirst && search ? self.profile.timeouts.search
                                                                                : self.profile.timeouts.read,
                                              on: .broadcast).responses()
            } catch ElmError.noData(_) where !isFirst {
                return []  // nobody answered the repeat: the answers already had stand
            }
        }
        return try asAsked(responses, classic: payload, wire: wire)
    }

    /// What a live read brought, and when: `at` is taken as the adapter's prompt arrives, so a value is
    /// stored with the time it was read and not the time the screen got round to it.
    struct LiveAnswer {
        var responses: [EcuResponse]
        var at: Date
    }

    /// Whether the link keeps working while the app is not on screen (`ByteStream.runsInBackground`).
    nonisolated var linkRunsInBackground: Bool { stream.runsInBackground }

    /// Whether several Mode 01 PIDs may be asked in one request here: classic OBD on CAN only. (OBD on
    /// UDS has its own multi-DID read; K-line and J1850 carry one PID per request.)
    var multiPIDPossible: Bool { settings.can && dialect == .classic }

    /// One live request — `01 <pid>`, `06 <mid>`, or `01` with up to six PIDs on CAN — and the time its
    /// answer arrived. Every ECU's answer is returned whole; a multi-PID answer is split by the caller
    /// (`MultiPID.singles`).
    func readLive(_ payload: [UInt8]) async throws -> LiveAnswer {
        if payload.count > 2 {
            guard payload.first == 0x01, payload.count - 1 <= MultiPID.maxPerRequest, multiPIDPossible else {
                throw TransportError.failed("several PIDs in one request need Mode 01 on a CAN vehicle, six at most")
            }
        }
        let responses = try await exchange(payload)
        return LiveAnswer(responses: responses, at: lastPrompt)
    }

    /// The bytes that stand for a classic request on this vehicle.
    private func onTheWire(_ payload: [UInt8]) throws -> [UInt8] {
        guard dialect == .obdOnUds, let service = payload.first, service <= 0x0A else { return payload }
        guard let uds = ObdOnUds.request(payload) else {
            // A classic request with no J1979-2 counterpart here (Mode 02: freeze frames are read as
            // `19 04` by `FreezeFrame.readUDS`; Mode 08). The same as an unsupported identifier.
            throw ElmError.noData("not read on an OBD-on-UDS vehicle")
        }
        return uds
    }

    /// The answers in the shape of the request the caller made.
    private func asAsked(_ responses: [EcuResponse], classic: [UInt8], wire: [UInt8]) throws -> [EcuResponse] {
        guard wire != classic else { return responses }
        let translated = responses.compactMap { r in
            ObdOnUds.classicResponse(r.payload, for: classic).map { EcuResponse(source: r.source, payload: $0) }
        }
        if translated.isEmpty { throw ElmError.noData("no answer to \(Bytes.hex(wire))") }
        return translated
    }

    // MARK: - Adapter check

    /// Measures the adapter itself: how fast it answers, whether it drops requests, whether a reply
    /// longer than one frame survives, and whether a single ECU can be addressed.
    ///
    /// Read-only throughout. The latency loop asks for the mode 01 support bitmap, which every OBD
    /// vehicle answers and which costs one frame; the multi-frame test asks for the VIN, which does not
    /// fit in one; the targeted test goes through the same path a per-ECU read would.
    func check(samples: Int = 12) async -> AdapterCheck {
        var device: String?
        var claimed: String?
        if let t = try? await cmd("ATI") { device = Elm327.cleanLines(t).first }
        if let t = try? await cmd("ATDP") { claimed = Elm327.cleanLines(t).first }

        var times: [TimeInterval] = []
        var unanswered = 0
        var responders: [String] = []
        for _ in 0..<samples {
            // The pacing wait happens before the clock starts, so it measures the adapter and not our
            // own politeness towards it.
            let wait = minInterval - Date().timeIntervalSince(lastRequest)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            lastRequest = Date()
            let started = Date()
            do {
                let replies = try await exchange([0x01, 0x00])
                if replies.isEmpty { unanswered += 1 } else { times.append(Date().timeIntervalSince(started)) }
                for r in replies where !responders.contains(r.source) { responders.append(r.source) }
            } catch {
                unanswered += 1
            }
        }

        var multiFrame: AdapterCheck.Outcome
        do {
            let replies = try await exchange([0x09, 0x02])
            let text = replies.first.flatMap { try? OBD.vehicleInfoText($0.payload, infoType: 0x02) }
            if let vin = text, OBD.isPlausibleVin(vin) {
                multiFrame = .worked(String(format: String(localized: "ADAPTER_MF_OK"), vin.count))
            } else if replies.isEmpty {
                multiFrame = .failed(String(localized: "ADAPTER_MF_SILENT"))
            } else if let vin = text, vin.count < 17 {
                // The classic single-frame truncation: the first frame arrived and the rest never did.
                multiFrame = .failed(String(format: String(localized: "ADAPTER_MF_PARTIAL"), vin.count))
            } else {
                // Full length but not a valid VIN, which means the bytes themselves came through wrong.
                multiFrame = .failed(String(localized: "ADAPTER_MF_CORRUPT"))
            }
        } catch {
            multiFrame = .failed(error.localizedDescription)
        }

        var targeted: AdapterCheck.Outcome
        do {
            guard isCAN else { throw TransportError.failed("single-ECU addressing needs a CAN vehicle") }
            // An ECU that answered on this bus, at its own width (AUD-28): 7E0/7E8 on 11-bit, 18DAxxF1 on 29-bit.
            let pairs = UDS.physicalPairs(responders: responders, headerLen: headerLen)
            let pair = pairs.first { pair in responders.contains { $0.replacingOccurrences(of: " ", with: "").uppercased() == pair.reply } }
                ?? pairs[0]
            let replies = try await exchangeTargeted([0x01, 0x00], to: pair.request, from: pair.reply, timeout: 4.0)
            targeted = replies.isEmpty
                ? .failed(String(localized: "ADAPTER_TARGETED_SILENT"))
                : .worked(String(localized: "ADAPTER_TARGETED_OK"))
        } catch {
            targeted = .failed(error.localizedDescription)
        }

        return AdapterCheck(
            device: device, claimedProtocol: claimed,
            latency: AdapterCheck.Latency(samples: times, unanswered: unanswered),
            multiFrame: multiFrame, targeted: targeted, at: Date())
    }

    /// Sends one request to a single ECU instead of broadcasting it.
    ///
    /// Three things have to change for a physical request, and the third is easy to miss: the request
    /// header (ATSH), the receive filter (ATCRA), and the flow control header (ATFCSH). A multi-frame
    /// reply needs a flow control frame sent back to the *request* ID; the ELM default derives it as
    /// reply-8, which is right for 7E0/7E8 and wrong elsewhere, and the reply then simply stops after the
    /// first frame.
    ///
    /// The whole sequence holds the command queue, because a poll landing between ATSH and ATAR would be
    /// sent to the targeted ECU — and would leave the adapter filtered to it afterwards.
    func exchangeTargeted(_ payload: [UInt8], to request: String, from reply: String,
                          timeout: TimeInterval? = nil) async throws -> [EcuResponse] {
        guard let service = payload.first, Self.readOnlyServices.contains(service) else {
            throw TransportError.failed("service 0x\(Bytes.hx(Int(payload.first ?? 0))) will not be sent")
        }
        guard fits(request), fits(reply), !request.contains(":"), !reply.contains(":") else {
            throw TransportError.failed("targeted requests need ids of this bus's width (11- or 29-bit CAN)")
        }
        let wire = try onTheWire(payload)
        await acquire()
        defer { release() }
        return try asAsked(try await targetedLocked(wire, to: request, from: reply,
                                                    timeout: timeout ?? profile.timeouts.targeted), classic: payload, wire: wire)
    }

    /// One read to one ECU on its physical id, the adapter set up for it and back to broadcast afterwards
    /// on every path. Caller holds the queue. The answers to `wire` as sent (no translation).
    private func targetedLocked(_ wire: [UInt8], to request: String, from reply: String,
                                timeout: TimeInterval) async throws -> [EcuResponse] {
        guard let service = wire.first, Self.readOnlyServices.contains(service) else {
            throw TransportError.failed("service 0x\(Bytes.hx(Int(wire.first ?? 0))) will not be sent")
        }
        // `defer` cannot await, so the restore is written out on both paths: leaving the adapter
        // filtered to one ECU would break every request after this one.
        do {
            addressing = .unknown
            try await setHeader(request)
            try await atOK("ATCRA\(reply)")
            for command in ["ATFCSH\(request)", "ATFCSD300000", "ATFCSM1"] {
                if !(try await at(command)).contains("OK") {
                    throw TransportError.failed("the adapter does not support \(command.prefix(6))")
                }
            }
            let target = Addressing.module(tx: request, rx: reply, ext: nil)
            addressing = target
            let responses = try await askRead(wire, timeout: timeout, on: target).responses()
            await restoreBroadcast()
            return responses
        } catch {
            await restoreBroadcast()
            throw error
        }
    }

    /// A UDS read (`19 …`, `22 …`) to one OBD-on-UDS responder, physically, as J1979-2 asks for everything
    /// but its four functional requests. Busy answers are repeated as in `exchange`. Raw UDS answers.
    func readUDS(_ wire: [UInt8], ecu reply: String, timeout: TimeInterval? = nil) async throws -> [EcuResponse] {
        guard let service = wire.first, service == ObdOnUds.readDTC || service == ObdOnUds.readDID else {
            throw TransportError.failed("only UDS reads (19, 22) go through this path")
        }
        guard let request = ObdOnUds.requestID(forReply: reply), fits(request), fits(reply) else {
            throw TransportError.failed("\(reply) is not an OBD responder id on this bus")
        }
        await acquire()
        defer { release() }
        let patience = timeout ?? profile.timeouts.read
        return try await ResponsePending.repeatingBusy {
            try await self.targetedLocked(wire, to: request, from: reply, timeout: patience)
        }
    }

    /// How many DIDs one physical `22` carries through this adapter: six (J1979-2 6.3.1.1) on an STN,
    /// which sends a long request as ISO-TP segments; three on an ELM327, whose request is one frame.
    var didsPerRequest: Int {
        segmentsLongRequests ? ObdOnUds.maxDIDsPhysical : (Self.singleFrameLimit(extended: false) - 1) / 2
    }

    /// What a multi-DID read brought, and what it says about the DIDs that are missing from it.
    struct DIDRead: Equatable {
        /// Each DID's data.
        var data: [UInt16: [UInt8]] = [:]
        /// DIDs the ECU said it does not have (`ObdOnUds.absentNRCs`), or left out of an answer it gave.
        /// Only these count against a DID; silence, a lost link, "busy" and a refusal that depends on the
        /// vehicle's state (conditions not correct, with the ignition on and the engine off) do not.
        var refused: Set<UInt16> = []
        /// The ECU said busy / still pending (NRC 21 / 78) to at least one request: it is there, the answer
        /// is not. Says nothing about whether the DIDs are supported.
        var busy = false
        /// The link to the adapter went away during the read (its description). Nothing after it was asked.
        var linkLost: String?
    }

    /// Several DIDs from one OBD-on-UDS responder: DIDs of known length `didsPerRequest` per physical
    /// request, the others alone. A multi-DID request the ECU refuses as a whole (for any reason but
    /// busy), or answers with something that cannot be split, is asked again one DID at a time.
    ///
    /// An answer is split with the package's lengths, so it is only believed when it splits into exactly
    /// DIDs that were asked for: an ECU whose DID is longer or shorter than the table says would otherwise
    /// hand the bytes of one value to the next. Anything else is asked one DID at a time, where no length
    /// is needed.
    func readDIDsDetailed(_ dids: [UInt16], ecu: String, package: DataPackage = .bundled) async -> DIDRead {
        var out = DIDRead()
        let lengths = package.udsDIDLengths
        /// The answers, or nil when there were none; a link that is gone is noted and ends the read.
        func ask(_ wire: [UInt8]) async -> [EcuResponse]? {
            do {
                return try await readUDS(wire, ecu: ecu)
            } catch let error as TransportError where error.isLinkLost {
                out.linkLost = error.errorDescription ?? "link lost"
                return nil
            } catch {
                return nil
            }
        }
        func single(_ did: UInt16) async {
            guard out.linkLost == nil, let answers = await ask(ObdOnUds.readRequest([did])) else { return }
            let head: [UInt8] = [0x62, UInt8(did >> 8), UInt8(did & 0xFF)]
            if let hit = answers.first(where: { Array($0.payload.prefix(3)) == head }) {
                out.data[did] = Array(hit.payload.dropFirst(3))
            } else if let nrc = Self.refusal(answers) {
                if ObdOnUds.busyNRCs.contains(nrc) { out.busy = true }
                else if ObdOnUds.absentNRCs.contains(nrc) { out.refused.insert(did) }
            }
        }
        for chunk in ObdOnUds.batches(dids, lengths: lengths, size: didsPerRequest) {
            if out.linkLost != nil { break }
            if chunk.count == 1 { await single(chunk[0]); continue }
            guard let answers = await ask(ObdOnUds.readRequest(chunk)) else { continue }
            if let positive = answers.first(where: { $0.payload.first == 0x62 }) {
                if let items = try? DataDecode.udsReadDIDs(positive.payload, didLengths: lengths),
                   !items.isEmpty, items.allSatisfy({ chunk.contains($0.did) }),
                   Set(items.map(\.did)).count == items.count {
                    for item in items { out.data[item.did] = item.data }
                    // A DID left out of a positive answer is one this ECU does not have (ISO 14229-1).
                    out.refused.formUnion(chunk.filter { out.data[$0] == nil })
                    continue
                }
                // An ECU with other lengths than the table's: one at a time, where no length is needed.
            } else {
                guard let nrc = Self.refusal(answers) else { continue }
                if ObdOnUds.busyNRCs.contains(nrc) { out.busy = true; continue }
                // Any other refusal of the group may be about one DID of it (out of range, conditions not
                // correct): each is asked alone, and what counts against a DID is its own answer.
            }
            for did in chunk { await single(did) }
        }
        return out
    }

    /// The NRC of the first negative response to a `22`, if any.
    private static func refusal(_ answers: [EcuResponse]) -> UInt8? {
        answers.first { $0.payload.count >= 3 && $0.payload[0] == 0x7F && $0.payload[1] == ObdOnUds.readDID }?.payload[2]
    }

    /// Each DID's data (see `readDIDsDetailed`).
    func readDIDs(_ dids: [UInt16], ecu: String, package: DataPackage = .bundled) async throws -> [UInt16: [UInt8]] {
        await readDIDsDetailed(dids, ecu: ecu, package: package).data
    }

    /// Restores broadcast addressing. Always called after a targeted request.
    /// `addressing` becomes `.broadcast` only when the adapter said OK to the header and to the filter.
    private func restoreBroadcast() async {
        addressing = .unknown
        _ = try? await at("ATFCSM0")
        var ok = true
        if headerLen == 8 {
            // the 29-bit OBD functional header 18DB33F1
            ok = (try? await atOK("ATCP18")) != nil && ok
            ok = (try? await atOK("ATSHDB33F1")) != nil && ok
        } else {
            ok = (try? await atOK("ATSH7DF")) != nil && ok
        }
        ok = (try? await atOK("ATAR")) != nil && ok
        if ok && !needsSetup { addressing = .broadcast }
    }

    /// Sets the request header. A 29-bit id goes in two parts: its priority byte with ATCP, the other
    /// three bytes with ATSH (the ELM327 datasheet's 29-bit header). Caller holds the queue. The adapter
    /// must say OK: a header it did not take would send the request to whoever the last header named.
    private func setHeader(_ id: String) async throws {
        guard Self.idFits(id, headerLen: id.count == 8 ? 8 : 3), !id.contains(":") else {
            throw TransportError.failed("'\(id)' is not a CAN id and will not be sent to the adapter")
        }
        if id.count == 8 {
            try await atOK("ATCP\(id.prefix(2))")
            try await atOK("ATSH\(id.dropFirst(2))")
        } else {
            try await atOK("ATSH\(id)")
        }
    }

    /// An 11-bit id (exactly 3 hex digits, at most 7FF, optionally ":xx" — one extended address byte) on
    /// an 11-bit bus, or a 29-bit id (exactly 8 hex digits, at most 1FFFFFFF) on a 29-bit bus. Nothing else:
    /// these strings end up inside AT commands.
    static func idFits(_ id: String, headerLen: Int) -> Bool {
        let parts = id.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 1 || parts.count == 2, parts.allSatisfy(isHexASCII) else { return false }
        if headerLen == 8 {
            return parts.count == 1 && parts[0].count == 8 && (UInt32(parts[0], radix: 16) ?? .max) <= 0x1FFF_FFFF
        }
        guard parts[0].count == 3, (UInt32(parts[0], radix: 16) ?? .max) <= 0x7FF else { return false }
        return parts.count == 1 || parts[1].count == 2
    }

    private static func isHexASCII(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy {
            ("0"..."9").contains($0) || ("A"..."F").contains($0) || ("a"..."f").contains($0)
        }
    }

    /// The id fits this connection: a CAN vehicle, and the id is of the bus's width. On K-line and J1850
    /// there is no per-module addressing of this kind at all.
    private func fits(_ id: String) -> Bool { isCAN && Self.idFits(id, headerLen: headerLen) }

    // MARK: - Clearing fault codes (writes: each one only after the user confirmed it on screen)

    /// A write or a clear was not sent because the vehicle did not say it is standing still.
    struct NotStationary: LocalizedError, Equatable {
        let verdict: Stationary.Verdict
        var errorDescription: String? {
            String(localized: verdict == .unknown ? "CLEAR_SPEED_UNKNOWN" : "CLEAR_STOP_FIRST")
        }
    }

    /// Asks the vehicle for its speed now (`01 0D` on the broadcast address). Caller holds the queue, so
    /// nothing can come between this and the request it guards. Only a `41 0D` that answers this very
    /// request counts (`parse`); silence, a refusal, a late frame for something else and every failure on
    /// the way are "unknown", and unknown does not allow a write.
    private func speedNow() async -> Stationary.Verdict {
        guard let wire = try? onTheWire(Stationary.request) else { return .unknown }
        var answers: [EcuResponse] = []
        if dialect == .obdOnUds, !udsResponders.isEmpty {
            // `22 F4 0D` is not a functional request in J1979-2: asked of each responder on its own id.
            for ecu in udsResponders {
                guard let request = ObdOnUds.requestID(forReply: ecu),
                      let got = try? await targetedLocked(wire, to: request, from: ecu, timeout: profile.timeouts.read) else { continue }
                answers += (try? asAsked(got, classic: Stationary.request, wire: wire)) ?? []
            }
        } else {
            guard let text = try? await transmit(wire, grant: .read, timeout: profile.timeouts.read, on: .broadcast) else { return .unknown }
            answers = (try? asAsked(parse(text, request: wire).messages, classic: Stationary.request, wire: wire)) ?? []
        }
        let verdict = Stationary.verdict(answers)
        if verdict != .stationary {
            log.log(.info, "speed check: \(verdict == .unknown ? "the vehicle gave no speed" : "the vehicle is moving")")
        }
        return verdict
    }

    /// The speed asked now, for a caller that prepares a write: the write itself asks again, inside its own
    /// hold of the adapter (`requireStationary`). A read.
    func stationaryNow() async -> Stationary.Verdict {
        await acquire()
        defer { release() }
        return await speedNow()
    }

    /// Whether a module id (`714`, `6F1:12`, `18DA10F1`) can be addressed on the bus this adapter is on.
    func fitsBus(_ id: String) -> Bool { fits(id) }

    /// Throws unless the vehicle says, now, that it is standing still. Caller holds the queue.
    private func requireStationary() async throws {
        let verdict = await speedNow()
        guard verdict.allowsWrites else { throw NotStationary(verdict: verdict) }
    }

    /// SAE J1979 Mode 04 to every OBD ECU: clears the emission fault codes, freeze frames and readiness. Not a
    /// read, so it is not in `readOnlyServices`; `WritePolicy` allows it once the user confirmed it (no Pro mode
    /// needed, the same as the desktop). The speed is asked immediately before, inside the same hold of the
    /// adapter, and the clear is not sent unless the vehicle is standing still. Returns each ECU's answer
    /// (`44` = cleared, `7F 04 22` = engine running).
    func clearEmissionCodes(confirmed: Bool) async throws -> [EcuResponse] {
        let payload: [UInt8] = [0x04]
        guard confirmed else {
            throw TransportError.failed("clearing fault codes needs the user's confirmation")
        }
        // On OBD on UDS the same clear is `14 FF FF 33`, functional (J1979-2 7.4), behind exactly the same
        // gate: the user's confirmation, then the speed asked now, inside this hold of the adapter.
        let uds = dialect == .obdOnUds
        let wire = uds ? ObdOnUds.clear : payload
        await acquire()
        defer { release() }
        try await requireStationary()
        log.log(.info, uds ? "clearing emission fault codes (14 FF FF 33), confirmed by the user"
                           : "clearing OBD fault codes (Mode 04), confirmed by the user")
        // Not Pro: the emission clear is the one request the policy lets through on the confirmation alone.
        let text: String
        do {
            text = try await transmit(wire, grant: .approved(pro: false), timeout: profile.timeouts.clear, on: .broadcast)
        } catch {
            await longTimeout(false)
            throw error
        }
        // The clear went out with the adapter's long wait (a clear is slow, and it is not sent twice);
        // the live poll that follows gets the usual one back.
        await longTimeout(false)
        let answers: [EcuResponse]
        do {
            answers = try parse(text, request: wire).responses()
        } catch ElmError.noData {
            return []
        }
        guard uds else { return answers }
        // In the classic shape for the caller: `54` → `44`, `7F 14 nrc` → `7F 04 nrc`.
        return answers.compactMap { a in
            if a.payload.first == 0x54 { return EcuResponse(source: a.source, payload: [0x44]) }
            if a.payload.count >= 3, a.payload[0] == 0x7F, a.payload[1] == 0x14 {
                return EcuResponse(source: a.source, payload: [0x7F, 0x04, a.payload[2]])
            }
            return nil
        }
    }

    /// What a module said to a confirmed clear.
    enum ClearOutcome: Equatable {
        /// `54`.
        case cleared
        /// `7F 14 <nrc>`.
        case refused(UInt8)
        /// The clear was sent and no final answer came (silence, only "response pending", a lost link).
        /// Not a refusal: the memory may or may not have been cleared.
        case unknown
    }

    /// Clears one module's fault memory: extended session (10 03), then 14 FF FF FF, then the default session
    /// (10 01) again. A Pro-mode write (`WritePolicy`), sent only after the user confirmed it and only to a
    /// vehicle that says it is standing still. Works on every addressing the scan finds: 11-bit, BMW D-CAN
    /// extended ("6F1:12" / "612:F1") and 29-bit.
    func clearModuleFaults(request: String, reply: String, pro: Bool, confirmed: Bool) async throws -> ClearOutcome {
        let clear: [UInt8] = [0x14, 0xFF, 0xFF, 0xFF]
        guard confirmed, WritePolicy.mayApprove(clear, pro: pro) else {
            throw TransportError.failed("clearing a module's fault memory needs Pro mode and the user's confirmation")
        }
        guard fits(request), fits(reply) else {
            throw TransportError.failed("module id \(request) does not fit this CAN bus")
        }
        let module = Module(request: request, reply: reply)
        await acquire()
        defer { release() }
        try await requireStationary()
        log.log(.info, "clearing the fault memory of \(request), confirmed by the user")
        var outcome = ClearOutcome.unknown
        var failure: Error?
        do {
            try await setTarget(module, timeout: 1.0)
            _ = try await scanRead([0x10, 0x03], module: module, timeout: 1.0)
            // The header, filter and flow control are set again immediately before the write, from the
            // adapter's own OK and not from what was true a request ago.
            try await setTarget(module, timeout: 1.0)
            let before = requestsWritten
            do {
                let replies = try await scanRead(clear, module: module, timeout: 1.0, grant: .approved(pro: pro))
                // "Response pending" (7F 14 78) is not an answer: the decisive one follows it, or nothing does.
                let answer = CodingWrite.decisive(replies, from: module.rx)
                if answer?.first == 0x54 { outcome = .cleared }
                else if let nrc = CodingWrite.nrc(answer) { outcome = .refused(nrc) }
            } catch {
                // Not sent at all is a failure to report; sent and then lost is an unknown outcome.
                if requestsWritten == before { throw error }
                log.log(.info, "the clear was sent and its answer was lost: \(error.localizedDescription)")
            }
            _ = try? await scanRead([0x10, 0x01], module: module, timeout: 1.0)
        } catch {
            failure = error
        }
        do { try await restoreScanState(extended: module.ext != nil) } catch { failure = failure ?? error }
        if let failure { throw failure }
        return outcome
    }

    /// Pro-mode write of one data identifier (`2E <did> <value>`: VW coding 0600, an adaptation channel, or any
    /// manufacturer DID), confirmed by the user. One exchange holding the adapter: the speed check → extended
    /// session → the owner's login when a code is given (27 03 seed → key = seed + code → 27 04) → read the
    /// current value (the backup) → `onBackup` (the journal; if it throws, nothing is written) → write → read
    /// back → default session.
    ///
    /// Nothing is written when the vehicle does not say it is standing still, the backup cannot be read, the
    /// value changed since `expectOld` was read, or the length differs (`CodingWrite.shouldWrite`). Before
    /// every request that is not a read the adapter is pointed at the module again and must say OK. The write
    /// is sent once. If its answer is lost in any way the result is `outcomeUnknown`, never a refusal.
    func writeDID(request: String, reply: String, did: UInt16, value: [UInt8], expectOld: [UInt8]?,
                  loginCode: UInt32?, pro: Bool, confirmed: Bool,
                  onBackup: @escaping @Sendable ([UInt8]) async throws -> Void) async throws -> CodingWrite.Result {
        let write = CodingWrite.writeRequest(did: did, value: value)
        guard confirmed, WritePolicy.mayApprove(write, pro: pro),
              loginCode == nil || WritePolicy.mayApprove([0x27, CodingWrite.securityLevel], pro: pro) else {
            throw TransportError.failed("writing to a module needs Pro mode and the user's confirmation")
        }
        guard fits(request), fits(reply) else {
            throw TransportError.failed("module id \(request) does not fit this CAN bus")
        }
        let module = Module(request: request, reply: reply)
        // Refused before the session, the login and the backup: a write that cannot leave whole is not begun.
        guard fitsOneRequest(write.count, extended: module.ext != nil) else {
            throw TransportError.failed(String(format: String(localized: "ADAPTER_REQUEST_TOO_LONG"),
                                               write.count, Self.singleFrameLimit(extended: module.ext != nil)))
        }
        let read = UDSIdent.request(did)
        await acquire()
        defer { release() }
        try await requireStationary()
        log.log(.info, String(format: "writing DID %04X of \(request), confirmed by the user", Int(did)))
        // The grant goes with the requests that need it and no others; the policy still decides each one.
        func ask(_ payload: [UInt8]) async throws -> [UInt8]? {
            let isRead = WritePolicy.isAllowedWithoutApproval(payload)
            if !isRead { try await setTarget(module, timeout: 1.5) }
            return CodingWrite.decisive(
                try await scanRead(payload, module: module, timeout: 1.5, grant: isRead ? .read : .approved(pro: pro)),
                from: module.rx)
        }
        var outcome: Result<CodingWrite.Result, Error>
        do {
            try await setTarget(module, timeout: 1.5)
            let session = try await ask(CodingWrite.session)
            guard session?.first == 0x50 else { throw CodingWrite.Refusal.sessionRefused(CodingWrite.nrc(session)) }
            if let loginCode {
                let seedAnswer = try await ask([0x27, CodingWrite.securityLevel])
                guard let sa = seedAnswer, sa.count >= 2, sa[0] == 0x67 else {
                    throw CodingWrite.Refusal.loginRefused(CodingWrite.nrc(seedAnswer) ?? 0)
                }
                let seed = Array(sa.dropFirst(2))
                if seed.contains(where: { $0 != 0 }) {  // an all-zero seed: already unlocked
                    let key = CodingWrite.loginKey(seed: seed, code: loginCode)
                    let keyAnswer = try await ask([0x27, CodingWrite.securityLevel + 1] + key)
                    guard keyAnswer?.first == 0x67 else {
                        throw CodingWrite.Refusal.loginRefused(CodingWrite.nrc(keyAnswer) ?? 0)
                    }
                }
            }
            let before = try await ask(read)
            guard let b = before, b.count >= 3, b[0] == 0x62 else {
                throw CodingWrite.Refusal.noBackup(CodingWrite.nrc(before).map { OBD.nrcLabel($0) }
                                                   ?? "no answer")
            }
            let old = Array(b.dropFirst(3))
            if try CodingWrite.shouldWrite(current: old, expected: expectOld, new: value) {
                try await onBackup(old)
                let written = requestsWritten
                var answer: [UInt8]?
                do {
                    answer = try await ask(write)
                } catch {
                    // Refused before it left (the adapter restarted, would not take the header, the
                    // policy): nothing was written and the error says so. Once it has left, a failure is
                    // a lost answer, and a lost answer is not a refusal.
                    if requestsWritten == written { throw error }
                    log.log(.info, "the write was sent and its answer was lost: \(error.localizedDescription)")
                }
                // An explicit refusal of this very request is a refusal. Anything else — the positive
                // answer, silence, a module still answering "response pending" when the adapter stopped
                // listening, an adapter that restarted — is settled by reading the value back, never by
                // sending the write again.
                if let nrc = CodingWrite.nrc(answer) { throw CodingWrite.Refusal.writeRefused(nrc) }
                let after = try? await ask(read)
                let readback = after.flatMap { $0 }.flatMap { $0.count >= 3 && $0[0] == 0x62 ? Array($0.dropFirst(3)) : nil }
                if answer?.first != 0x6E, readback != value {
                    throw CodingWrite.Refusal.outcomeUnknown(readback: readback)
                }
                outcome = .success(CodingWrite.Result(unchanged: false, old: old, new: value, readback: readback))
            } else {
                outcome = .success(CodingWrite.Result(unchanged: true, old: old, new: value, readback: old))
            }
        } catch {
            outcome = .failure(error)
        }
        _ = try? await scanRead([0x10, 0x01], module: module, timeout: 1.0)
        do {
            try await restoreScanState(extended: module.ext != nil)
        } catch {
            // What happened to the write is the news; a failed restore must not replace it.
            if case .success = outcome { outcome = .failure(error) }
        }
        return try outcome.get()
    }

    /// Convenience: the first ECU answer, or nil when nobody answered.
    func exchangeFirst(_ payload: [UInt8]) async throws -> EcuResponse? {
        try await exchange(payload).first
    }

    // MARK: - Manufacturer (VAG) module scan

    /// Reads a list of UDS identifiers from one module, read-only, on CAN (11-bit, or 29-bit 18DAxxF1).
    ///
    /// Used by the manufacturer module scan. Every payload must be a permitted read service — the same
    /// `readOnlyServices` allowlist that guards every other path, plus the scan's own `VAGScan.isReadOnly`
    /// as a second gate — so a write service cannot leave here even if a caller asked for one. The whole
    /// exchange holds the command queue, because a poll landing between the header change and a read would
    /// be sent to this module and would leave the adapter filtered to it afterwards.
    ///
    /// Flow control is set per the scan contract: the request header (ATSH), the receive filter (ATCRA),
    /// and a flow-control frame (ATFCSH + ATFCSD 30 00 00, then ATFCSM1) sent back to the *request* ID so a
    /// multi-frame reply is not cut off after its first frame. ATST is lengthened because a quiet module can
    /// be slow to answer and a many-module scan should not give up on it too early. The returned array is
    /// parallel to `reads`: one reassembled set of ECU responses per request, empty where the module stayed
    /// silent (which is not an error — most addresses hold nothing).
    /// The module scan's own gate, in front of the policy `transmit` applies: nothing but a read leaves
    /// here, whatever a caller asked for.
    private static func requireReadOnly(_ payload: [UInt8]) throws {
        guard VAGScan.isReadOnly(payload) else {
            throw TransportError.failed(
                "service 0x\(Bytes.hx(Int(payload.first ?? 0))) is not permitted by the module scan and will not be sent")
        }
    }

    func scanModule(request: String, reply: String, reads: [[UInt8]],
                    timeout: TimeInterval = 2.0) async throws -> [[EcuResponse]] {
        for payload in reads {
            try Self.requireReadOnly(payload)
        }
        guard fits(request), fits(reply) else {
            throw TransportError.failed("the module scan needs ids of this bus's width (11- or 29-bit CAN)")
        }
        // "6F1:12" / "612:F1": CAN id plus an extended address byte (ISO 15765-2, BMW D-CAN).
        let module = Module(request: request, reply: reply)
        await acquire()
        defer { release() }
        // `defer` cannot await, so the restore is written on both paths: leaving the adapter filtered to
        // one module (or with extended addressing still on) would break every request after this one.
        do {
            try await setTarget(module, timeout: timeout)
            var out: [[EcuResponse]] = []
            out.reserveCapacity(reads.count)
            for payload in reads {
                out.append(try await scanRead(payload, module: module, timeout: timeout))
            }
            try await restoreScanState(extended: module.ext != nil)
            return out
        } catch {
            try? await restoreScanState(extended: module.ext != nil)
            throw error
        }
    }

    /// The frames the car broadcasts by itself (`CANSignals`), heard with `ATMA` for `seconds` or until `maxFrames`.
    /// Nothing is sent to the vehicle: every command here is adapter-local. `filter`/`mask` (`ATCF` / `ATCM`) keep a
    /// clone's buffer from overflowing. Returns the frames heard and whether the buffer overflowed (`BUFFER FULL`).
    /// Afterwards formatting, the receive filter and the broadcast header are back at their defaults.
    func listen(filter: Int, mask: Int, seconds: TimeInterval,
                maxFrames: Int = 600) async throws -> (frames: [(String, [UInt8])], overflow: Bool) {
        guard isCAN else { throw TransportError.failed("listening to broadcast frames needs a CAN vehicle") }
        let width = headerLen
        await acquire()
        defer { release() }
        var frames: [(String, [UInt8])] = []
        var overflow = false
        do {
            _ = try? await at("ATCSM1")  // silent monitoring where the chip knows it; a "?" is fine
            try await atOK("ATCAF0")
            try await atOK("ATCF" + String(format: "%0\(width)X", filter))
            try await atOK("ATCM" + String(format: "%0\(width)X", mask))
            log.log(.tx, "ATMA")
            try await stream.write(Bytes.ascii("ATMA\r"))
            let end = Date().addingTimeInterval(seconds)
            var ended = false
            while frames.count < maxFrames {
                let left = end.timeIntervalSinceNow
                if left <= 0 { break }
                guard let raw = try? await stream.readUntil(0x0D, timeout: left) else { break }
                let chunk = Bytes.asciiString(raw)
                for line in ElmReply.lines(chunk.replacingOccurrences(of: ">", with: "")) {
                    if line.uppercased().contains("BUFFER") { overflow = true }
                    else if let f = CANSignals.frame(line, headerLen: width) { frames.append(f) }
                }
                if chunk.contains(">") { ended = true; break }  // monitoring stopped by itself
            }
            if !ended {
                do {  // any character ends monitoring
                    try await stream.write(Bytes.ascii(" "))
                    _ = try await stream.readUntil(elmPrompt, timeout: 1.0)
                } catch {
                    outOfStep = true
                }
            }
        } catch {
            await endListen()
            throw error
        }
        await endListen()
        log.log(.info, "listen \(String(format: "%X/%X", filter, mask)): \(frames.count) frames\(overflow ? ", buffer full" : "")")
        return (frames, overflow)
    }

    /// Raw frames off, receive filters (CRA and CF/CM) and the broadcast header back. Caller holds the queue.
    private func endListen() async {
        _ = try? await at("ATCAF1")
        _ = try? await at("ATCRA")
        await restoreBroadcast()
    }

    /// Model identification (`FWFingerprint`): one control unit's identification reads, nothing else — `22` with
    /// one DID, KWP `1A`/`21` with an identifier, OBD `09` with an InfoType. Its own gate, in front of the policy
    /// `transmit` applies, like `scanModule`.
    func identificationReads(request: String, reply: String, reads: [[UInt8]],
                             timeout: TimeInterval = 1.0) async throws -> [[EcuResponse]] {
        for payload in reads where !FWFingerprint.isIdentificationRead(payload) {
            throw TransportError.failed(
                "\(Bytes.hex(payload)) is not an identification read and will not be sent")
        }
        guard fits(request), fits(reply) else {
            throw TransportError.failed("the identification reads need ids of this bus's width (11- or 29-bit CAN)")
        }
        let module = Module(request: request, reply: reply)
        await acquire()
        defer { release() }
        do {
            try await setTarget(module, timeout: timeout)
            var out: [[EcuResponse]] = []
            for payload in reads {
                out.append(try await scanRead(payload, module: module, timeout: timeout))
            }
            try await restoreScanState(extended: module.ext != nil)
            return out
        } catch {
            try? await restoreScanState(extended: module.ext != nil)
            throw error
        }
    }

    /// A module's presence probe and, when it is there, the rest of its reads, in one hold of the command
    /// queue and one set-up of the adapter: the probe goes out first, `isPresent` judges its answer, and
    /// only then are `reads` sent. Used by the VW-group scan, where a probe and a read each used to pay for
    /// their own set-up and restore (ten adapter commands, a third of a second on a Bluetooth clone).
    ///
    /// `timeout` is the adapter's own wait for the probe and the reads alike. A module that is there
    /// answers within tens of milliseconds, with "response pending" if the real answer takes longer — and
    /// a read answered only with that is asked again under the long wait (`afterPending`) — so the wait can
    /// be the adapter's default, and a silent address then costs a fifth of a second instead of a whole one.
    ///
    /// With `restore: false` the adapter is left pointed at the module when this returns: the next module
    /// of the scan sets its own target, a read on the broadcast address restores it for itself
    /// (`transmit`), and anything that is not a read is refused while the adapter points elsewhere. The
    /// scan ends with `endModuleScan()` on every path.
    ///
    /// Returns nil for `reads` when the module was judged absent.
    ///
    /// `whenAbsent` is asked what to read when `isPresent` says no, and is given the probe's own answer so
    /// the caller can tell silence from a refusal. Those reads go out in the same set-up, which is the
    /// point: an address that answers "service not supported" to the identity DIDs can still have a fault
    /// memory worth reading, and asking for it in a second call would pay for a second ATSH, ATCRA and
    /// flow-control frame on an address the scan has already set up. Empty (the default) ends the set-up
    /// there, as before. They are read under the same `timeout` as everything else in this call: a module
    /// too slow to answer within it is simply not picked up here, the same as any other read in this pass.
    func scanModule(request: String, reply: String, probe: [UInt8], isPresent: ([EcuResponse]) -> Bool,
                    reads: [[UInt8]], timeout: TimeInterval, restore: Bool = true,
                    whenAbsent: ([EcuResponse]) -> [[UInt8]] = { _ in [] })
        async throws -> (probe: [EcuResponse], reads: [[EcuResponse]]?, absent: [[EcuResponse]]?) {
        for payload in [probe] + reads {
            try Self.requireReadOnly(payload)
        }
        guard fits(request), fits(reply) else {
            throw TransportError.failed("the module scan needs ids of this bus's width (11- or 29-bit CAN)")
        }
        let module = Module(request: request, reply: reply)
        await acquire()
        defer { release() }
        do {
            try await setTarget(module, timeout: timeout)
            let first = try await scanRead(probe, module: module, timeout: timeout)
            var rest: [[EcuResponse]]?
            var absent: [[EcuResponse]]?
            if isPresent(first) {
                var out: [[EcuResponse]] = []
                out.reserveCapacity(reads.count)
                for payload in reads {
                    // A read asked again under the long wait leaves the adapter's wait as it was before;
                    // a restart in between has voided the target, and `transmit` refuses then.
                    out.append(try await scanRead(payload, module: module, timeout: timeout))
                }
                rest = out
            } else {
                // Built from the probe's answer, so the allowlist is checked here rather than above: these
                // payloads did not exist when the call was made.
                let extra = whenAbsent(first)
                if !extra.isEmpty {
                    var out: [[EcuResponse]] = []
                    out.reserveCapacity(extra.count)
                    for payload in extra {
                        try Self.requireReadOnly(payload)
                        out.append(try await scanRead(payload, module: module, timeout: timeout))
                    }
                    absent = out
                }
            }
            if restore { try await restoreScanState(extended: module.ext != nil) }
            return (first, rest, absent)
        } catch {
            try? await restoreScanState(extended: module.ext != nil)
            throw error
        }
    }

    /// Points the adapter back at the broadcast address after a scan that left it at its last module.
    func endModuleScan() async {
        await acquire()
        defer { release() }
        guard addressing != .broadcast else { return }
        try? await restoreScanState(extended: false)
    }

    /// BMW D-CAN presence sweep: one request to each extended address on 6F1, holding the command queue
    /// for the whole batch so the per-address cost is three AT commands and one read, not a full set-up and
    /// restore. Returns the addresses that answered at all (a positive answer or any refusal: on BMW even
    /// "request out of range" means a module is there), with what they said.
    func sweepExtended(txID: String, addresses: [UInt8], probe: [UInt8],
                       timeout: TimeInterval = 0.25) async throws -> [UInt8: [EcuResponse]] {
        guard VAGScan.isReadOnly(probe) else {
            throw TransportError.failed("the sweep probe must be a read")
        }
        guard isCAN, headerLen == 3, Self.idFits(txID, headerLen: 3), !txID.contains(":") else {
            throw TransportError.failed("the BMW D-CAN sweep needs 11-bit CAN and an 11-bit request id")
        }
        await acquire()
        defer { release() }
        var found: [UInt8: [EcuResponse]] = [:]
        do {
            addressing = .unknown
            try await setHeader(txID)
            try await setWait(AdapterProfile.stHex(timeout))
            if !(try await at("ATFCSH\(txID)")).contains("OK") {
                throw TransportError.failed("the adapter does not support ATFCSH")
            }
            // ATFCSM1 is refused (`?`) until both the flow-control header and its data are set, so it can
            // only follow the first address's ATFCSD (ELM327 data sheet, "Altering Flow Control Messages").
            var userFlowControl = false
            for a in addresses {
                if Task.isCancelled { break }
                let ext = String(format: "%02X", a)
                if !(try await at("ATCEA\(ext)")).contains("OK") {
                    throw TransportError.failed("the adapter does not support CAN extended addressing (ATCEA), needed for BMW D-CAN")
                }
                let module = Module(tx: txID, rx: "6\(ext)", ext: ext, extRx: 0xF1)
                addressing = .unknown
                try await atOK("ATCRA\(module.rx)")
                try await atOK("ATFCSD\(ext)300000")
                if !userFlowControl {
                    if !(try await at("ATFCSM1")).contains("OK") {
                        throw TransportError.failed("the adapter does not support ATFCSM")
                    }
                    userFlowControl = true
                }
                addressing = module.addressing
                let replies = try await scanRead(probe, module: module, timeout: timeout)
                if !replies.isEmpty { found[a] = replies }
            }
            try await restoreScanState(extended: true)
            return found
        } catch {
            try? await restoreScanState(extended: true)
            throw error
        }
    }

    /// The ELM's own wait for a reply (ATST, in 4 ms steps, 0x19–0xFF). The adapter must give up before we
    /// do: if our read times out first, the next command we send interrupts it (it answers STOPPED) and is
    /// itself lost — which is how a BMW scan once left extended addressing switched on and every later OBD
    /// request unanswered.
    static func elmTimeoutHex(_ timeout: TimeInterval) -> String { AdapterProfile.stHex(timeout) }

    /// How long to wait on our side for an ELM that waits `timeout` itself: its own wait plus a margin for
    /// the link (BLE notifications) and a long multi-frame answer.
    static func readTimeout(forElm timeout: TimeInterval) -> TimeInterval {
        Double(Int(elmTimeoutHex(timeout), radix: 16) ?? 0x32) * 0.004 + 1.5
    }

    /// One module as the adapter is pointed at it: the request id, the reply id, and with ISO 15765-2
    /// extended addressing (BMW D-CAN) the address byte each way.
    struct Module: Equatable {
        let tx: String
        let rx: String
        /// Extended address of the module, two hex digits (ATCEA). Nil for normal addressing.
        let ext: String?
        /// The address byte that starts each of the module's frames.
        let extRx: UInt8?

        init(tx: String, rx: String, ext: String?, extRx: UInt8?) {
            self.tx = tx.uppercased()
            self.rx = rx.uppercased()
            self.ext = ext?.uppercased()
            self.extRx = extRx
        }

        /// From "713" / "77D", or "6F1:12" / "612:F1". The caller has checked both with `idFits`.
        init(request: String, reply: String) {
            let txParts = request.split(separator: ":").map(String.init)
            let rxParts = reply.split(separator: ":").map(String.init)
            self.init(tx: txParts.first ?? "", rx: rxParts.first ?? "",
                      ext: txParts.count > 1 ? txParts[1] : nil,
                      extRx: rxParts.count > 1 ? UInt8(rxParts[1], radix: 16) : nil)
        }

        var addressing: Addressing { .module(tx: tx, rx: rx, ext: ext) }
    }

    /// Points the adapter at one module. Caller holds the queue. Every setting must be answered with OK;
    /// `addressing` names the module only after the last one was, and is unknown from the first.
    private func setTarget(_ module: Module, timeout: TimeInterval) async throws {
        addressing = .unknown
        try await setHeader(module.tx)
        if let ext = module.ext {
            guard ext.count == 2, Self.isHexASCII(ext) else {
                throw TransportError.failed("'\(ext)' is not an extended address byte")
            }
            if !(try await at("ATCEA\(ext)")).contains("OK") {
                throw TransportError.failed("the adapter does not support CAN extended addressing (ATCEA), needed for BMW D-CAN")
            }
        }
        guard Self.idFits(module.rx, headerLen: module.rx.count == 8 ? 8 : 3), !module.rx.contains(":") else {
            throw TransportError.failed("'\(module.rx)' is not a CAN id and will not be sent to the adapter")
        }
        try await atOK("ATCRA\(module.rx)")
        try await setWait(AdapterProfile.stHex(timeout))
        // With extended addressing the flow control frame carries the module's address byte first as well.
        for command in ["ATFCSH\(module.tx)", "ATFCSD\(module.ext ?? "")300000", "ATFCSM1"] {
            if !(try await at(command)).contains("OK") {
                throw TransportError.failed("the adapter does not support \(command.prefix(6))")
            }
        }
        if !needsSetup { addressing = module.addressing }
    }

    /// One request inside a scan or a confirmed write. Silence and an undecodable answer are "nothing here"
    /// (empty). A read that outlives the adapter's own timeout also counts as silence: `transmit` has
    /// stopped the adapter and brought it back to its prompt by then; only a link that will not come back
    /// throws. `grant` is `.read` unless the caller holds the user's confirmation; either way `transmit`
    /// asks the policy, so this cannot send what was not permitted, and it sends only while the adapter is
    /// known to be pointed at `module`. What comes back is what answers this request, and nothing else.
    private func scanRead(_ payload: [UInt8], module: Module, timeout: TimeInterval,
                          grant: Grant = .read) async throws -> [EcuResponse] {
        // What the adapter will really wait (its default, if it does not take ATST), plus the link.
        let patience = profile.readTimeout(st: AdapterProfile.stHex(timeout))
        do {
            if grant == .read {
                return try await askRead(payload, timeout: patience, on: module.addressing, extRx: module.extRx).messages
            }
            let text = try await transmit(payload, grant: grant, timeout: patience, on: module.addressing, extRx: module.extRx)
            return parse(text, request: payload, extRx: module.extRx).messages
        } catch TransportError.timeout {
            return []
        }
    }

    // MARK: - Brand modules (data package)

    static let brandSilenceLimit = 3
    /// How long the extended-session rows of one ECU may go on before the speed is asked again.
    static let brandSpeedRecheck: TimeInterval = 3.0

    /// What one ECU of a brand module answered: parameter key → the ECU's answer (nil = silent).
    struct BrandAnswers: Equatable {
        var answers: [String: [UInt8]?] = [:]
        /// The ECU refused `10 03`, so its extended-session rows were not asked.
        var sessionRefused = false
        /// The vehicle was moving, or did not give its speed: the extended session was not opened, or was
        /// closed early. The extended rows without an entry in `answers` were not asked for this reason.
        var sessionBlocked: Stationary.Verdict?
    }

    /// Reads the rows of one ECU of a brand module. Read-only by construction: every request must pass
    /// `BrandRead.isPermitted` (services 01, 21, 22, 1A) before anything is sent, and `transmit` asks the
    /// policy again with no grant.
    ///
    /// The rows that need the extended diagnostic session are asked inside `10 03` … `10 01`, and only when
    /// the policy lets a read session go without approval. A session change is still a change of state in
    /// a control unit, so it is sent only to a vehicle that says — to a `01 0D` asked immediately before —
    /// that it is standing still; an unknown speed counts as moving. While the rows are read the speed is
    /// asked again every `recheckEvery` seconds, and the session is closed at once if the answer changes.
    func readBrand(_ plan: BrandRead.ECUPlan, timeout: TimeInterval = 1.0,
                   recheckEvery: TimeInterval = Elm327Adapter.brandSpeedRecheck) async throws -> BrandAnswers {
        for step in plan.steps + plan.extendedSteps {
            guard BrandRead.isPermitted(step.request) else {
                throw TransportError.failed(
                    "brand module request \(Bytes.hex(step.request)) is not one of the read services and will not be sent")
            }
        }
        guard fits(plan.tx), fits(plan.rx), !plan.tx.contains(":"), !plan.rx.contains(":") else {
            throw TransportError.failed("module id \(plan.tx) does not fit this connection")
        }
        let extended = WritePolicy.isAllowedWithoutApproval(BrandRead.extendedSession) ? plan.extendedSteps : []
        let module = Module(tx: plan.tx, rx: plan.rx, ext: nil, extRx: nil)
        await acquire()
        defer { release() }
        var out = BrandAnswers()
        func ask(_ payload: [UInt8]) async throws -> [UInt8]? {
            CodingWrite.decisive(try await scanRead(payload, module: module, timeout: timeout), from: module.rx)
        }
        do {
            // An ECU that is not fitted answers nothing; three silences in a row from the start and the
            // rest of its rows are not asked (each would cost a full timeout).
            var heard = false
            if !plan.steps.isEmpty { try await setTarget(module, timeout: timeout) }
            for (n, step) in plan.steps.enumerated() {
                if Task.isCancelled || (!heard && n >= Self.brandSilenceLimit) { break }
                let answer = try await ask(step.request)
                if answer != nil { heard = true }
                out.answers[step.parameter] = answer
            }
            if !extended.isEmpty, !Task.isCancelled, heard || plan.steps.isEmpty {
                // The speed is asked on the broadcast address, so the adapter is pointed back first.
                try await restoreScanState(extended: false)
                var verdict = await speedNow()
                if verdict.allowsWrites {
                    try await setTarget(module, timeout: timeout)
                    if try await ask(BrandRead.extendedSession)?.first == 0x50 {
                        var checked = Date()
                        for step in extended {
                            if Task.isCancelled { break }
                            if Date().timeIntervalSince(checked) >= recheckEvery {
                                try await restoreScanState(extended: false)
                                verdict = await speedNow()
                                try await setTarget(module, timeout: timeout)
                                checked = Date()
                                if !verdict.allowsWrites { break }
                            }
                            out.answers[step.parameter] = try await ask(step.request)
                        }
                    } else {
                        out.sessionRefused = true
                    }
                    // Back to the default session whatever happened; a session left open times out by itself
                    // (S3, five seconds) but is not left to.
                    _ = try? await ask(BrandRead.defaultSession)
                }
                if !verdict.allowsWrites { out.sessionBlocked = verdict }
            }
            try await restoreScanState(extended: false)
            return out
        } catch {
            // The ECU may be in the extended session: close it if the adapter still points at it.
            if addressing == module.addressing { _ = try? await ask(BrandRead.defaultSession) }
            try? await restoreScanState(extended: false)
            throw error
        }
    }

    /// Brings the adapter back to a known prompt after it was late or printed something nobody asked for.
    ///
    /// Not with a bare carriage return: to an ELM327 that is idle, a lone CR means "repeat the last
    /// command", and the last command may have been a write. A harmless adapter command is sent instead
    /// (`ATRV`, the supply voltage). If the adapter was busy, the first character stops it and what is
    /// left of the command earns a `?`; so the exchange is repeated until an answer comes back that is an
    /// answer to it. Throws when the adapter does not come back, which means the link itself is gone.
    /// Bytes read without a prompt, as one traffic line ("" when there is nothing but whitespace).
    static func unpromptedText(_ text: String) -> String {
        text.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\u{0}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func resync() async throws {
        log.log(.info, "adapter out of step; bringing it back to its prompt")
        for attempt in 0..<4 {
            if attempt > 0 { try await Task.sleep(nanoseconds: 150_000_000) }
            let dropped = Bytes.asciiString(stream.discardBuffered())
            // What came without a prompt is still traffic: before this it was thrown away unlogged, and
            // a 30 s "response pending" wait on a BMW DME left a hole in the recorded session (2026-12-20).
            let shown = Self.unpromptedText(dropped)
            if !shown.isEmpty { log.log(.rx, shown) }
            if let sign = resetSign(in: dropped) { noteRestart(sign) }
            let text: String
            do {
                text = try await rawCommand("ATRV", timeout: max(3.0, profile.timeouts.command))
            } catch TransportError.timeout {
                continue
            }
            if let sign = resetSign(in: text) { noteRestart(sign) }
            let lines = ElmReply.lines(text).map(ElmReply.normalized)
            let stopped = lines.contains { $0.contains("STOPPED") }
            if !stopped, Elm327.parseVoltage(text) != nil || (!voltageAnswers && attempt > 0) {
                outOfStep = false
                return
            }
        }
        throw TransportError.failed("the adapter stopped answering in step; the link has to be opened again")
    }

    /// Undoes everything a scan changed, verifying the one setting that silently breaks all later OBD
    /// requests if it stays on (extended addressing). Caller holds the queue.
    private func restoreScanState(extended: Bool) async throws {
        var ceaOff = !extended  // never switched on: nothing to undo (and an older ELM would answer "?")
        for _ in 0..<2 where !ceaOff {
            ceaOff = (try? await at("ATCEA"))?.contains("OK") ?? false
            if !ceaOff { try? await resync() }
        }
        // The ELM default again (≈200 ms, adaptive timing on), which the live poll was tuned against.
        await longTimeout(false)
        if profile.setTimeout, baseST != AdapterProfile.defaultST {
            if (try? await at("ATST\(AdapterProfile.defaultST)"))?.contains("OK") ?? false { baseST = AdapterProfile.defaultST }
        }
        await restoreBroadcast()
        if !ceaOff {
            addressing = .unknown
            throw TransportError.failed("the adapter did not switch CAN extended addressing off")
        }
    }
}
