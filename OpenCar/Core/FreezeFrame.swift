import Foundation

/// Freeze frame (Mode 02): the engine's operating conditions at the moment a fault code was stored.
///
/// When an ECU confirms an emissions fault it keeps one snapshot of the values it was measuring —
/// load, speed, temperatures, fuel trims — together with the code that caused it. Mode 02 reads that
/// snapshot with the same PIDs and the same formulas as live data (Mode 01); a request carries one extra
/// byte, the frame number, and so does the answer: `02 <pid> <frame>` → `42 <pid> <frame> <data…>`.
/// Frame 00 is the one every vehicle has; others are optional and rare.
///
/// Reading only, and Core only: nothing here talks to an adapter. `FreezeFrame.read` takes a closure
/// that sends one request and returns every ECU's answer, the same shape as `Discovery.walk`.
struct FreezeFrameRecord: Equatable {
    /// The reply header of the ECU that holds the frame.
    let ecu: String
    let frame: UInt8
    /// The code that caused the frame to be stored (PID 02).
    let dtc: String
    var items: [Item] = []

    struct Item: Equatable {
        let pid: UInt8
        /// The data package's key for the value — the key live data is stored under, or its alias.
        let key: String
        let name: String
        let value: DataDecode.Value
    }
}

/// One freeze-frame read, with every ECU accounted for.
struct FreezeFrameRead: Equatable {
    var frames: [FreezeFrameRecord] = []
    /// ECUs that answered `02 02`, including those that said no frame is stored.
    var answered: [String] = []
    /// ECUs whose answer could not be read, and why.
    var problems: [OBDFaultRead.Problem] = []
}

enum FreezeFrame {
    // MARK: - Requests

    /// `02 02 <frame>`: which code caused the frame. Asked first — `0000` means there is nothing to read.
    static func dtcRequest(frame: UInt8 = 0) -> [UInt8] { [0x02, 0x02, frame] }

    /// `02 <base> <frame>`: the support bitmap for the frame's PIDs (`02 00 00`, `02 20 00`, …).
    static func bitmapRequest(base: UInt8, frame: UInt8 = 0) -> [UInt8] { [0x02, base, frame] }

    /// `02 <pid> <frame>`.
    static func request(pid: UInt8, frame: UInt8 = 0) -> [UInt8] { [0x02, pid, frame] }

    // MARK: - Answers

    /// The data bytes of `42 <pid> <frame> <data…>`. Throws for a negative response, another PID or frame.
    static func data(_ payload: [UInt8], pid: UInt8, frame: UInt8 = 0) throws -> [UInt8] {
        try OBD.check(payload, 0x02)
        guard payload.count >= 3, payload[1] == pid, payload[2] == frame else {
            throw ObdError.unexpected(
                "response \(Bytes.hex(payload).lowercased()) does not answer freeze-frame PID 0x\(Bytes.hx(Int(pid))), frame \(frame)")
        }
        return Array(payload.dropFirst(3))
    }

    /// The code that caused the frame, from the answer to `dtcRequest`. Nil when the ECU answers `0000`:
    /// no freeze frame is stored.
    static func storedDTC(_ payload: [UInt8], frame: UInt8 = 0) throws -> String? {
        let bytes = try data(payload, pid: 0x02, frame: frame)
        guard bytes.count >= 2 else { throw ObdError.unexpected("freeze-frame DTC needs 2 data bytes, got \(bytes.count)") }
        if bytes[0] == 0 && bytes[1] == 0 { return nil }
        return DataDecode.dtcCode(bytes[0], bytes[1])
    }

    /// The PIDs a bitmap answer announces.
    static func supported(_ payload: [UInt8], base: UInt8, frame: UInt8 = 0) throws -> Set<UInt8> {
        let bytes = try data(payload, pid: base, frame: frame)
        return Set(DataDecode.supportedBitmap(bytes, base: Int(base)).compactMap { UInt8(exactly: $0) })
    }

