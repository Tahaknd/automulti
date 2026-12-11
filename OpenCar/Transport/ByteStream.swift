/// The byte-level link to an adapter. Everything above this is transport-agnostic, so the ELM327 command
/// layer is identical over Bluetooth LE and over Wi-Fi TCP.
/// Port of opencar/src/transports/base.ts.
import Foundation

/// The ELM327 ends every reply with this prompt character.
let elmPrompt: UInt8 = 0x3e  // '>'

enum TransportError: LocalizedError {
    case notOpen(String)
    case timeout(String)
    case failed(String)
    /// The link itself is gone (disconnected, closed, or given up): nothing more will come over it.
    case linkLost(String)

    var errorDescription: String? {
        switch self {
        case .notOpen(let m): return m
        case .timeout(let m): return m
        case .failed(let m): return m
        case .linkLost(let m): return m
        }
    }

    /// Whether the link is gone, as a kind, not as words in a message (AUD-53).
    var isLinkLost: Bool {
        switch self {
        case .linkLost, .notOpen: return true
        case .timeout, .failed: return false
        }
    }
}

protocol ByteStream: AnyObject {
    /// One line naming the link, shown in the UI and written into the traffic log.
    var streamDescription: String { get }
    /// Extra facts worth logging (chosen GATT characteristics, host and port, …).
    var details: [String: String] { get }

    func open() async throws
    func close() async
    func write(_ data: [UInt8]) async throws
    /// Reads until `terminator` arrives. Throws `TransportError.timeout` if it does not.
    func readUntil(_ terminator: UInt8, timeout: TimeInterval) async throws -> [UInt8]
    /// What has arrived and not been read yet, left in place. Used after a timeout to see whether the
    /// adapter is silent or in the middle of an answer.
    func buffered() -> [UInt8]
    /// Removes and returns what has arrived and not been read. Called before every command: anything
    /// still here was not asked for by the command about to be sent, and left in place it would be read
    /// as that command's answer, leaving every later answer one behind.
    func discardBuffered() -> [UInt8]
}

extension ByteStream {
    func buffered() -> [UInt8] { [] }
    func discardBuffered() -> [UInt8] { [] }
}

/// Accumulates bytes delivered by a callback-based transport (CoreBluetooth, Network.framework) and hands
/// them to async readers. Polling at `pollInterval` is deliberate: ELM327 traffic is a few frames per second,
/// so the simplicity is worth more here than shaving milliseconds off a wake-up.
final class ReadBuffer {
    private var data: [UInt8] = []
    private var failure: String?
    private let lock = NSLock()
    private let pollInterval: UInt64 = 10_000_000  // 10 ms

    /// More unread bytes than any answer has: an adapter left printing without a prompt (monitor mode, a
    /// clone gone wrong). The link is failed instead of the memory being filled.
    static let limit = 1 << 20

    func append(_ incoming: [UInt8]) {
        lock.lock()
        if data.count + incoming.count > Self.limit {
            data.removeAll()
            failure = "the adapter kept sending without ever finishing an answer; the link was given up"
        } else {
            data.append(contentsOf: incoming)
        }
        lock.unlock()
    }

    /// Marks the link as broken. Pending and future reads fail with this message.
    func fail(_ message: String) {
        lock.lock()
        failure = message
        lock.unlock()
    }

    func reset() {
        lock.lock()
        data.removeAll()
        failure = nil
        lock.unlock()
    }

    /// Everything buffered right now, left in the buffer.
    func peek() -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        return data
    }

    /// Everything buffered right now, without waiting. Used to drain adapter chatter before a command.
    func drain() -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        let out = data
        data.removeAll()
        return out
    }

    func readUntil(_ terminator: UInt8, timeout: TimeInterval) async throws -> [UInt8] {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            lock.lock()
            if let failure {
                lock.unlock()
                throw TransportError.linkLost(failure)
            }
            if let idx = data.firstIndex(of: terminator) {
                let out = Array(data[...idx])
                data.removeSubrange(...idx)
                lock.unlock()
                return out
            }
            let partial = data.count
            lock.unlock()

            if Date() >= deadline {
                throw TransportError.timeout(
                    partial == 0
                        ? "the adapter did not answer within \(String(format: "%.1f", timeout)) s"
                        : "the adapter sent \(partial) bytes but no prompt within \(String(format: "%.1f", timeout)) s")
            }
            try await Task.sleep(nanoseconds: pollInterval)
        }
    }
}
