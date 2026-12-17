import Foundation

/// What the car's own control units broadcast — wheel speeds, steering angle, pedals, gear, doors — heard by
/// listening on the OBD port, and read with the data package's CAN catalogues.
///
/// `can/<file>.json` (imported from opendbc's DBC files, MIT; see `can/NOTICE.md`) describes one bus layout. This is
/// the package's reference (`tools/can_signals.py`) in Swift; the desktop vendors the Python one, and both pass
/// `vectors/can_signals.json`, so the two apps read a car the same way.
///
/// Only cars whose powertrain CAN reaches the OBD port (no central gateway: roughly 2005–2015 Toyota, Honda,
/// Hyundai/Kia, Nissan, Subaru, Mazda, Ford, GM, VW PQ) carry these frames there; a gatewayed car gives
/// `noTraffic`, which is expected. Nothing is ever sent to the car: `Elm327Adapter.listen` uses adapter-local
/// commands only (`ATCAF0`, `ATCF`/`ATCM`, `ATMA`).
enum CANSignals {
    // MARK: - File

    struct Signal: Decodable, Equatable {
        let name: String
        let start: Int
        let size: Int
        let le: Bool
        let signed: Bool
        let factor: Double
        let offset: Double
        let unit: String?
        let values: [String: String]?
        let role: String?
    }

    struct Message: Decodable, Equatable {
        let id: String
        let extended: Bool
        let name: String
        let length: Int
        let signals: [Signal]
    }

    struct Catalogue: Decodable, Equatable {
        let file: String
        let title: String
        let brands: [String]
        let messages: [Message]
    }

    /// Every catalogue of `package`, by file name. Read once per package root.
    static func catalogues(_ package: DataPackage = .bundled) -> [String: Catalogue] {
        guard let root = package.root?.appendingPathComponent("can", isDirectory: true) else { return [:] }
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let hit = cache[root.path] { return hit }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        var out: [String: Catalogue] = [:]
        for name in names where name.hasSuffix(".json") {
            if let data = try? Data(contentsOf: root.appendingPathComponent(name)),
               let doc = try? JSONDecoder().decode(Catalogue.self, from: data) {
                out[doc.file] = doc
            }
        }
        cache[root.path] = out
        return out
    }

    private static var cache: [String: [String: Catalogue]] = [:]
    private static let cacheLock = NSLock()

    // MARK: - Decoding (opendbc's rule)

    /// Motorola bit order: byte 0 bit 7 … bit 0, byte 1 bit 7 … bit 0, … (opendbc's `be_bits`).
    private static let beBits: [Int] = (0..<64).flatMap { i in (0..<8).reversed().map { $0 + i * 8 } }

    /// (msb, lsb) bit positions of a signal.
    static func bitSpan(_ s: Signal) -> (msb: Int, lsb: Int) {
        if s.le { return (s.start + s.size - 1, s.start) }
        guard let idx = beBits.firstIndex(of: s.start), idx + s.size - 1 < beBits.count else { return (s.start, 64 * 8) }
        return (s.start, beBits[idx + s.size - 1])
    }

    static func rawValue(_ s: Signal, _ data: [UInt8]) -> UInt64? {
        let (msb, lsb) = bitSpan(s)
        guard max(msb, lsb) / 8 < data.count else { return nil }
        var ret: UInt64 = 0
        var bits = s.size
        var i = msb / 8
        while i >= 0 && i < data.count && bits > 0 {
            let lo = lsb / 8 == i ? lsb : i * 8
            let hi = msb / 8 == i ? msb : (i + 1) * 8 - 1
            let width = hi - lo + 1
            let part = (UInt64(data[i]) >> UInt64(lo - i * 8)) & ((UInt64(1) << UInt64(width)) - 1)
            ret |= part << UInt64(bits - width)
            bits -= width
            i = s.le ? i - 1 : i + 1
        }
        return ret
    }

    /// The raw value as a number and as the key of the value table: two's complement over `size` bits for a signed
    /// signal; an unsigned 64-bit value stays unsigned.
    static func raw(_ s: Signal, _ data: [UInt8]) -> (number: Double, key: String)? {
        guard let raw = rawValue(s, data) else { return nil }
        guard s.signed else { return (Double(raw), String(raw)) }
        var v = Int64(bitPattern: raw)
        if s.size < 64, raw & (UInt64(1) << UInt64(s.size - 1)) != 0 { v -= Int64(1) << Int64(s.size) }
        return (Double(v), String(v))
    }

    static func decode(_ s: Signal, _ data: [UInt8]) -> Double? {
        guard let r = raw(s, data) else { return nil }
        return r.number * s.factor + s.offset
    }

    struct Row: Equatable, Identifiable {
        let id: String  // frame id
        let message: String
        let signal: String
        let value: Double
        let unit: String?
        let text: String?
        var key: String { "\(id).\(signal)" }
    }

    /// Every signal of `doc` that `frames` (id → last data) holds, counters and checksums left out.
    static func decodeFrames(_ doc: Catalogue, _ frames: [String: [UInt8]]) -> [Row] {
        var byID: [String: [UInt8]] = [:]
        for (k, v) in frames { byID[k.uppercased()] = v }
        var out: [Row] = []
        for m in doc.messages {
            guard let data = byID[m.id.uppercased()] else { continue }
            for s in m.signals where s.role == nil {
                guard let r = raw(s, data) else { continue }
                let unit = (s.unit?.isEmpty ?? true) ? nil : s.unit
                let label = s.values?[r.key].flatMap { $0.isEmpty ? nil : $0 }
                out.append(Row(id: m.id, message: m.name, signal: s.name,
                               value: r.number * s.factor + s.offset, unit: unit, text: label))
            }
        }
        return out
    }

