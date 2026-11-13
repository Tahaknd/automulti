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
    static let readOnlyServices: Set<UInt8> = [0x01, 0x02, 0x03, 0x06, 0x07, 0x09, 0x0a]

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

    /// Convenience: the first ECU answer, or nil when nobody answered.
    func exchangeFirst(_ payload: [UInt8]) async throws -> EcuResponse? {
        try await exchange(payload).first
    }
}
