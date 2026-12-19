/// Every line exchanged with the adapter, written to disk as it happens: the whole session, never cut.
///
/// The traffic log keeps a head and a tail in memory, and the session body carries at most 100 000 lines and a
/// 1.5 MiB capture, so a long drive lost its middle, and a session sent again from its report (or one iOS ended
/// before it finished) had no traffic at all. The owner wants every line on the server (2026-12-18), so each line
/// also goes to a file here, which is sent after the session in parts (`TrafficParts`, `docs/data-sharing.md`
/// "Paylaşım v4"). Written through a buffer on its own queue: the poll loop never waits for the disk.
import Foundation

final class TrafficSpool: @unchecked Sendable {
    /// `Application Support/DataSharing/traffic`, kept out of backups.
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("DataSharing/traffic", isDirectory: true)
    }

    private let queue = DispatchQueue(label: "traffic.spool")
    private let directory: URL
    private var handle: FileHandle?
    private var buffer = Data()
    private var pendingLines = 0
    private(set) var name: String
    private static let flushEvery = 256

    /// Opens (or creates) `<name>.jsonl`. Nil when the file cannot be created: the session goes on without it.
    init?(name: String, directory: URL = TrafficSpool.directory) {
        self.name = Self.safe(name)
        self.directory = directory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var dir = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
            let url = directory.appendingPathComponent("\(self.name).jsonl")
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            handle = try FileHandle(forWritingTo: url)
            handle?.seekToEndOfFile()
        } catch {
            return nil
        }
    }

    deinit { try? handle?.close() }

    /// One line, as `{"ts":…,"dir":…,"text":…}`.
    func append(at: Date, dir: String, text: String) {
        let line = "{\"ts\":\(CapturePack.jsonString(SharePayload.iso(at))),\"dir\":\(CapturePack.jsonString(dir)),"
            + "\"text\":\(CapturePack.jsonString(text))}\n"
        queue.async {
            self.buffer.append(Data(line.utf8))
            self.pendingLines += 1
            if self.pendingLines >= Self.flushEvery { self.write() }
        }
    }

    /// Writes what is buffered. Called at each checkpoint and at the end, so a killed app loses at most the last
    /// few hundred lines since the previous one.
    func sync() { queue.sync { write(); try? handle?.synchronize() } }

    /// The stored session's id became known: the file takes its name, so the report and a later send find it.
    /// The open handle follows the file.
    func rename(to id: String) {
        queue.sync {
            write()
            let target = Self.safe(id)
            guard target != name else { return }
            let from = directory.appendingPathComponent("\(name).jsonl")
            let to = directory.appendingPathComponent("\(target).jsonl")
            if FileManager.default.fileExists(atPath: to.path) {
                // The same session resumed on a new link: its earlier lines come first.
                try? handle?.close()
                handle = nil
                if let more = try? Data(contentsOf: from), let h = try? FileHandle(forWritingTo: to) {
                    h.seekToEndOfFile()
                    h.write(more)
                    handle = h
                }
                try? FileManager.default.removeItem(at: from)
            } else {
                try? FileManager.default.moveItem(at: from, to: to)
            }
            name = target
        }
    }

    func close() {
        queue.sync {
            write()
            try? handle?.close()
            handle = nil
        }
    }

    private func write() {
        guard !buffer.isEmpty else { return }
        handle?.write(buffer)
        buffer.removeAll(keepingCapacity: true)
        pendingLines = 0
    }

    // MARK: - Files

    static func url(for id: String, directory: URL = TrafficSpool.directory) -> URL {
        directory.appendingPathComponent("\(safe(id)).jsonl")
    }

    static func exists(_ id: String, directory: URL = TrafficSpool.directory) -> Bool {
        FileManager.default.fileExists(atPath: url(for: id, directory: directory).path)
    }

    static func remove(_ id: String, directory: URL = TrafficSpool.directory) {
        try? FileManager.default.removeItem(at: url(for: id, directory: directory))
    }

    /// Files older than `age` (by last change): what was never sent is not kept for ever. `keep`: the open one.
    static func purge(olderThan age: TimeInterval, keep: String?, directory: URL = TrafficSpool.directory,
                      now: Date = Date()) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for n in names where n.hasSuffix(".jsonl") {
            if let keep, n == "\(safe(keep)).jsonl" { continue }
            let url = directory.appendingPathComponent(n)
            let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(changed) > age { try? FileManager.default.removeItem(at: url) }
        }
    }

    static func safe(_ id: String) -> String {
        String(id.lowercased().map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }.prefix(80))
    }

    /// Reads a spool file line by line, `count` lines at a time, without loading the whole file.
    static func chunks(of url: URL, count: Int, _ body: ([SharePayload.TrafficLine]) throws -> Void) throws {
        guard let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        let decoder = JSONDecoder()
        var carry = Data()
        var lines: [SharePayload.TrafficLine] = []
        func take(_ raw: Data) {
            guard !raw.isEmpty, let l = try? decoder.decode(SharePayload.TrafficLine.self, from: raw) else { return }
            lines.append(l)
        }
        while true {
            let data = h.readData(ofLength: 1 << 20)
            if data.isEmpty { break }
            carry.append(data)
            while let nl = carry.firstIndex(of: 0x0A) {
                take(carry[carry.startIndex..<nl])
                carry.removeSubrange(carry.startIndex...nl)
                if lines.count >= count {
                    try body(lines)
                    lines.removeAll(keepingCapacity: true)
                }
            }
        }
        take(carry)
        if !lines.isEmpty { try body(lines) }
    }
}

