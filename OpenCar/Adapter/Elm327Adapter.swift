/// ELM327/STN adapter over any byte stream (Bluetooth LE, Wi-Fi TCP).
///
/// Initialisation uses adapter-local AT commands, which do not reach the vehicle: ATZ, ATE0, ATL0, ATS0,
/// ATH1, ATSP0. The first OBD request (01 00) lets the adapter detect the bus protocol; ATDPN then reports
/// it. Only CAN protocols are accepted; on anything else we disconnect with an explanation rather than
/// guessing.
///
/// Port of opencar/src/adapters/elm327.ts. An `actor` because every command is a request/response pair on one
/// serial line: two overlapping commands would read each other's replies.
import Foundation

actor Elm327Adapter {
    /// Services this app is allowed to send. OBD-II read services only, plus nothing else — a write or an
    /// actuation would need the owner's explicit per-action approval through a logged path, which this
    /// release does not have, so the allowlist is the enforcement.
    /// 0x19 is ISO 14229 ReadDTCInformation: it returns fault memory and changes nothing. 0x22 is ISO 14229
    /// ReadDataByIdentifier, used by the manufacturer (VAG) module scan to read a module's part number,
    /// software, hardware and coding; it is a read and changes nothing. Both are enforced here so even the
    /// module scan cannot put a write service on the wire.
    static let readOnlyServices: Set<UInt8> = [0x01, 0x02, 0x03, 0x06, 0x07, 0x09, 0x0a, 0x19, 0x22]

    private let stream: ByteStream
    private let log: TrafficLog
    private var identity: [String: String] = [:]
    private(set) var headerLen = 3
    private(set) var connected = false
    /// Cheap clones overrun their own buffers if hammered; the desktop allows 10 requests/s.
    private let minInterval: TimeInterval = 0.1
    private var lastRequest = Date.distantPast

    init(stream: ByteStream, log: TrafficLog) {
        self.stream = stream
        self.log = log
        self.identity = ["transport": stream.streamDescription]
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
        return try await cmdRaw(command, timeout: timeout)
    }

    /// Caller already holds the queue. Used by sequences that must stay together, such as pointing the
    /// adapter at one ECU and putting it back afterwards.
    private func cmdRaw(_ command: String, timeout: TimeInterval = 2.0) async throws -> String {
        log.log(.tx, command)
        try await stream.write(Bytes.ascii(command + "\r"))
        let raw = try await stream.readUntil(elmPrompt, timeout: timeout)
        let text = Bytes.asciiString(raw)
        log.log(.rx, text.replacingOccurrences(of: "\r", with: " ").trimmingCharacters(in: .whitespacesAndNewlines))
        return text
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

    /// The first OBD request (01 00) lets the adapter detect the bus protocol; only CAN is accepted.
    func detectVehicle() async throws {
        connected = true
        do {
            do {
                _ = try await exchange([0x01, 0x00], search: true)
            } catch let e as ElmError {
                switch e {
                case .noData:
                    throw TransportError.failed(String(localized: "NO_VEHICLE"))
                case .adapter(let m) where m.contains("UNABLE TO CONNECT"):
                    throw TransportError.failed(String(localized: "NO_BUS"))
                case .adapter:
                    throw e
                }
            }
            let num = Elm327.parseProtocolNumber(try await cmd("ATDPN"))
            guard let num, let proto = Elm327.canProtocols[num] else {
                throw TransportError.failed(String(localized: "NOT_CAN"))
            }
            identity["protocol"] = proto.0
            headerLen = proto.1
            log.log(.info, "protocol: \(proto.0)")
        } catch {
            await disconnect()
            throw error
        }
    }

    func disconnect() async {
        connected = false
        await stream.close()
        log.log(.info, "link closed")
    }

    // MARK: - Exchange

    /// Sends one OBD request and returns every ECU's reassembled answer.
    func exchange(_ payload: [UInt8], search: Bool = false) async throws -> [EcuResponse] {
        guard let service = payload.first, Self.readOnlyServices.contains(service) else {
            throw TransportError.failed(
                "service 0x\(Bytes.hx(Int(payload.first ?? 0))) is not a read-only OBD service and will not be sent")
        }
        let wait = minInterval - Date().timeIntervalSince(lastRequest)
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        lastRequest = Date()

        let text = try await cmd(Bytes.hex(payload), timeout: search ? 10.0 : 3.0)
        return try Elm327.parseCanReply(Elm327.cleanLines(text), headerLen: headerLen)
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
                let text = try await cmd(Bytes.hex([0x01, 0x00]), timeout: 3.0)
                let replies = try Elm327.parseCanReply(Elm327.cleanLines(text), headerLen: headerLen)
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
        guard Self.idFits(request, headerLen: headerLen), Self.idFits(reply, headerLen: headerLen) else {
            throw TransportError.failed("targeted requests need ids of this bus's width (11- or 29-bit CAN)")
        }
        await acquire()
        defer { release() }
        // `defer` cannot await, so the restore is written out on both paths: leaving the adapter
        // filtered to one ECU would break every request after this one.
        do {
            try await setHeader(request)
            _ = try await cmdRaw("ATCRA\(reply)")
            for at in ["ATFCSH\(request)", "ATFCSD300000", "ATFCSM1"] {
                if !(try await cmdRaw(at)).contains("OK") {
                    throw TransportError.failed("the adapter does not support \(at.prefix(6))")
                }
            }
            let text = try await cmdRaw(Bytes.hex(payload), timeout: timeout)
            let responses = try Elm327.parseCanReply(Elm327.cleanLines(text), headerLen: headerLen)
            await restoreBroadcast()
            return responses
        } catch {
            await restoreBroadcast()
            throw error
        }
    }

    /// Restores broadcast addressing. Always called after a targeted request.
    private func restoreBroadcast() async {
        _ = try? await cmdRaw("ATFCSM0")
        if headerLen == 8 {
            _ = try? await cmdRaw("ATCP18")  // the 29-bit OBD functional header 18DB33F1
            _ = try? await cmdRaw("ATSHDB33F1")
        } else {
            _ = try? await cmdRaw("ATSH7DF")
        }
        _ = try? await cmdRaw("ATAR")
    }

    /// Sets the request header. A 29-bit id goes in two parts: its priority byte with ATCP, the other
    /// three bytes with ATSH (the ELM327 datasheet's 29-bit header). Caller holds the queue.
    private func setHeader(_ id: String) async throws {
        if id.count == 8 {
            _ = try await cmdRaw("ATCP\(id.prefix(2))")
            _ = try await cmdRaw("ATSH\(id.dropFirst(2))")
        } else {
            _ = try await cmdRaw("ATSH\(id)")
        }
    }

    /// An 11-bit id (3 hex digits, optionally ":xx" extended address) on an 11-bit bus, or a 29-bit id
    /// (8 hex digits) on a 29-bit bus.
    static func idFits(_ id: String, headerLen: Int) -> Bool {
        let base = id.split(separator: ":").first.map(String.init) ?? id
        guard Bytes.isHex(base) else { return false }
        return headerLen == 8 ? (base.count == 8 && !id.contains(":")) : base.count == 3
    }

    // MARK: - Clearing fault codes (writes: each one only after the user confirmed it on screen)

    /// SAE J1979 Mode 04 to every OBD ECU: clears the emission fault codes, freeze frames and readiness. Not a
    /// read, so it is not in `readOnlyServices`; `WritePolicy` allows it once the user confirmed it (no Pro mode
    /// needed, the same as the desktop). Returns each ECU's answer (`44` = cleared, `7F 04 22` = engine running).
    func clearEmissionCodes(confirmed: Bool) async throws -> [EcuResponse] {
        let payload: [UInt8] = [0x04]
        guard confirmed, WritePolicy.mayApprove(payload, pro: false) else {
            throw TransportError.failed("clearing fault codes needs the user's confirmation")
        }
        log.log(.info, "clearing OBD fault codes (Mode 04), confirmed by the user")
        await acquire()
        defer { release() }
        let wait = minInterval - Date().timeIntervalSince(lastRequest)
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        lastRequest = Date()
        let text = try await cmdRaw("04", timeout: 5.0)
        do {
            return try Elm327.parseCanReply(Elm327.cleanLines(text), headerLen: headerLen)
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
        guard Self.idFits(request, headerLen: headerLen), Self.idFits(reply, headerLen: headerLen) else {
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
            let replies = try await scanRead(clear, extRx: extRx, timeout: 1.0)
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
        guard Self.idFits(request, headerLen: headerLen), Self.idFits(reply, headerLen: headerLen) else {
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
        func ask(_ payload: [UInt8]) async throws -> [UInt8]? {
            CodingWrite.decisive(try await scanRead(payload, extRx: extRx, timeout: 1.5), from: rx)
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
                throw CodingWrite.Refusal.noBackup(CodingWrite.nrc(before).map { String(format: "NRC %02X", Int($0)) }
                                                   ?? "no answer")
            }
            let old = Array(b.dropFirst(3))
            if try CodingWrite.shouldWrite(current: old, expected: expectOld, new: value) {
                try await onBackup(old)
                let answer = try await ask(write)
                guard answer?.first == 0x6E else { throw CodingWrite.Refusal.writeRefused(CodingWrite.nrc(answer)) }
                let after = try await ask(read)
                let readback = after.flatMap { $0.count >= 3 && $0[0] == 0x62 ? Array($0.dropFirst(3)) : nil }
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
            guard let service = payload.first,
                  VAGScan.isReadOnly(payload), Self.readOnlyServices.contains(service) else {
                throw TransportError.failed(
                    "service 0x\(Bytes.hx(Int(payload.first ?? 0))) is not permitted by the module scan and will not be sent")
            }
        }
        guard Self.idFits(request, headerLen: headerLen), Self.idFits(reply, headerLen: headerLen) else {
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
        guard let service = probe.first, VAGScan.isReadOnly(probe), Self.readOnlyServices.contains(service) else {
            throw TransportError.failed("the sweep probe must be a read")
        }
        guard headerLen == 3 else { throw TransportError.failed("the BMW D-CAN sweep needs 11-bit CAN") }
        await acquire()
        defer { release() }
        var found: [UInt8: [EcuResponse]] = [:]
        do {
            _ = try await cmdRaw("ATSH\(txID)")
            _ = try await cmdRaw("ATST\(Self.elmTimeoutHex(timeout))")
            for at in ["ATFCSH\(txID)", "ATFCSM1"] {
                if !(try await cmdRaw(at)).contains("OK") {
                    throw TransportError.failed("the adapter does not support \(at.prefix(6))")
                }
            }
            for a in addresses {
                if Task.isCancelled { break }
                let ext = String(format: "%02X", a)
                if !(try await cmdRaw("ATCEA\(ext)")).contains("OK") {
                    throw TransportError.failed("the adapter does not support CAN extended addressing (ATCEA), needed for BMW D-CAN")
                }
                _ = try await cmdRaw("ATCRA6\(ext)")
                _ = try await cmdRaw("ATFCSD\(ext)300000")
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
        if let ext, !(try await cmdRaw("ATCEA\(ext)")).contains("OK") {
            throw TransportError.failed("the adapter does not support CAN extended addressing (ATCEA), needed for BMW D-CAN")
        }
        _ = try await cmdRaw("ATCRA\(rxID)")
        _ = try await cmdRaw("ATST\(Self.elmTimeoutHex(timeout))")
        // With extended addressing the flow control frame carries the module's address byte first as well.
        for at in ["ATFCSH\(txID)", "ATFCSD\(ext ?? "")300000", "ATFCSM1"] {
            if !(try await cmdRaw(at)).contains("OK") {
                throw TransportError.failed("the adapter does not support \(at.prefix(6))")
            }
        }
    }

    /// One read inside a scan. Silence and an undecodable answer are "nothing here" (empty). A read that
    /// outlives the adapter's own timeout is resynchronised — the adapter is stopped and its prompt awaited —
    /// and also counts as silence; only a link that will not come back throws.
    private func scanRead(_ payload: [UInt8], extRx: UInt8?, timeout: TimeInterval) async throws -> [EcuResponse] {
        let wait = minInterval - Date().timeIntervalSince(lastRequest)
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        lastRequest = Date()
        let text: String
        do {
            text = try await cmdRaw(Bytes.hex(payload), timeout: Self.readTimeout(forElm: timeout))
        } catch TransportError.timeout {
            try await resync()
            return []
        }
        do {
            return try Elm327.parseCanReply(Elm327.cleanLines(text), headerLen: headerLen, extRx: extRx)
        } catch is ElmError {
            return []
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
            ceaOff = (try? await cmdRaw("ATCEA"))?.contains("OK") ?? false
            if !ceaOff { try? await resync() }
        }
        _ = try? await cmdRaw("ATST32")  // the ELM default (≈200 ms), which the live poll was tuned against
        await restoreBroadcast()
        if !ceaOff { throw TransportError.failed("the adapter did not switch CAN extended addressing off") }
    }
}
