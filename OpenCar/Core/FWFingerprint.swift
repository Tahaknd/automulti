import Foundation

/// Which model is this car? Recognised from what its control units say about their firmware.
///
/// The data package's `fingerprints/<brand>.json` (imported from opendbc, MIT; see `fingerprints/NOTICE.md`)
/// lists per brand the identification queries, the control units with their reply ids, and every firmware answer
/// opendbc has seen on each model. `match` is the package's reference matcher (`tools/fw_match.py`) in Swift; the
/// desktop vendors the Python one, and both pass `vectors/fw_fingerprints.json`, so the two apps recognise a car
/// the same way.
///
/// After a module scan the units' part / software / hardware numbers are observations as text. Units the brand
/// file knows and that answered also get the brand's identification reads, when they are single reads in the
/// default session: `22 <DID>`, KWP `1A <id>` / `21 <id>`, OBD `09 <InfoType>` (`isIdentificationRead`). VW's
/// `22 F187 F189 F182` reads three DIDs at once and is never sent: the scan's own `22 F187` reads stand in for it.
/// Units behind an extended address (Toyota radar and camera behind 0x750) are not asked.
enum FWFingerprint {
    // MARK: - File

    struct Query: Decodable, Equatable {
        let key: String
        let request: String
        let response: String
        let prelude: [String]
        let session: String
        let rxOffset: Int
        let ecus: [String]

        enum CodingKeys: String, CodingKey {
            case key, request, response, prelude, session, ecus
            case rxOffset = "rx_offset"
        }
    }

    struct Unit: Decodable, Equatable {
        let key: String
        let type: String
        let name: String
        let nameTR: String
        let tx: String
        let rx: String
        let sub: String?

        enum CodingKeys: String, CodingKey {
            case key, type, name, tx, rx, sub
            case nameTR = "name_tr"
        }
    }

    struct Model: Decodable, Equatable {
        let id: String
        let names: [String]
        let firmware: [String: [String]]
        let wmis: [String]?
        let chassisCodes: [String]?

        enum CodingKeys: String, CodingKey {
            case id, names, firmware, wmis
            case chassisCodes = "chassis_codes"
        }
    }

    struct BrandFile: Decodable, Equatable {
        let brand: String
        let makes: [String]
        let queries: [Query]
        let ecus: [Unit]
        let models: [Model]
    }

    /// Every brand file of `package`, by brand. Read once per package root.
    static func brandFiles(_ package: DataPackage = .bundled) -> [String: BrandFile] {
        guard let root = package.root?.appendingPathComponent("fingerprints", isDirectory: true) else { return [:] }
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let hit = cache[root.path] { return hit }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        var out: [String: BrandFile] = [:]
        for name in names where name.hasSuffix(".json") {
            if let data = try? Data(contentsOf: root.appendingPathComponent(name)),
               let doc = try? JSONDecoder().decode(BrandFile.self, from: data) {
                out[doc.brand] = doc
            }
        }
        cache[root.path] = out
        return out
    }

    private static var cache: [String: [String: BrandFile]] = [:]
    private static let cacheLock = NSLock()

    // MARK: - Matching (tools/fw_match.py)

    struct Observation: Equatable {
        var tx: String
        var sub: String? = nil
        /// The bytes after the query's response prefix.
        var data: [UInt8]? = nil
        /// An identification string read another way (the VW part number from `22 F187`).
        var text: String? = nil
    }

    struct Matched: Equatable {
        let ecu: String
        /// "exact" or "part_number".
        let how: String
    }

    struct Candidate: Equatable {
        let id: String
        let names: [String]
        let matched: [Matched]
        let mismatched: [String]
        let vin: Bool
    }

    struct Result: Equatable {
        enum Status: String { case recognised, ambiguous, none }
        let brand: String
        let status: Status
        let best: [String]
        let candidates: [Candidate]
        let observedUnits: [String]
        /// Identification reads sent for this result, and observations compared.
        var requests = 0
        var observations = 0

        /// The first marketing name of each best model.
        var bestNames: [String] {
            best.compactMap { id in candidates.first { $0.id == id }?.names.first }
        }
    }

    static let minToken = 6
    static let maxCandidates = 8

