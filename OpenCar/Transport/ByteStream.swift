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
    /// Whether iOS keeps this link working while the app is not on screen (Bluetooth LE with the
    /// `bluetooth-central` background mode does; a TCP socket does not).
    var runsInBackground: Bool { get }

    /// When this link was lost by itself (not closed by the app); nil while it is up.
    var lostAt: Date? { get }

    func open() async throws
    /// `open`, for carrying a session on: waits up to `patience` seconds for the adapter to come back,
    /// where the system can do that waiting for a sleeping app (Bluetooth LE). Others just open.
    func open(patience: TimeInterval) async throws
    func close() async
    /// Ends a long wait for the adapter, so that the caller can decide again; the link can be opened anew.
    func stopWaiting()
    /// The session is over: whatever `close` left waiting for the adapter is given up, for good.
    func release() async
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
    var runsInBackground: Bool { false }
    var lostAt: Date? { nil }
    func open(patience: TimeInterval) async throws { try await open() }
    func stopWaiting() {}
    func release() async {}
    func buffered() -> [UInt8] { [] }
    func discardBuffered() -> [UInt8] { [] }
}

/// One wait at a time for a step that a callback finishes (a CoreBluetooth delegate call): power-on,
/// connect, service discovery, the acknowledgement of a write.
///
/// Each wait has its own number. A wait used to be known by its name alone, and the watchdog of a wait
/// that had already finished still ran once after it was cancelled: when the next wait of the same name had
/// begun by then — every write to the adapter is "Writing to the adapter" — the stale watchdog failed
/// *that* one with a timeout a few milliseconds after its bytes had gone out. The command was on the wire,
/// its answer was never read, and every later answer was taken for the command after it (the un-awaited
/// `ATAR` of the Audi session of 2026-12-11). A watchdog now ends only the wait it was started for, and a
/// cancelled watchdog does nothing at all.
final class PhaseGate {
    private let lock = NSLock()
    private var pending: CheckedContinuation<Void, Error>?
    private var phase: String?
    private var generation = 0
    private var watchdog: Task<Void, Never>?

    /// The name of the wait in progress, if any.
    var current: String? {
        lock.lock()
        defer { lock.unlock() }
        return phase
    }

    /// The number of the wait in progress (or of the last one). For tests.
    var currentGeneration: Int {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    /// Runs `start` and waits until `finish(phase, …)` is called, or `timeout` seconds have passed.
    func wait(_ phase: String, timeout: TimeInterval, _ start: @escaping () -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            let abandoned = pending
            generation += 1
            let mine = generation
            pending = cont
            self.phase = phase
            watchdog?.cancel()
            watchdog = Task { [weak self] in
                // Cancelled means the wait it guarded is over: nothing is left for it to do.
                guard (try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))) != nil else { return }
                self?.expire(phase, generation: mine, timeout: timeout)
            }
            lock.unlock()
            // Two waits at once do not happen (the adapter sends one command at a time); if they ever
            // did, the first is told so and not left hanging.
            abandoned?.resume(throwing: TransportError.failed("\(phase) began before the step before it had finished"))
            start()
        }
    }

    /// The callback for the wait named `phase` arrived. Ignored when no wait of that name is in progress.
    func finish(_ phase: String, _ result: Result<Void, Error>) {
        lock.lock()
        guard self.phase == phase, let cont = pending else { lock.unlock(); return }
        pending = nil
        self.phase = nil
        watchdog?.cancel()
        watchdog = nil
        lock.unlock()
        cont.resume(with: result)
    }

    /// The watchdog of wait number `generation` ran out. Ends that wait and no other.
    func expire(_ phase: String, generation expired: Int, timeout: TimeInterval) {
        lock.lock()
        guard generation == expired, self.phase == phase, let cont = pending else { lock.unlock(); return }
        pending = nil
        self.phase = nil
        watchdog = nil
        lock.unlock()
        cont.resume(throwing: TransportError.timeout(
            "\(phase) did not finish within \(String(format: "%.0f", timeout)) s"))
    }
}

/// Accumulates bytes delivered by a callback-based transport (CoreBluetooth, Network.framework) and hands
/// them to async readers.
///
/// A reader is woken by the bytes themselves (`append`), not by a timer that looks every few milliseconds:
/// the answer is handed on in the same wake-up that delivered it, which matters when the app runs in the
/// background and is only awake because Bluetooth has data for it. The one timer left is the reader's own
/// deadline.
///
/// A read is not ended by the cancellation of the task that waits for it. A command that has been written
/// is answered, and an answer nobody read is taken for the next command's: the reader waits for the
/// terminator, the deadline or the end of the link, and whoever was cancelled finds out between commands.
final class ReadBuffer {
    private var data: [UInt8] = []
    private var failure: String?
    private let lock = NSLock()
    private var waiter: (id: Int, continuation: CheckedContinuation<Void, Never>)?
    private var waiterSeq = 0
    private let timers = DispatchQueue(label: "com.tahacaliskan.automulti.readbuffer")

    /// More unread bytes than any answer has: an adapter left printing without a prompt (monitor mode, a
    /// clone gone wrong). The link is failed instead of the memory being filled.
    static let limit = 1 << 20

    /// Takes the waiting reader, if any. Caller holds the lock and resumes it after unlocking.
    private func takeWaiter(only id: Int? = nil) -> CheckedContinuation<Void, Never>? {
        guard let w = waiter, id == nil || w.id == id else { return nil }
        waiter = nil
        return w.continuation
    }

    func append(_ incoming: [UInt8]) {
        lock.lock()
        if data.count + incoming.count > Self.limit {
            data.removeAll()
            failure = "the adapter kept sending without ever finishing an answer; the link was given up"
        } else {
            data.append(contentsOf: incoming)
        }
        let reader = takeWaiter()
        lock.unlock()
        reader?.resume()
    }

    /// Marks the link as broken. Pending and future reads fail with this message.
    func fail(_ message: String) {
        lock.lock()
        failure = message
        let reader = takeWaiter()
        lock.unlock()
        reader?.resume()
    }

    func reset() {
        lock.lock()
        data.removeAll()
        failure = nil
        let reader = takeWaiter()
        lock.unlock()
        reader?.resume()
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
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                lock.unlock()
                throw TransportError.timeout(
                    partial == 0
                        ? "the adapter did not answer within \(String(format: "%.1f", timeout)) s"
                        : "the adapter sent \(partial) bytes but no prompt within \(String(format: "%.1f", timeout)) s")
            }
            // Still holding the lock: nothing can arrive between the look above and the wait below.
            waiterSeq += 1
            let mine = waiterSeq
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                // One reader at a time (the adapter sends one command at a time); a second one would
                // take the place of the first, which is woken to look again and not left waiting.
                let displaced = waiter?.continuation
                waiter = (mine, continuation)
                lock.unlock()
                displaced?.resume()
                timers.asyncAfter(deadline: .now() + remaining) { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    let reader = self.takeWaiter(only: mine)
                    self.lock.unlock()
                    reader?.resume()
                }
            }
        }
    }
}