    /// The PIDs worth asking for, out of those a frame announces: the ones the data package has fields for
    /// and does not mark as never being in a freeze frame. The bitmaps, PID 01 and PID 02 itself are out.
    static func plan(_ supported: Set<UInt8>, package: DataPackage = .bundled) -> [UInt8] {
        supported.subtracting(SupportMap.bitmapIDs).subtracting([0x00, 0x01, 0x02]).sorted().filter { id in
            guard let entry = package.pid(id) else { return false }
            return entry.decoder == nil && !entry.fields.isEmpty && entry.freezeFrame != false
        }
    }

    /// Decodes one PID's answer with its Mode 01 definition. Fields the answer does not carry (a clear
    /// support bit, a short answer) are left out, as in live data.
    static func decode(_ payload: [UInt8], pid: UInt8, frame: UInt8 = 0, package: DataPackage = .bundled) throws -> [FreezeFrameRecord.Item] {
        let bytes = try data(payload, pid: pid, frame: frame)
        guard let entry = package.pid(pid) else { return [] }
        let names = Dictionary(entry.fields.map { ($0.key, AppLanguage.pick($0.name, $0.nameTR)) }, uniquingKeysWith: { a, _ in a })
        return try DataDecode.decodeFields(entry, bytes).map {
            FreezeFrameRecord.Item(pid: pid, key: $0.key, name: names[$0.key] ?? $0.key, value: $0)
        }
    }

    // MARK: - The whole read

    /// Reads frame `frame` from every ECU that holds one: the causing code first, then the frame's own
    /// support bitmaps (following each bitmap's last bit, as discovery does), then each PID the package
    /// can decode. An ECU that says `0000` costs one request and no more. `ask` sends one request and
    /// returns every ECU's answer; a request that throws or gets no answer is skipped, not fatal.
    static func read(frame: UInt8 = 0, package: DataPackage = .bundled,
                     ask: ([UInt8]) async throws -> [EcuResponse]) async -> FreezeFrameRead {
        var read = FreezeFrameRead()
        guard let first = try? await ask(dtcRequest(frame: frame)) else { return read }
        var records: [String: FreezeFrameRecord] = [:]
        for r in first where !read.answered.contains(r.source) {
            do {
                let dtc = try storedDTC(r.payload, frame: frame)
                read.answered.append(r.source)
                if let dtc { records[r.source] = FreezeFrameRecord(ecu: r.source, frame: frame, dtc: dtc) }
            } catch ObdError.negative(_, let nrc) {
                read.problems.append(.init(ecu: r.source, message: OBD.nrcLabel(nrc)))
            } catch {
                read.problems.append(.init(ecu: r.source, message: (error as? LocalizedError)?.errorDescription ?? "\(error)"))
            }
        }
        guard !records.isEmpty else { return read }

        var support = SupportMap()
        for base in Discovery.bases {
            guard let responses = try? await ask(bitmapRequest(base: base, frame: frame)) else { break }
            var more = false
            for r in responses where records[r.source] != nil {
                guard let ids = try? supported(r.payload, base: base, frame: frame) else { continue }
                support.add(ecu: r.source, ids)
                if base < 0xE0, ids.contains(base &+ 0x20) { more = true }
            }
            if !more { break }
        }

        for pid in plan(support.all, package: package) {
            guard let responses = try? await ask(request(pid: pid, frame: frame)) else { continue }
            for r in responses where records[r.source] != nil && support.byECU[r.source]?.contains(pid) == true {
                guard let items = try? decode(r.payload, pid: pid, frame: frame, package: package) else { continue }
                // One answer per ECU per PID: a repeated frame does not double the values.
                if records[r.source]?.items.contains(where: { $0.pid == pid }) == true { continue }
                records[r.source]?.items.append(contentsOf: items)
            }
        }
        read.frames = records.values.sorted { $0.ecu < $1.ecu }
        return read
    }
}