    /// Runs of `A-Z a-z 0-9 . -`, trimmed of `.`/`-`, at least six long and with a digit, upper-cased.
    static func tokens(_ data: [UInt8]) -> Set<String> {
        var out = Set<String>()
        var run: [UInt8] = []
        func flush() {
            var t = run[...]
            while let f = t.first, f == 0x2E || f == 0x2D { t = t.dropFirst() }
            while let l = t.last, l == 0x2E || l == 0x2D { t = t.dropLast() }
            if t.count >= minToken, t.contains(where: { $0 >= 0x30 && $0 <= 0x39 }),
               let s = String(bytes: t, encoding: .ascii) {
                out.insert(s.uppercased())
            }
            run.removeAll(keepingCapacity: true)
        }
        for b in data {
            let ok = (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x2E || b == 0x2D
            if ok { run.append(b) } else if !run.isEmpty { flush() }
        }
        if !run.isEmpty { flush() }
        return out
    }

    private struct UnitKey: Hashable { let tx: String; let sub: String? }

    private static func unitKey(_ tx: String, _ sub: String?) -> UnitKey {
        UnitKey(tx: tx.uppercased(), sub: sub.flatMap { $0.isEmpty ? nil : $0.uppercased() })
    }

    static func match(_ doc: BrandFile, _ observations: [Observation], vin: String? = nil) -> Result {
        var byUnit: [UnitKey: [String]] = [:]
        for e in doc.ecus { byUnit[unitKey(e.tx, e.sub), default: []].append(e.key) }
        var exact: [String: Set<String>] = [:]
        var toks: [String: Set<String>] = [:]
        for o in observations {
            guard let keys = byUnit[unitKey(o.tx, o.sub)] else { continue }
            let data = (o.data?.isEmpty ?? true) ? nil : o.data
            let t = data.map(tokens) ?? tokens(Array((o.text ?? "").unicodeScalars.filter(\.isASCII).map { UInt8($0.value) }))
            for k in keys {
                if let data { exact[k, default: []].insert(hexString(data)) } else if exact[k] == nil { exact[k] = [] }
                toks[k, default: []].formUnion(t)
            }
        }
        let v = (vin ?? "").trimmingCharacters(in: .whitespaces).uppercased()
        let vinChars = Array(v)
        var candidates: [Candidate] = []
        for model in doc.models {
            var matched: [Matched] = []
            var mismatched: [String] = []
            for k in model.firmware.keys.sorted() {
                guard let seen = exact[k] else { continue }
                let answers = model.firmware[k] ?? []
                if !seen.isDisjoint(with: answers.map { $0.uppercased() }) {
                    matched.append(Matched(ecu: k, how: "exact"))
                } else if let t = toks[k], !t.isEmpty,
                          !t.isDisjoint(with: answers.reduce(into: Set<String>()) { $0.formUnion(tokens(hexBytes($1))) }) {
                    matched.append(Matched(ecu: k, how: "part_number"))
                } else {
                    mismatched.append(k)
                }
            }
            let vinHit = vinChars.count == 17 && (model.wmis ?? []).contains(String(vinChars[0..<3]))
                && (model.chassisCodes ?? []).contains(String(vinChars[6..<8]))
            if !matched.isEmpty || vinHit {
                candidates.append(Candidate(id: model.id, names: model.names, matched: matched, mismatched: mismatched, vin: vinHit))
            }
        }
        func rank(_ c: Candidate) -> [Int] {
            [-(c.matched.count + (c.vin ? 1 : 0)), -c.matched.filter { $0.how == "exact" }.count, c.mismatched.count]
        }
        candidates.sort { a, b in
            let ra = rank(a), rb = rank(b)
            return ra != rb ? ra.lexicographicallyPrecedes(rb) : a.id < b.id
        }
        let best = candidates.first.map { top in candidates.filter { rank($0) == rank(top) }.map(\.id) } ?? []
        let status: Result.Status = best.isEmpty ? .none : best.count == 1 ? .recognised : .ambiguous
        return Result(brand: doc.brand, status: status, best: best, candidates: Array(candidates.prefix(maxCandidates)),
                      observedUnits: exact.keys.sorted())
    }

    static func hexString(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }

    static func hexBytes(_ hex: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(hex.count / 2)
        var i = hex.startIndex
        while let j = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex), i < hex.endIndex {
            guard let b = UInt8(hex[i..<j], radix: 16) else { return [] }
            out.append(b)
            i = j
        }
        return out
    }

    // MARK: - Reading a car