/// The full traffic of sessions waiting to go, already scrubbed and cut into gzip parts:
/// `DataSharing/parts/<session>/<n>.jsonl.gz` and `meta.json`. Sent after the session itself
/// (`PUT /v1/sessions/{id}/traffic/{n}`); a part is removed once the server has it.
final class TrafficParts: @unchecked Sendable {
    static let shared = TrafficParts()

    struct Meta: Codable, Equatable {
        var of: Int
        /// The spool file the parts were cut from, removed once every part is sent.
        var spool: String?
        /// Sent as `X-Vin` so the server can mask it; never stored there.
        var vin: String?
        var createdAt: Double
    }

    /// About 40 000 lines a part: well inside the server's 6 MiB gzip / 24 MiB text.
    static let linesPerPart = 40_000
    static let maxAge: TimeInterval = 7 * 24 * 3600

    let directory: URL
    private let lock = NSLock()

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.directory = base.appendingPathComponent("DataSharing/parts", isDirectory: true)
        }
    }

    /// Cuts the spool file of `id` into parts, each line passed through `scrub`. Returns the number of parts
    /// (0 when there is no file or no line). Whatever was stored for this id before is replaced.
    @discardableResult
    func store(_ id: String, spool spoolName: String, vin: String?, spoolDirectory: URL = TrafficSpool.directory,
               linesPerPart: Int = TrafficParts.linesPerPart,
               scrub: ([SharePayload.TrafficLine]) -> [SharePayload.TrafficLine],
               now: Double = Date().timeIntervalSince1970) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        let dir = folder(id)
        try? FileManager.default.removeItem(at: dir)
        let spool = TrafficSpool.url(for: spoolName, directory: spoolDirectory)
        guard FileManager.default.fileExists(atPath: spool.path) else { return 0 }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var base = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? base.setResourceValues(values)
        var n = 0
        try TrafficSpool.chunks(of: spool, count: linesPerPart) { lines in
            let body = scrub(lines).map { l in
                "{\"ts\":\(CapturePack.jsonString(l.ts)),\"dir\":\(CapturePack.jsonString(l.dir)),\"text\":\(CapturePack.jsonString(l.text))}"
            }.joined(separator: "\n") + "\n"
            guard let gz = Gzip.compress(Data(body.utf8)) else { throw CocoaError(.fileWriteUnknown) }
            try gz.write(to: dir.appendingPathComponent(String(format: "%05d.jsonl.gz", n)), options: .atomic)
            n += 1
        }
        if n == 0 {
            try? FileManager.default.removeItem(at: dir)
            return 0
        }
        try JSONEncoder().encode(Meta(of: n, spool: spoolName, vin: vin, createdAt: now)).write(to: dir.appendingPathComponent("meta.json"))
        return n
    }

    /// Sessions with parts still to send, oldest first.
    func sessions() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.filter { !$0.hasPrefix(".") }.sorted { a, b in
            (meta(a)?.createdAt ?? 0) < (meta(b)?.createdAt ?? 0)
        }
    }

    func meta(_ id: String) -> Meta? {
        guard let data = try? Data(contentsOf: folder(id).appendingPathComponent("meta.json")) else { return nil }
        return try? JSONDecoder().decode(Meta.self, from: data)
    }

    /// The parts of `id` not yet accepted, by number.
    func waiting(_ id: String) -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder(id).path) else { return [] }
        return names.compactMap { $0.hasSuffix(".jsonl.gz") ? Int($0.prefix(5)) : nil }.sorted()
    }

    func part(_ id: String, _ n: Int) -> Data? {
        try? Data(contentsOf: folder(id).appendingPathComponent(String(format: "%05d.jsonl.gz", n)))
    }

    func done(_ id: String, _ n: Int) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: folder(id).appendingPathComponent(String(format: "%05d.jsonl.gz", n)))
    }

    func remove(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: folder(id))
    }

    func purge() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: directory)
    }

    private func folder(_ id: String) -> URL { directory.appendingPathComponent(TrafficSpool.safe(id), isDirectory: true) }
}
