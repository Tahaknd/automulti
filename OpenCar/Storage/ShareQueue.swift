/// Sessions waiting to be sent, kept as files so a session shared in a car park with no signal still goes
/// out the next time the app opens.
///
/// One payload per file in Application Support, beside a small record of when it was queued and when it may
/// next be tried. Application Support rather than Caches because iOS empties Caches when it likes, and
/// rather than Documents because none of this is the person's to see or export; excluded from backup,
/// because a queued upload restored onto a new phone months later would be sent under a different install.
///
/// Nothing is written here while sharing is off, and turning sharing off empties it. The contract is
/// explicit about both, and it is the difference between "off" and "off, but it is still on the disk".
///
/// The payload is stored before gzip so that a 413 can be answered by cutting it and trying again.
import Foundation

final class ShareQueue {
    struct Meta: Codable, Equatable {
        var enqueuedAt: Double
        var attempts: Int
        var nextAttemptAt: Double
    }

    let directory: URL
    private let lock = NSLock()

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.directory = base.appendingPathComponent("DataSharing/queue", isDirectory: true)
        }
    }

    // MARK: - Writing

    func enqueue(_ payload: SharePayload, now: Double = Date().timeIntervalSince1970) throws {
        lock.lock()
        defer { lock.unlock() }
        try prepareDirectory()
        let data = try ShareEncoding.encoder().encode(payload)
        try data.write(to: payloadURL(payload.sessionID), options: [.atomic])
        try writeMeta(Meta(enqueuedAt: now, attempts: 0, nextAttemptAt: now), for: payload.sessionID)
    }

    func replace(_ payload: SharePayload) throws {
        lock.lock()
        defer { lock.unlock() }
        let data = try ShareEncoding.encoder().encode(payload)
        try data.write(to: payloadURL(payload.sessionID), options: [.atomic])
    }

    func update(_ meta: Meta, for id: String) {
        lock.lock()
        defer { lock.unlock() }
        try? writeMeta(meta, for: id)
    }

    func remove(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: payloadURL(id))
        try? FileManager.default.removeItem(at: metaURL(id))
    }

    /// Everything, at once. Used when sharing is turned off and after the person deletes what was shared.
    func purge() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Reading

    /// Session ids in the queue, oldest first.
    func pending() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        let ids = names.filter { $0.hasSuffix(".json") && !$0.hasSuffix(".meta.json") }
            .map { String($0.dropLast(".json".count)) }
        let metas = ids.map { (id: $0, meta: readMeta($0)) }
        return metas.sorted { ($0.meta?.enqueuedAt ?? 0) < ($1.meta?.enqueuedAt ?? 0) }.map(\.id)
    }

    func load(_ id: String) -> (payload: SharePayload, meta: Meta)? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: payloadURL(id)),
              let payload = try? JSONDecoder().decode(SharePayload.self, from: data)
        else { return nil }
        let now = Date().timeIntervalSince1970
        return (payload, readMeta(id) ?? Meta(enqueuedAt: now, attempts: 0, nextAttemptAt: now))
    }

    // MARK: - Files

    private func prepareDirectory() throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: directory.path) else { return }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// A session id is a UUID the app generated, but it becomes a file name here, so anything that is not
    /// a UUID character is dropped rather than trusted.
    private func safe(_ id: String) -> String {
        String(id.filter { $0.isHexDigit || $0 == "-" })
    }

    private func payloadURL(_ id: String) -> URL { directory.appendingPathComponent("\(safe(id)).json") }
    private func metaURL(_ id: String) -> URL { directory.appendingPathComponent("\(safe(id)).meta.json") }

    private func writeMeta(_ meta: Meta, for id: String) throws {
        try JSONEncoder().encode(meta).write(to: metaURL(id), options: [.atomic])
    }

    private func readMeta(_ id: String) -> Meta? {
        (try? Data(contentsOf: metaURL(id))).flatMap { try? JSONDecoder().decode(Meta.self, from: $0) }
    }
}

/// What to do with a queued session after the server answered. Separate from the network code so the
/// rules can be read in one place and checked without a server.
enum ShareRetry {
    enum Decision: Equatable {
        /// Received, now or before. Remove it.
        case done
        /// The server will never take it. Remove it.
        case drop
        /// Too large: cut it and send again now.
        case shrink
        /// Try again no earlier than this.
        case retry(at: Double)
    }

    /// A queued session older than this is dropped rather than tried again.
    static let maxAge: Double = 7 * 24 * 3600
    static let firstDelay: Double = 60
    static let maxDelay: Double = 12 * 3600

    /// `status` is nil when no answer arrived at all (offline, timeout, TLS failure).
    static func decide(status: Int?, retryAfter: Double?, meta: Meta, now: Double) -> Decision {
        switch status {
        case .some(200), .some(201):
            return .done
        case .some(let s) where (200..<300).contains(s):
            return .done
        case .some(400):
            return .drop
        case .some(413):
            return .shrink
        case .none:
            // Nobody answered: no signal, or iOS suspended the app mid-send. There is no server to spare,
            // and tries come only from the app opening, returning to the front or ending a session, so
            // the next of those may try at once.
            if now - meta.enqueuedAt >= maxAge { return .drop }
            return .retry(at: now)
        default:
            // 429, 5xx, and anything the contract does not name. An unnamed status is far more
            // likely to be a server not deployed yet, or a proxy in the way, than a verdict on this session,
            // so it waits rather than being thrown away — the seven-day limit still bounds it.
            if now - meta.enqueuedAt >= maxAge { return .drop }
            let backoff = min(maxDelay, firstDelay * pow(2, Double(min(meta.attempts, 20))))
            let wait = max(backoff, retryAfter ?? 0)
            return .retry(at: now + wait)
        }
    }

    typealias Meta = ShareQueue.Meta
}