    /// The fingerprint brand of a car: a make the file names (when the app knows it), else the VIN's WMI as one of
    /// the file's models lists it.
    static func brand(vin: String?, manufacturer: String? = nil, package: DataPackage = .bundled) -> String? {
        let files = brandFiles(package).sorted { $0.key < $1.key }
        let m = (manufacturer ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if !m.isEmpty {
            for (brand, doc) in files {
                for make in doc.makes.map({ $0.lowercased() })
                where m == make || m.hasPrefix(make + " ") || m.split(separator: " ").contains(Substring(make)) {
                    return brand
                }
            }
            if m == "vw" || m == "skoda" { return "vag" }
        }
        let wmi = String((vin ?? "").uppercased().prefix(3))
        guard wmi.count == 3 else { return nil }
        return files.first { $0.value.models.contains { ($0.wmis ?? []).contains(wmi) } }?.key
    }

    /// The brand's known control units on this bus's identifier width (3 = 11-bit, 8 = 29-bit), without
    /// sub-addressed ones, as module-scan addresses with their real reply ids and names.
    static func namedModules(_ brand: String?, headerLen: Int, package: DataPackage = .bundled) -> [VAGModule] {
        guard let brand, let doc = brandFiles(package)[brand] else { return [] }
        var seen = Set<String>()
        return doc.ecus.compactMap { e in
            guard e.sub == nil, e.tx.count == headerLen, seen.insert("\(e.tx)>\(e.rx)").inserted else { return nil }
            return VAGModule(req: e.tx, resp: e.rx, vagAddress: nil, name: e.name, nameTR: e.nameTR, obdRange: false)
        }
    }

    /// One identification read to one control unit: `22` with one DID, `1A`/`21` with an identifier, `09` with
    /// an InfoType. The scan sends nothing else for the identification.
    static func isIdentificationRead(_ p: [UInt8]) -> Bool {
        guard let sid = p.first else { return false }
        if sid == 0x22 { return p.count == 3 }
        return [0x09, 0x1A, 0x21].contains(sid) && (2...3).contains(p.count)
    }

    /// A query the apps send: default session, one identifier per request.
    static func sendable(_ q: Query) -> Bool {
        q.session == "default" && isIdentificationRead(hexBytes(q.request))
    }

    /// opendbc's reply id: 29-bit ids swap target and source, 11-bit ids add the query's offset.
    static func replyID(_ tx: String, rxOffset: Int) -> String {
        guard let a = Int(tx, radix: 16) else { return tx }
        if tx.count == 8 {
            return String(format: "%08X", (a & 0xFFFF_0000) | ((a << 8) & 0xFF00) | ((a >> 8) & 0xFF))
        }
        return String(format: "%03X", a + rxOffset)
    }

    /// Part / software / hardware numbers a module scan read, as text observations of the units the file knows.
    static func textObservations(_ doc: BrandFile, modules: [VAGModuleResult]) -> [Observation] {
        let known = Set(doc.ecus.filter { $0.sub == nil }.map(\.tx))
        return modules.flatMap { m -> [Observation] in
            let req = m.req.uppercased()
            guard known.contains(req) else { return [] }
            return [m.partNumber, m.software, m.hardware].compactMap { $0 }.filter { !$0.isEmpty }
                .map { Observation(tx: req, text: $0) }
        }
    }

    /// The reads to send: for each known unit that answered in the scan, each sendable query for its type.
    static func plannedReads(_ doc: BrandFile, answered: Set<String>) -> [(unit: Unit, query: Query, reply: String)] {
        doc.ecus.filter { $0.sub == nil && answered.contains($0.tx) }.flatMap { e in
            doc.queries.filter { sendable($0) && ($0.ecus.isEmpty || $0.ecus.contains(e.type)) }
                .map { (unit: e, query: $0, reply: replyID(e.tx, rxOffset: $0.rxOffset)) }
        }
    }

    /// The observation one answer gives: the bytes after the query's positive-response prefix.
    static func observation(_ unit: Unit, _ query: Query, answer: [UInt8]?) -> Observation? {
        let prefix = hexBytes(query.response)
        guard let answer, answer.count > prefix.count, Array(answer.prefix(prefix.count)) == prefix else { return nil }
        return Observation(tx: unit.tx, data: Array(answer.dropFirst(prefix.count)))
    }
}
