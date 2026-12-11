/// TCP transport for Wi-Fi ELM327 adapters, on Network.framework.
///
/// It also serves development: the desktop engine's `--fake-elm` emulator listens on a TCP port, so the whole
/// chain above this file can be exercised from the simulator without a car. Same code path as a real Wi-Fi
/// adapter, which is the point — nothing is mocked above the socket.
import Foundation
import Network

final class TCPStream: ByteStream {
    private let host: String
    private let port: UInt16
    private let buffer = ReadBuffer()
    private let queue = DispatchQueue(label: "com.tahacaliskan.automulti.tcp")
    private var connection: NWConnection?

    init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    var streamDescription: String { "Wi-Fi TCP \(host):\(port)" }
    var details: [String: String] { ["host": host, "port": String(port)] }

    func open() async throws {
        buffer.reset()
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw TransportError.failed("invalid port \(port)")
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        connection = conn

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var settled = false
            let settle: (Result<Void, Error>) -> Void = { result in
                guard !settled else { return }
                settled = true
                cont.resume(with: result)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    settle(.success(()))
                case .failed(let err):
                    self.buffer.fail("the connection failed: \(err.localizedDescription)")
                    settle(.failure(TransportError.failed(
                        "could not reach \(self.host):\(self.port) — \(err.localizedDescription). "
                            + "Is the phone joined to the adapter's Wi-Fi network?")))
                case .cancelled:
                    self.buffer.fail("the connection was closed")
                    settle(.failure(TransportError.failed("the connection was closed")))
                case .waiting(let err):
                    // iOS reports "waiting" when the route is missing; treat a long wait as a failure upstream.
                    self.buffer.fail("waiting for the network: \(err.localizedDescription)")
                default:
                    break
                }
            }
            conn.start(queue: queue)
            // Watchdog: NWConnection can sit in .waiting indefinitely.
            queue.asyncAfter(deadline: .now() + 10) {
                settle(.failure(TransportError.timeout(
                    "no answer from \(self.host):\(self.port) within 10 s")))
            }
        }
        receiveLoop(conn)
    }

    private func receiveLoop(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.buffer.append([UInt8](data)) }
            if let error {
                self.buffer.fail("the link dropped: \(error.localizedDescription)")
                return
            }
            if isComplete {
                self.buffer.fail("the adapter closed the connection")
                return
            }
            self.receiveLoop(conn)
        }
    }

    func close() async {
        connection?.cancel()
        connection = nil
        buffer.fail("the link was closed")
    }

    func write(_ data: [UInt8]) async throws {
        guard let conn = connection, conn.state == .ready else {
            throw TransportError.notOpen("the connection is not open")
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: Data(data), completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: TransportError.failed("send failed: \(error.localizedDescription)"))
                } else {
                    cont.resume()
                }
            })
        }
    }

    func readUntil(_ terminator: UInt8, timeout: TimeInterval) async throws -> [UInt8] {
        try await buffer.readUntil(terminator, timeout: timeout)
    }

    func buffered() -> [UInt8] { buffer.peek() }

    func discardBuffered() -> [UInt8] { buffer.drain() }
}