    // MARK: - Matching

    static let minHits = 3
    static let minShare = 0.25
    static let maxCandidates = 5

    struct Observed: Equatable {
        let id: String
        let dlc: Int?
    }

    struct Candidate: Equatable {
        let file: String
        let hits: Int
        let brand: Bool
    }

    enum Status: String { case matched, none, noTraffic = "no_traffic" }

    struct Match: Equatable {
        let status: Status
        let best: String?
        let candidates: [Candidate]
        let observed: Int
    }

    static func match(_ docs: [String: Catalogue], observed: [Observed], brand: String?) -> Match {
        var seen: [String: Int?] = [:]
        for o in observed { seen[o.id.uppercased()] = .some(o.dlc) }  // .some: a nil length must stay a key
        guard !seen.isEmpty else { return Match(status: .noTraffic, best: nil, candidates: [], observed: 0) }
        struct Scored { let file: String; let hits: Int; let share: Double; let coverage: Double; let brand: Bool }
        var scored: [Scored] = []
        for (name, doc) in docs {
            var lengths: [String: Int] = [:]
            for m in doc.messages { lengths[m.id.uppercased()] = m.length }
            let hits = seen.filter { id, dlc in
                guard let len = lengths[id] else { return false }
                return dlc == nil || dlc == len
            }.count
            guard hits > 0 else { continue }
            scored.append(Scored(file: name, hits: hits, share: Double(hits) / Double(seen.count),
                                 coverage: Double(hits) / Double(lengths.count),
                                 brand: brand.map { doc.brands.contains($0) } ?? false))
        }
        scored.sort { a, b in
            if a.hits != b.hits { return a.hits > b.hits }
            if a.share != b.share { return a.share > b.share }
            if a.brand != b.brand { return a.brand }
            if a.coverage != b.coverage { return a.coverage > b.coverage }
            return a.file < b.file
        }
        let top = scored.first.flatMap { $0.hits >= minHits && $0.share >= minShare ? $0 : nil }
        return Match(status: top == nil ? .none : .matched, best: top?.file,
                     candidates: scored.prefix(maxCandidates).map { Candidate(file: $0.file, hits: $0.hits, brand: $0.brand) },
                     observed: seen.count)
    }

    // MARK: - Listening

    static let windowSeconds: TimeInterval = 0.3
    static let minSpan = 16
    static let maxWindows = 40

    /// (start, size) of the first 8 windows over an 11-bit or 29-bit id space.
    static func firstWindows(headerLen: Int) -> [(start: Int, size: Int)] {
        let bits = headerLen == 3 ? 11 : 29
        let step = (1 << bits) / 8
        return (0..<8).map { (start: $0 * step, size: step) }
    }

    /// ATCF / ATCM values that pass exactly the ids `start` … `start + size - 1` (size a power of two).
    static func filterMask(start: Int, size: Int, headerLen: Int) -> (filter: Int, mask: Int) {
        let full = (1 << (headerLen == 3 ? 11 : 29)) - 1
        return (start, full & ~(size - 1))
    }

    struct Census: Equatable {
        var frames: [String: [UInt8]] = [:]
        var windows = 0
        var overflowed = 0
    }

    /// Hears the bus window by window; a window that overflowed is split into 4, down to `minSpan` ids.
    static func census(headerLen: Int,
                       listen: (_ filter: Int, _ mask: Int) async throws -> (frames: [(String, [UInt8])], overflow: Bool))
        async throws -> Census {
        var queue = firstWindows(headerLen: headerLen)
        var c = Census()
        while !queue.isEmpty && c.windows < maxWindows {
            let w = queue.removeFirst()
            let fm = filterMask(start: w.start, size: w.size, headerLen: headerLen)
            let heard = try await listen(fm.filter, fm.mask)
            c.windows += 1
            for (id, data) in heard.frames { c.frames[id] = data }
            if heard.overflow {
                c.overflowed += 1
                if w.size > minSpan {
                    let part = w.size / 4
                    queue += (0..<4).map { (start: w.start + $0 * part, size: part) }
                }
            }
        }
        return c
    }

    struct Reading: Equatable {
        let match: Match
        let title: String?
        let rows: [Row]
        let windows: Int
        let overflowed: Int
    }

    static func read(_ c: Census, brand: String?, package: DataPackage = .bundled) -> Reading {
        let docs = catalogues(package)
        let observed = c.frames.keys.sorted().map { Observed(id: $0, dlc: c.frames[$0]?.count) }
        let m = match(docs, observed: observed, brand: brand)
        let doc = m.best.flatMap { docs[$0] }
        return Reading(match: m, title: doc?.title, rows: doc.map { decodeFrames($0, c.frames) } ?? [],
                       windows: c.windows, overflowed: c.overflowed)
    }

    /// One line of `ATMA` output as a frame: header (3 or 8 hex digits) then 0–8 data bytes; anything else nil.
    static func frame(_ line: String, headerLen: Int) -> (String, [UInt8])? {
        let s = line.uppercased().filter { !$0.isWhitespace }
        guard s.count >= headerLen, (s.count - headerLen) % 2 == 0, s.count - headerLen <= 16,
              s.allSatisfy({ $0.isHexDigit }) else { return nil }
        let id = String(s.prefix(headerLen))
        let hex = Array(s.dropFirst(headerLen))
        var bytes: [UInt8] = []
        var i = 0
        while i < hex.count {
            guard let b = UInt8(String(hex[i...i + 1]), radix: 16) else { return nil }
            bytes.append(b)
            i += 2
        }
        return (id, bytes)
    }
}
