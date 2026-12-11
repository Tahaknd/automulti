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
    private(set) var protocolID: String?
    private(set) var connected = false
    /// The adapter said it restarted or went to sleep (`LV RESET`, `LP ALERT`, `ERR94`): its settings are
    /// gone and are sent again before the next request.
    private var needsSetup = false
    private let errors: [ElmErrorDef]
    private let protocols: [ElmProtocolDef]
    /// Cheap clones overrun their own buffers if hammered; the desktop allows 10 requests/s.
    private let minInterval: TimeInterval = 0.1
    private var lastRequest = Date.distantPast

    init(stream: ByteStream, log: TrafficLog) {
        self.stream = stream
        self.log = log
        self.identity = ["transport": stream.streamDescription]
        let table = DataPackage.bundled.elmErrors
        self.errors = table.isEmpty ? ElmReply.fallbackErrors : table
        self.protocols = DataPackage.bundled.elmProtocols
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

    private func cmd(_ command: String, timeout: TimeInterval = 2.0) async throws -> String {
        await acquire()
        defer { release() }
        return try await at(command, timeout: timeout)
    }

    /// An adapter-local command (`AT…`, or `ST…` on an STN chip). Caller already holds the queue. Refuses
    /// anything else, so a request to the vehicle cannot be sent from here by mistake: those go through
    /// `transmit`, which asks the policy.
    private func at(_ command: String, timeout: TimeInterval = 2.0) async throws -> String {
        let upper = command.uppercased()
        guard upper.hasPrefix("AT") || upper.hasPrefix("ST") else {
            throw TransportError.failed("'\(command)' is not an adapter command and will not be sent")
        }
        log.log(.tx, command)
        try await stream.write(Bytes.ascii(command + "\r"))
        let raw = try await stream.readUntil(elmPrompt, timeout: timeout)
        let text = Bytes.asciiString(raw)
        log.log(.rx, text.replacingOccurrences(of: "\r", with: " ").trimmingCharacters(in: .whitespacesAndNewlines))
        return text
    }

    /// The only way a request reaches the vehicle. Caller holds the queue.
    ///
    /// The policy is asked here and nowhere else on the way out: a read (or a read session) passes, anything
    /// else needs `grant` to carry the user's confirmation and, except Mode 04, Pro mode.
    ///
    /// The answer is read up to the prompt. When the adapter is still waiting because an ECU answered
    /// "response pending" (`7F xx 78`), the wait is extended — by P2* for each pending frame seen, a bounded
    /// number of times — and the request is never sent a second time.
    private func transmit(_ payload: [UInt8], grant: Grant, timeout: TimeInterval) async throws -> String {
        let approved: Bool, pro: Bool
        switch grant {
        case .read: (approved, pro) = (false, false)
        case .approved(let p): (approved, pro) = (true, p)
        }
        guard WritePolicy.permits(payload, pro: pro, approved: approved) else {
            throw TransportError.failed(
                "service 0x\(Bytes.hx(Int(payload.first ?? 0))) is not a read and was not approved; it will not be sent")
        }
        if needsSetup { await setUpAgain() }
        let wait = minInterval - Date().timeIntervalSince(lastRequest)
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        lastRequest = Date()

        let command = Bytes.hex(payload)
        log.log(.tx, command)
        try await stream.write(Bytes.ascii(command + "\r"))
        var granted = 0
        var patience = timeout
        while true {
            do {
                let text = Bytes.asciiString(try await stream.readUntil(elmPrompt, timeout: patience))
                log.log(.rx, text.replacingOccurrences(of: "\r", with: " ").trimmingCharacters(in: .whitespacesAndNewlines))
                return text
            } catch TransportError.timeout(let message) {
                // No prompt yet. If what has arrived so far shows another pending frame, the ECU is working
                // and the adapter is waiting for it: so do we. Otherwise it is a timeout like any other.
                let seen = ElmReply.pendingCount(Bytes.asciiString(stream.buffered()), settings: settings)
                let extra = seen > granted ? ResponsePending.extraWait(pendingSeen: seen) : 0
                guard extra > 0 else { throw TransportError.timeout(message) }
                granted = seen
                patience = extra
                log.log(.info, "\(command): response pending (\(seen)); waiting, not sending again")
            }
        }
    }

    /// Parses an answer with the framing of the detected protocol, and notes an adapter that restarted.
    private func parse(_ text: String, request: [UInt8], extRx: UInt8? = nil) -> ElmReply.Parsed {
        var framing = settings
        framing.extRx = extRx
        let parsed = ElmReply.parse(text, request: Bytes.hex(request), settings: framing, errors: errors)
        if let error = parsed.error, !error.isStatus {
            if error.action == "reinit" { needsSetup = true }
            log.log(.info, "adapter: \(error.key)")
        }
        return parsed
    }

    /// Sends the settings again after the adapter lost them. Caller holds the queue. Best effort: if the
    /// adapter is still not answering, the request that follows fails on its own and says so.
    private func setUpAgain() async {
        needsSetup = false
        log.log(.info, "the adapter restarted; sending its settings again")
        for c in ["ATE0", "ATL0", "ATS0", "ATH1"] { _ = try? await at(c) }
        if let protocolID { _ = try? await at("ATTP\(protocolID)") }
    }

    // MARK: - Connect

    func connect() async throws {
        try await openAdapter()
        try await detectVehicle()
    }

    /// Opens the transport and initialises the adapter. Adapter-local AT commands only; nothing reaches the car.
    func openAdapter() async throws {
        do {
            try await stream.open()
            for (k, v) in stream.details { identity[k] = v }
            identity["transport"] = stream.streamDescription
            log.log(.info, "link up: \(stream.streamDescription)")

            var banner: [String]
            do {
                // BT clones: link setup plus reset took 3.7 s on the reference hardware, so ATZ gets a long timeout.
                banner = Elm327.cleanLines(try await cmd("ATZ", timeout: 10.0))
            } catch {
                // The advice is translated; the underlying error stays as the system reported it.
                throw TransportError.failed(
                    String(localized: "ADAPTER_SILENT") + " (\(error.localizedDescription))")
            }
            identity["elm_version"] = banner.first(where: { $0.uppercased().contains("ELM") }) ?? banner.last ?? "unknown"

            for c in ["ATE0", "ATL0", "ATS0", "ATH1", "ATSP0"] {
                let reply = Elm327.cleanLines(try await cmd(c))
                if reply.last == "?" { throw TransportError.failed("the adapter rejected \(c)") }
            }
            let sti = Elm327.cleanLines(try await cmd("STI"))
            if let v = sti.last, v != "?" { identity["stn_version"] = v }
            if let v = Elm327.parseVoltage(try await cmd("ATRV")) {
                identity["voltage_v"] = String(format: "%.1f", v)
            }
        } catch {
            await disconnect()
            throw error
        }
    }

    /// Finds the protocol and the dialect (`ProtocolDetect`): the adapter's own search first, then every
    /// protocol by hand, and on a CAN bus that carries frames but no classic answer, the OBD-on-UDS probes.
    func detectVehicle() async throws {
        connected = true
        do {
            let link = ProtocolDetect.Link(
                at: { try await self.cmd($0) },
                ask: { payload, id, timeout in try await self.probe(payload, protocolID: id, timeout: timeout) })
            let found: ProtocolDetect.Result
            do {
                found = try await ProtocolDetect.run(link, protocols: protocols)
            } catch ProtocolDetect.Failure.nothingAnswered(let sawBus) {
                // A bus that carries frames with no OBD ECU on it, or no bus at all (ignition off).
                throw TransportError.failed(String(localized: sawBus ? "NO_VEHICLE" : "NO_BUS"))
            } catch ProtocolDetect.Failure.adapterReset(let fault) {
                throw TransportError.failed(fault.meaning)
            }
            protocolID = found.protocolID
            settings = ProtocolDetect.settings(found.protocolID, protocols: protocols)
            dialect = found.dialect
            // The CAN descriptions keep their old wording: screens and stored sessions match on it.
            let name = found.protocolID.first.flatMap { Elm327.canProtocols[$0]?.0 }
                ?? protocols.first { $0.id == found.protocolID }?.name
                ?? "ELM protocol \(found.protocolID)"
            identity["protocol"] = name
            identity["protocol_id"] = found.protocolID
            identity["protocol_search"] = found.automatic ? "automatic" : "manual sweep"
            identity["obd_dialect"] = found.dialect.rawValue
            log.log(.info, "protocol: \(name) (\(found.automatic ? "found by the adapter" : "found by trying each protocol")), "
                + (found.dialect == .obdOnUds ? "OBD on UDS" : "classic OBD"))
        } catch {
            await disconnect()
            throw error
        }
    }

    /// One read during detection, parsed with the framing of the protocol being tried. A read the adapter
    /// does not finish in time (a K-line initialisation can hang) is stopped and counts as no answer.
    private func probe(_ payload: [UInt8], protocolID id: String?, timeout: TimeInterval) async throws -> ElmReply.Parsed {
        await acquire()
        defer { release() }
        settings = ProtocolDetect.settings(id, protocols: protocols)
        let text: String
        do {
            text = try await transmit(payload, grant: .read, timeout: timeout)
        } catch TransportError.timeout {
            try await resync()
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
    /// classic shape, so the caller does not need to know. An ECU that answers "busy, repeat request"
    /// (`7F xx 21`) is asked once more; a read can be repeated, and this is the only place that does.
    func exchange(_ payload: [UInt8], search: Bool = false) async throws -> [EcuResponse] {
        guard let service = payload.first, Self.readOnlyServices.contains(service) else {
            throw TransportError.failed(
                "service 0x\(Bytes.hx(Int(payload.first ?? 0))) is not a read-only OBD service and will not be sent")
        }
        let wire = try onTheWire(payload)
        await acquire()
        defer { release() }
        var responses = try parse(try await transmit(wire, grant: .read, timeout: search ? 10.0 : 3.0), request: wire).responses()
        if !responses.isEmpty, responses.allSatisfy({ ResponsePending.step($0.payload) == .retry }) {
            try await Task.sleep(nanoseconds: 200_000_000)
            responses = try parse(try await transmit(wire, grant: .read, timeout: 3.0), request: wire).responses()
        }
        return try asAsked(responses, classic: payload, wire: wire)
    }

    /// The bytes that stand for a classic request on this vehicle.
    private func onTheWire(_ payload: [UInt8]) throws -> [UInt8] {
        guard dialect == .obdOnUds, let service = payload.first, service <= 0x0A else { return payload }
        guard let uds = ObdOnUds.request(payload) else {
            // Freeze frames, Mode 06: no mapping this app trusts. The same as an unsupported identifier.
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
            let replies = try await exchangeTargeted([0x01, 0x00], to: "7E0", from: "7E8", timeout: 4.0)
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
                          timeout: TimeInterval = 5.0) async throws -> [EcuResponse] {
        guard let service = payload.first, Self.readOnlyServices.contains(service) else {
            throw TransportError.failed("service 0x\(Bytes.hx(Int(payload.first ?? 0))) will not be sent")
        }
        guard fits(request), fits(reply) else {
            throw TransportError.failed("targeted requests need ids of this bus's width (11- or 29-bit CAN)")
        }
        let wire = try onTheWire(payload)
        await acquire()
        defer { release() }
        // `defer` cannot await, so the restore is written out on both paths: leaving the adapter
        // filtered to one ECU would break every request after this one.
        do {
            try await setHeader(request)
            _ = try await at("ATCRA\(reply)")
            for command in ["ATFCSH\(request)", "ATFCSD300000", "ATFCSM1"] {
                if !(try await at(command)).contains("OK") {
                    throw TransportError.failed("the adapter does not support \(command.prefix(6))")
                }
            }
            let text = try await transmit(wire, grant: .read, timeout: timeout)
            let responses = try asAsked(try parse(text, request: wire).responses(), classic: payload, wire: wire)
            await restoreBroadcast()
            return responses
        } catch {
            await restoreBroadcast()
            throw error
        }
    }

    /// Restores broadcast addressing. Always called after a targeted request.
    private func restoreBroadcast() async {
        _ = try? await at("ATFCSM0")
        if headerLen == 8 {
            _ = try? await at("ATCP18")  // the 29-bit OBD functional header 18DB33F1
            _ = try? await at("ATSHDB33F1")
        } else {
            _ = try? await at("ATSH7DF")
        }
        _ = try? await at("ATAR")
    }

    /// Sets the request header. A 29-bit id goes in two parts: its priority byte with ATCP, the other
    /// three bytes with ATSH (the ELM327 datasheet's 29-bit header). Caller holds the queue.
    private func setHeader(_ id: String) async throws {
        if id.count == 8 {
            _ = try await at("ATCP\(id.prefix(2))")
            _ = try await at("ATSH\(id.dropFirst(2))")
        } else {
            _ = try await at("ATSH\(id)")
        }
    }

    /// An 11-bit id (3 hex digits, optionally ":xx" extended address) on an 11-bit bus, or a 29-bit id
    /// (8 hex digits) on a 29-bit bus.
    static func idFits(_ id: String, headerLen: Int) -> Bool {
        let base = id.split(separator: ":").first.map(String.init) ?? id
        guard Bytes.isHex(base) else { return false }
        return headerLen == 8 ? (base.count == 8 && !id.contains(":")) : base.count == 3
    }

    /// The id fits this connection: a CAN vehicle, and the id is of the bus's width. On K-line and J1850
    /// there is no per-module addressing of this kind at all.
    private func fits(_ id: String) -> Bool { isCAN && Self.idFits(id, headerLen: headerLen) }

    // MARK: - Clearing fault codes (writes: each one only after the user confirmed it on screen)

    /// SAE J1979 Mode 04 to every OBD ECU: clears the emission fault codes, freeze frames and readiness. Not a
    /// read, so it is not in `readOnlyServices`; `WritePolicy` allows it once the user confirmed it (no Pro mode
    /// needed, the same as the desktop). Returns each ECU's answer (`44` = cleared, `7F 04 22` = engine running).
    func clearEmissionCodes(confirmed: Bool) async throws -> [EcuResponse] {
        let payload: [UInt8] = [0x04]
        guard confirmed else {
            throw TransportError.failed("clearing fault codes needs the user's confirmation")
        }
        guard dialect == .classic else {
            // The OBD-on-UDS clear is `14 FF FF 33`, a module write this path does not send.
            throw TransportError.failed("clearing fault codes is not available on an OBD-on-UDS vehicle")
        }
        log.log(.info, "clearing OBD fault codes (Mode 04), confirmed by the user")
        await acquire()
        defer { release() }
        // Not Pro: Mode 04 is the one request the policy lets through on the confirmation alone.
        let text = try await transmit(payload, grant: .approved(pro: false), timeout: 5.0)
        do {
            return try parse(text, request: payload).responses()
        } catch ElmError.noData {
            return []
        }
    }

    /// Clears one module's fault memory: extended session (10 03), then 14 FF FF FF, then the default session
    /// (10 01) again. A Pro-mode write (`WritePolicy`), sent only after the user confirmed it. Works on every
    /// addressing the scan finds: 11-bit, BMW D-CAN extended ("6F1:12" / "612:F1") and 29-bit. Returns the
    /// module's answer to the clear (`54` = cleared, `7F 14 xx` = refused), or nil when it stayed silent.
    func clearModuleFaults(request: String, reply: String, pro: Bool, confirmed: Bool) async throws -> [UInt8]? {
        let clear: [UInt8] = [0x14, 0xFF, 0xFF, 0xFF]
        guard confirmed, WritePolicy.mayApprove(clear, pro: pro) else {
            throw TransportError.failed("clearing a module's fault memory needs Pro mode and the user's confirmation")
        }
        guard fits(request), fits(reply) else {
            throw TransportError.failed("module id \(request) does not fit this CAN bus")
        }
        let txParts = request.split(separator: ":").map(String.init)
        let rxParts = reply.split(separator: ":").map(String.init)
        let ext = txParts.count > 1 ? txParts[1] : nil
        let extRx = rxParts.count > 1 ? UInt8(rxParts[1], radix: 16) : nil
        let rxID = rxParts[0]
        log.log(.info, "clearing the fault memory of \(request), confirmed by the user")
        await acquire()
        defer { release() }
        var answer: [UInt8]?
        var failure: Error?
        do {
            try await setTarget(txID: txParts[0], rxID: rxID, ext: ext, timeout: 1.0)
            _ = try await scanRead([0x10, 0x03], extRx: extRx, timeout: 1.0)
            let replies = try await scanRead(clear, extRx: extRx, timeout: 1.0, grant: .approved(pro: pro))
            // Skip "response pending" (7F 14 78): the decisive answer follows it.
            answer = replies.filter { $0.source.uppercased() == rxID.uppercased() }
                .map(\.payload).last { !($0.count >= 3 && $0[0] == 0x7F && $0[2] == 0x78) }
            _ = try? await scanRead([0x10, 0x01], extRx: extRx, timeout: 1.0)
        } catch {
            failure = error
        }
        try await restoreScanState(extended: ext != nil)
        if let failure { throw failure }
        return answer
    }

    /// Pro-mode write of one data identifier (`2E <did> <value>`: VW coding 0600, an adaptation channel, or any
    /// manufacturer DID), confirmed by the user. One exchange holding the adapter: extended session → the owner's
    /// login when a code is given (27 03 seed → key = seed + code → 27 04) → read the current value (the backup)
    /// → `onBackup` (the journal; if it throws, nothing is written) → write → read back → default session.
    /// Nothing is written when the backup cannot be read, the value changed since `expectOld` was read, or the
    /// length differs (`CodingWrite.shouldWrite`).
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
        let txParts = request.split(separator: ":").map(String.init)
        let rxParts = reply.split(separator: ":").map(String.init)
        let ext = txParts.count > 1 ? txParts[1] : nil
        let extRx = rxParts.count > 1 ? UInt8(rxParts[1], radix: 16) : nil
        let rx = rxParts[0]
        let read = UDSIdent.request(did)
        log.log(.info, String(format: "writing DID %04X of \(request), confirmed by the user", Int(did)))
        await acquire()
        defer { release() }
        // Every step of a confirmed write carries the grant; the policy still decides each request.
        func ask(_ payload: [UInt8]) async throws -> [UInt8]? {
            CodingWrite.decisive(try await scanRead(payload, extRx: extRx, timeout: 1.5, grant: .approved(pro: pro)), from: rx)
        }
        var result: CodingWrite.Result?
        var failure: Error?
        do {
            try await setTarget(txID: txParts[0], rxID: rx, ext: ext, timeout: 1.5)
            let session = try await ask([0x10, CodingWrite.securityLevel])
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
                let answer = try await ask(write)
                // An explicit refusal is a refusal. Anything else — the positive answer, silence, or a
                // module that was still answering "response pending" when the adapter stopped listening —
                // is settled by reading the value back, never by sending the write again.
                if let nrc = CodingWrite.nrc(answer) { throw CodingWrite.Refusal.writeRefused(nrc) }
                let after = try await ask(read)
                let readback = after.flatMap { $0.count >= 3 && $0[0] == 0x62 ? Array($0.dropFirst(3)) : nil }
                if answer?.first != 0x6E, readback != value {
                    throw CodingWrite.Refusal.outcomeUnknown(readback: readback)
                }
                result = CodingWrite.Result(unchanged: false, old: old, new: value, readback: readback)
            } else {
                result = CodingWrite.Result(unchanged: true, old: old, new: value, readback: old)
            }
        } catch {
            failure = error
        }
        _ = try? await scanRead([0x10, 0x01], extRx: extRx, timeout: 1.0)
        try await restoreScanState(extended: ext != nil)
        if let failure { throw failure }
        return result!
    }

    /// Convenience: the first ECU answer, or nil when nobody answered.
    func exchangeFirst(_ payload: [UInt8]) async throws -> EcuResponse? {
        try await exchange(payload).first
    }

    // MARK: - Manufacturer (VAG) module scan

    /// Reads a list of UDS identifiers from one module, read-only, over 11-bit CAN.
    ///
    /// Used by the manufacturer module scan. Every payload must be a permitted read service — the same
    /// `readOnlyServices` allowlist that guards every other path, plus the scan's own `VAGScan.isReadOnly`
    /// as a second gate — so a write service cannot leave here even if a caller asked for one. The whole
    /// exchange holds the command queue, because a poll landing between the header change and a read would
    /// be sent to this module and would leave the adapter filtered to it afterwards.
    ///
    /// Flow control is set per the scan contract: the request header (ATSH), the receive filter (ATCRA),
    /// and a flow-control frame (ATFCSH + ATFCSD 30 00 00 + ATFCSM1) sent back to the *request* ID so a
    /// multi-frame reply is not cut off after its first frame. ATST is lengthened because a quiet module can
    /// be slow to answer and a many-module scan should not give up on it too early. The returned array is
    /// parallel to `reads`: one reassembled set of ECU responses per request, empty where the module stayed
    /// silent (which is not an error — most addresses hold nothing).
    func scanModule(request: String, reply: String, reads: [[UInt8]],
                    timeout: TimeInterval = 2.0) async throws -> [[EcuResponse]] {
        for payload in reads {
            guard VAGScan.isReadOnly(payload) else {
                throw TransportError.failed(
                    "service 0x\(Bytes.hx(Int(payload.first ?? 0))) is not permitted by the module scan and will not be sent")
            }
        }
        guard fits(request), fits(reply) else {
            throw TransportError.failed("the module scan needs ids of this bus's width (11- or 29-bit CAN)")
        }
        // "6F1:12" / "612:F1": CAN id plus an extended address byte (ISO 15765-2, BMW D-CAN).
        let txParts = request.split(separator: ":").map(String.init)
        let rxParts = reply.split(separator: ":").map(String.init)
        let txID = txParts[0], rxID = rxParts[0]
        let ext = txParts.count > 1 ? txParts[1] : nil
        let extRx = rxParts.count > 1 ? UInt8(rxParts[1], radix: 16) : nil
        await acquire()
        defer { release() }
        // `defer` cannot await, so the restore is written on both paths: leaving the adapter filtered to
        // one module (or with extended addressing still on) would break every request after this one.
        do {
            try await setTarget(txID: txID, rxID: rxID, ext: ext, timeout: timeout)
            var out: [[EcuResponse]] = []
            out.reserveCapacity(reads.count)
            for payload in reads {
                out.append(try await scanRead(payload, extRx: extRx, timeout: timeout))
            }
            try await restoreScanState(extended: ext != nil)
            return out
        } catch {
            try? await restoreScanState(extended: ext != nil)
            throw error
        }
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
        guard isCAN, headerLen == 3 else { throw TransportError.failed("the BMW D-CAN sweep needs 11-bit CAN") }
        await acquire()
        defer { release() }
        var found: [UInt8: [EcuResponse]] = [:]
        do {
            _ = try await at("ATSH\(txID)")
            _ = try await at("ATST\(Self.elmTimeoutHex(timeout))")
            for command in ["ATFCSH\(txID)", "ATFCSM1"] {
                if !(try await at(command)).contains("OK") {
                    throw TransportError.failed("the adapter does not support \(command.prefix(6))")
                }
            }
            for a in addresses {
                if Task.isCancelled { break }
                let ext = String(format: "%02X", a)
                if !(try await at("ATCEA\(ext)")).contains("OK") {
                    throw TransportError.failed("the adapter does not support CAN extended addressing (ATCEA), needed for BMW D-CAN")
                }
                _ = try await at("ATCRA6\(ext)")
                _ = try await at("ATFCSD\(ext)300000")
                let replies = try await scanRead(probe, extRx: 0xF1, timeout: timeout)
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
    static func elmTimeoutHex(_ timeout: TimeInterval) -> String {
        String(format: "%02X", min(0xFF, max(0x19, Int((timeout * 250).rounded()))))
    }

    /// How long to wait on our side for an ELM that waits `timeout` itself: its own wait plus a margin for
    /// the link (BLE notifications) and a long multi-frame answer.
    static func readTimeout(forElm timeout: TimeInterval) -> TimeInterval {
        Double(Int(elmTimeoutHex(timeout), radix: 16) ?? 0x32) * 0.004 + 1.5
    }

    /// Points the adapter at one module. Caller holds the queue.
    private func setTarget(txID: String, rxID: String, ext: String?, timeout: TimeInterval) async throws {
        try await setHeader(txID)
        if let ext, !(try await at("ATCEA\(ext)")).contains("OK") {
            throw TransportError.failed("the adapter does not support CAN extended addressing (ATCEA), needed for BMW D-CAN")
        }
        _ = try await at("ATCRA\(rxID)")
        _ = try await at("ATST\(Self.elmTimeoutHex(timeout))")
        // With extended addressing the flow control frame carries the module's address byte first as well.
        for command in ["ATFCSH\(txID)", "ATFCSD\(ext ?? "")300000", "ATFCSM1"] {
            if !(try await at(command)).contains("OK") {
                throw TransportError.failed("the adapter does not support \(command.prefix(6))")
            }
        }
    }

    /// One request inside a scan or a confirmed write. Silence and an undecodable answer are "nothing here"
    /// (empty). A read that outlives the adapter's own timeout is resynchronised — the adapter is stopped
    /// and its prompt awaited — and also counts as silence; only a link that will not come back throws.
    /// `grant` is `.read` unless the caller holds the user's confirmation; either way `transmit` asks the
    /// policy, so this cannot send what was not permitted.
    private func scanRead(_ payload: [UInt8], extRx: UInt8?, timeout: TimeInterval,
                          grant: Grant = .read) async throws -> [EcuResponse] {
        let text: String
        do {
            text = try await transmit(payload, grant: grant, timeout: Self.readTimeout(forElm: timeout))
        } catch TransportError.timeout {
            try await resync()
            return []
        }
        return parse(text, request: payload, extRx: extRx).messages
    }

    // MARK: - Brand modules (data package)

    static let brandSilenceLimit = 3

    /// What one ECU of a brand module answered: parameter key → the ECU's answer (nil = silent).
    struct BrandAnswers: Equatable {
        var answers: [String: [UInt8]?] = [:]
        /// The ECU refused `10 03`, so its extended-session rows were not asked.
        var sessionRefused = false
    }

    /// Reads the rows of one ECU of a brand module. Read-only by construction: every request must pass
    /// `BrandRead.isPermitted` (services 01, 21, 22, 1A) before anything is sent, and `transmit` asks the
    /// policy again with no grant. The rows that need the extended diagnostic session are asked inside
    /// `10 03` … `10 01`, and only when the policy lets a read session go without approval.
    func readBrand(_ plan: BrandRead.ECUPlan, timeout: TimeInterval = 1.0) async throws -> BrandAnswers {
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
        await acquire()
        defer { release() }
        var out = BrandAnswers()
        func ask(_ payload: [UInt8]) async throws -> [UInt8]? {
            CodingWrite.decisive(try await scanRead(payload, extRx: nil, timeout: timeout), from: plan.rx)
        }
        do {
            try await setTarget(txID: plan.tx, rxID: plan.rx, ext: nil, timeout: timeout)
            // An ECU that is not fitted answers nothing; three silences in a row from the start and the
            // rest of its rows are not asked (each would cost a full timeout).
            var heard = false
            for (n, step) in plan.steps.enumerated() {
                if Task.isCancelled || (!heard && n >= Self.brandSilenceLimit) { break }
                let answer = try await ask(step.request)
                if answer != nil { heard = true }
                out.answers[step.parameter] = answer
            }
            if !extended.isEmpty, !Task.isCancelled, heard || plan.steps.isEmpty {
                if try await ask(BrandRead.extendedSession)?.first == 0x50 {
                    for step in extended {
                        if Task.isCancelled { break }
                        out.answers[step.parameter] = try await ask(step.request)
                    }
                } else {
                    out.sessionRefused = true
                }
                // Back to the default session whatever happened; a session left open times out by itself
                // (S3, five seconds) but is not left to.
                _ = try? await ask(BrandRead.defaultSession)
            }
            try await restoreScanState(extended: false)
            return out
        } catch {
            try? await restoreScanState(extended: false)
            throw error
        }
    }

    /// Brings a busy adapter back to its prompt: any character stops what it is doing, and it then prints
    /// STOPPED and '>'. Throws if the prompt never comes, which means the link itself is gone.
    private func resync() async throws {
        log.log(.info, "adapter late; stopping it and waiting for its prompt")
        try await stream.write(Bytes.ascii("\r"))
        _ = try await stream.readUntil(elmPrompt, timeout: 3.0)
    }

    /// Undoes everything a scan changed, verifying the one setting that silently breaks all later OBD
    /// requests if it stays on (extended addressing). Caller holds the queue.
    private func restoreScanState(extended: Bool) async throws {
        var ceaOff = !extended  // never switched on: nothing to undo (and an older ELM would answer "?")
        for _ in 0..<2 where !ceaOff {
            ceaOff = (try? await at("ATCEA"))?.contains("OK") ?? false
            if !ceaOff { try? await resync() }
        }
        _ = try? await at("ATST32")  // the ELM default (≈200 ms), which the live poll was tuned against
        await restoreBroadcast()
        if !ceaOff { throw TransportError.failed("the adapter did not switch CAN extended addressing off") }
    }
}
