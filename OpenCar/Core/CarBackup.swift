import Foundation

/// A backup of a car's control units: what each module held (identification, long coding, adaptation values),
/// read with `22` only. Pure: the document, its checksum, the check of a file somebody hands to the app, and
/// the comparison of two documents. Storage is `BackupStore`; the reads are `CarOps`.
///
/// File format (version 1), the desktop's `services/car_backup.py`, so a file moves between the two apps:
///
///     {"format": "automulti.backup", "version": 1, "created_at": 1765480000.0, "source": "capture",
///      "vehicle": {"vin": "...", "manufacturer": "...", "model": "...", "model_year": 2019},
///      "adapter": "...", "data_source": "vehicle", "package_version": "2026.12.5",
///      "modules": [{"module": "713", "reply_from": "77D", "vag_address": "03", "name": "...", "read_at": 0.0,
///                   "identification": {"part_number": "...", "software": "...", "hardware": "...", "system_name": "..."},
///                   "values": [{"kind": "coding", "did": "0600", "hex": "01 02", "unreadable": null}]}],
///      "sha256": "<SHA-256 of the canonical JSON of everything above>"}
///
/// The checksum covers format, version, created_at, adapter, data_source, package_version, the modules and
/// the VIN — as Python writes them with sorted keys and no spaces (`JSONValue.canonical`). It does not cover
/// `source` (a re-imported file is the same backup) or the profile's make / model texts.
///
/// The file holds the VIN: it is the owner's own record of their own car and stays on the phone unless they
/// hand it to someone.
enum CarBackup {
    static let format = "automulti.backup"
    static let version = 1
    static let codingDID = "0600"
    static let fileExtension = "json"
    /// Identification read into every module of a backup.
    static let identDIDs: [(did: UInt16, key: String)] = [(0xF197, "system_name"), (0xF187, "part_number"), (0xF189, "software"), (0xF191, "hardware")]
    /// A backup this old still lets a write through; older ones are taken again.
    static let gateMaxAge: TimeInterval = 24 * 3600
    /// Read from the car by this app. An imported file does not open the write gate and never says what the
    /// car is made of.
    static let gateSources: Set<String> = ["capture", "auto"]
    static let maxValuesPerModule = 64
    static let maxImportBytes = 8 * 1024 * 1024
    static let maxImportModules = 400
    static let maxImportValues = 256
    /// One value (4095 is what one ISO-TP message carries).
    static let maxImportValueBytes = 4096

    struct Value: Equatable {
        /// `coding` (DID 0600) or `adaptation`.
        var kind: String
        var did: String
        /// Upper-case hex with spaces; nil when it could not be read.
        var hex: String?
        /// Why it could not be read.
        var unreadable: String?
        var readAt: Double?

        var bytes: [UInt8]? { hex.flatMap(FeatureRef.bytes) }
    }

    struct Module: Equatable {
        var module: String
        var replyFrom: String
        var vagAddress: String?
        var name: String?
        var readAt: Double
        /// `system_name`, `part_number`, `software`, `hardware`; a key whose value is nil was not given out.
        var identification: [String: String?] = [:]
        var values: [Value] = []

        func ident(_ key: String) -> String? { identification[key] ?? nil }
        func value(_ did: String) -> Value? { values.first { $0.did == did.uppercased() } }
    }

    struct Document: Equatable {
        var createdAt: Double
        /// `capture` (Back up this car), `auto` (taken before a write), `import` (a file), `now` (the car as read for a comparison).
        var source: String
        var vin: String?
        var manufacturer: String?
        var model: String?
        var modelYear: Int?
        var adapter: String?
        var dataSource: String?
        var packageVersion: String?
        var modules: [Module] = []
        // Database fields, not part of the file.
        var id: String?
        var vehicleID: String?
        var status: String?
        var note: String?

        var isOwnRead: Bool { CarBackup.gateSources.contains(source) }
        func module(_ req: String) -> Module? { modules.first { $0.module == req.uppercased() } }

        /// The export shape, without the checksum.
        var json: JSONValue {
            .obj([
                "format": .string(CarBackup.format), "version": .int(Int64(CarBackup.version)), "created_at": .double(createdAt),
                "source": .string(source),
                "vehicle": .obj(["vin": .text(vin), "manufacturer": .text(manufacturer), "model": .text(model),
                                 "model_year": modelYear.map { .int(Int64($0)) } ?? .null]),
                "adapter": .text(adapter), "data_source": .text(dataSource), "package_version": .text(packageVersion),
                "modules": .array(modules.map { m in
                    .obj(["module": .string(m.module), "reply_from": .string(m.replyFrom), "vag_address": .text(m.vagAddress),
                          "name": .text(m.name), "read_at": .double(m.readAt),
                          "identification": .object(JSONValue.JSONObject(m.identification.keys.sorted().map { ($0, .text(m.identification[$0] ?? nil)) })),
                          "values": .array(m.values.map { v in
                              .obj(["kind": .string(v.kind), "did": .string(v.did), "hex": .text(v.hex), "unreadable": .text(v.unreadable)])
                          })])
                }),
            ])
        }

        var sha256: String { CarBackup.contentHash(json) }

        /// The file: the document and its checksum.
        func exported() -> Data {
            var o = json.object ?? JSONValue.JSONObject()
            o["sha256"] = .string(sha256)
            return Data((JSONValue.object(o).pretty + "\n").utf8)
        }

        var readable: Int { modules.reduce(0) { $0 + $1.values.filter { $0.hex != nil }.count } }
        var unreadable: Int { modules.reduce(0) { $0 + $1.values.filter { $0.hex == nil }.count } }
    }

    /// Upper-case hex with single spaces, or nil when the text is not whole bytes.
    static func normHex(_ text: String?) -> String? {
        guard let text else { return nil }
        let digits = text.filter { $0.isHexDigit && $0.isASCII }
        guard !digits.isEmpty, digits.count % 2 == 0, let b = FeatureRef.bytes(digits) else { return nil }
        return spaced(b)
    }

    static func spaced(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }

    static func kind(_ did: String) -> String { did.uppercased() == codingDID ? "coding" : "adaptation" }

    /// SHA-256 of the canonical JSON of what a backup holds (see the type's comment).
    static func contentHash(_ doc: JSONValue) -> String {
        var body = JSONValue.JSONObject()
        for key in ["format", "version", "created_at", "adapter", "data_source", "package_version", "modules"] {
            body[key] = doc[key] ?? .null
        }
        body["vin"] = doc["vehicle"]?.object != nil ? (doc["vehicle"]?["vin"] ?? .null) : .null
        return JSONValue.object(body).sha256
    }

    // MARK: - A file somebody hands to the app

    enum ImportError: LocalizedError, Equatable {
        case notABackup
        case version(String)
        case tooLarge
        case checksum
        /// What is wrong, in English (a detail for whoever made the file).
        case malformed(String)
        case otherCar

        var errorDescription: String? {
            switch self {
            case .notABackup: return String(localized: "BACKUP_IMPORT_NOT_A_BACKUP")
            case .version(let v): return String(format: String(localized: "BACKUP_IMPORT_VERSION"), v, CarBackup.version)
            case .tooLarge: return String(localized: "BACKUP_IMPORT_TOO_LARGE")
            case .checksum: return String(localized: "BACKUP_IMPORT_CHECKSUM")
            case .malformed(let why): return String(format: String(localized: "BACKUP_IMPORT_MALFORMED"), why)
            case .otherCar: return String(localized: "BACKUP_IMPORT_OTHER_CAR")
            }
        }
    }

    private static func isHex(_ text: String, count: Int) -> Bool {
        text.utf8.count == count && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x46).contains($0) || (0x61...0x66).contains($0) }
    }

    /// Module ids a file may name: 11-bit physical (never the functional 7DF), BMW D-CAN extended
    /// (`6F1:12`), 29-bit physical (`18DAxxyy`), or the two-digit ECU address of the desktop's ENET gateway.
    /// Whether such an id fits the bus at hand is decided again when something is read from or written to it.
    static func isModuleID(_ text: String) -> Bool {
        let id = text.uppercased()
        let parts = id.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count <= 2, let first = parts.first, first.count == 3, isHex(first, count: 3), first != "7DF",
           let top = first.first, "01234567".contains(top), parts.count == 1 || isHex(parts[1], count: 2) { return true }
        if id.count == 8 && id.hasPrefix("18DA") && isHex(id, count: 8) { return true }
        return isHex(id, count: 2)   // the desktop's ENET gateway addresses: readable here, never written to (no such bus)
    }

    private static func optionalText(_ v: JSONValue?, max: Int, _ what: String) throws -> String? {
        guard let v, !v.isNull else { return nil }
        guard let s = v.string, s.count <= max else { throw ImportError.malformed("\(what) is not a short text") }
        return s
    }

    private static func importModule(_ m: JSONValue, now: Double) throws -> Module {
        guard m.object != nil else { throw ImportError.malformed("a module is not an object") }
        var ids: [String] = []
        for key in ["module", "reply_from"] {
            guard let id = m[key]?.string, isModuleID(id) else {
                throw ImportError.malformed("\(key) '\(String((m[key]?.string ?? "").prefix(20)))' is not a control unit id")
            }
            ids.append(id.uppercased())
        }
        var vagAddress: String?
        if let va = m["vag_address"], !va.isNull {
            guard let s = va.string, isHex(s, count: 2) else { throw ImportError.malformed("vag_address is not two hex digits") }
            vagAddress = s.uppercased()
        }
        let name = try optionalText(m["name"], max: 120, "a module name")
        var ident: [String: String?] = [:]
        if let raw = m["identification"], !raw.isNull {
            guard let o = raw.object, o.count <= 8 else { throw ImportError.malformed("identification is not a small set of texts") }
            for (k, v) in o.pairs { ident[k] = .some(try optionalText(v, max: 64, "identification")) }
        }
        var readAt = now
        if let r = m["read_at"], !r.isNull {
            guard let n = r.number, n.isFinite, n >= 0, n <= now + 86400 else { throw ImportError.malformed("read_at is not a date") }
            if n > 0 { readAt = n }
        }
        var values: [Value] = []
        if let raw = m["values"] {
            guard let list = raw.array else { throw ImportError.malformed("values is not a list") }
            guard list.count <= maxImportValues else { throw ImportError.malformed("a module holds at most \(maxImportValues) values") }
            var seen = Set<String>()
            for v in list {
                guard v.object != nil else { throw ImportError.malformed("a value is not an object") }
                guard let did = v["did"]?.string, isHex(did, count: 4) else {
                    throw ImportError.malformed("identifier '\(String((v["did"]?.string ?? "").prefix(12)))' is not four hex digits")
                }
                let id = did.uppercased()
                guard seen.insert(id).inserted else { throw ImportError.malformed("identifier \(id) is listed twice") }
                guard v["kind"]?.string == kind(id) else { throw ImportError.malformed("value \(id) has the wrong kind") }
                var hex: String?
                if let h = v["hex"], !h.isNull {
                    guard let text = h.string, text.utf8.count <= 3 * maxImportValueBytes else {
                        throw ImportError.malformed("value \(id) is not hex of a plausible size")
                    }
                    // Pairs of hex digits, each optionally followed by one space; nothing else.
                    let trimmed = text.trimmingCharacters(in: .whitespaces)
                    var pairs = 0, digits = 0
                    for c in trimmed.utf8 {
                        if c == 0x20 { guard digits == 0, pairs > 0 else { throw ImportError.malformed("value \(id) is not hex") }; continue }
                        guard (0x30...0x39).contains(c) || (0x41...0x46).contains(c) || (0x61...0x66).contains(c) else {
                            throw ImportError.malformed("value \(id) is not hex")
                        }
                        digits += 1
                        if digits == 2 { digits = 0; pairs += 1 }
                    }
                    guard digits == 0, pairs > 0, !trimmed.contains("  ") else { throw ImportError.malformed("value \(id) is not hex") }
                    guard pairs <= maxImportValueBytes else { throw ImportError.malformed("value \(id) is longer than \(maxImportValueBytes) bytes") }
                    hex = normHex(trimmed)
                }
                let why = try optionalText(v["unreadable"], max: 200, "an unreadable note")
                values.append(Value(kind: kind(id), did: id, hex: hex, unreadable: hex == nil ? why : nil, readAt: readAt))
            }
        }
        return Module(module: ids[0], replyFrom: ids[1], vagAddress: vagAddress, name: name, readAt: readAt, identification: ident, values: values)
    }

    /// Reads an `automulti.backup` file. Refused when it is not this format and version, when its checksum
    /// does not match its content, or when anything in it is not what the format says. The checksum only
    /// says the file is whole — anyone can compute it — so every field is checked as what it is: text
    /// somebody handed to the app, which may later name the modules and bytes of a restore.
    ///
    /// The result has the source `import`. `profileVIN`: the VIN of the vehicle it is filed under; a file
    /// from another car is refused.
    static func importFile(_ data: Data, profileVIN: String?, now: Double = Date().timeIntervalSince1970) throws -> Document {
        guard data.count <= maxImportBytes else { throw ImportError.tooLarge }
        guard let doc = try? JSONValue.parse(data), doc.object != nil, doc["format"]?.string == format else { throw ImportError.notABackup }
        guard doc["version"]?.integer == version else {
            throw ImportError.version(doc["version"].map { $0.canonical } ?? "?")
        }
        guard let modules = doc["modules"]?.array, modules.count <= maxImportModules else { throw ImportError.malformed("the backup has no module list") }
        guard doc["sha256"]?.string == contentHash(doc) else { throw ImportError.checksum }
        guard let createdValue = doc["created_at"], let created = createdValue.number, created.isFinite,
              created > 0, created <= now + 86400 else { throw ImportError.malformed("created_at is not a date") }
        let rows = try modules.map { try importModule($0, now: now) }
        guard Set(rows.map(\.module)).count == rows.count else { throw ImportError.malformed("the backup lists a module twice") }
        if let vehicle = doc["vehicle"], !vehicle.isNull, vehicle.object == nil { throw ImportError.malformed("vehicle is not an object") }
        let vehicle = doc["vehicle"]
        var vin = try optionalText(vehicle?["vin"], max: 17, "the VIN")?.uppercased()
        if vin?.isEmpty == true { vin = nil }
        if let vin, let mine = profileVIN?.uppercased(), !mine.isEmpty, vin != mine { throw ImportError.otherCar }
        var year: Int?
        if let y = vehicle?["model_year"], !y.isNull {
            guard let n = y.integer, (1950...2100).contains(n) else { throw ImportError.malformed("model_year is not a year") }
            year = n
        }
        return Document(createdAt: created, source: "import", vin: vin,
                        manufacturer: try optionalText(vehicle?["manufacturer"], max: 80, "the make"),
                        model: try optionalText(vehicle?["model"], max: 80, "the model"), modelYear: year,
                        adapter: try optionalText(doc["adapter"], max: 120, "the adapter"),
                        dataSource: try optionalText(doc["data_source"], max: 12, "data_source"),
                        packageVersion: try optionalText(doc["package_version"], max: 40, "package_version"),
                        modules: rows, status: "complete")
    }

    // MARK: - The car a document describes

    /// For the feature catalogue. Used for a comparison of two documents; what the connected car is made of
    /// comes from documents this app read itself only (`CarOps.inventory`).
    static func car(of doc: Document) -> FeatureEngine.Car {
        FeatureEngine.Car(vin: doc.vin, modelYear: doc.modelYear, modules: doc.modules.map { m in
            let coding = m.value(codingDID)
            return FeatureEngine.Module(req: m.module, resp: m.replyFrom, vagAddress: m.vagAddress, name: m.name,
                                        partNumber: m.ident("part_number"), systemName: m.ident("system_name"), software: m.ident("software"),
                                        codingLocked: coding != nil && coding?.hex == nil && (coding?.unreadable ?? "").contains("NRC 31"),
                                        codingHex: coding?.hex)
        })
    }

    static func values(of doc: Document) -> FeatureEngine.Values {
        var out: FeatureEngine.Values = [:]
        for m in doc.modules {
            for v in m.values {
                out[.init(m.module, v.did)] = v.bytes.map { .bytes($0) } ?? .unreadable(v.unreadable ?? "")
            }
        }
        return out
    }

    // MARK: - Comparison

    struct ByteChange: Equatable {
        let byte: Int
        let from: UInt8
        let to: UInt8
    }

    struct ValueDiff: Equatable, Identifiable {
        enum Status: String { case same, changed, onlyA = "only_a", onlyB = "only_b", unreadable, lengthDiffers = "length_differs" }
        let module: String
        let kind: String
        let did: String
        let a: String?
        let b: String?
        var bytes: [ByteChange] = []
        let aUnreadable: String?
        let bUnreadable: String?
        var status: Status
        var id: String { module + "/" + did }
    }

    struct IdentityChange: Equatable {
        let key: String
        let a: String
        let b: String
    }

    struct ModuleDiff: Equatable, Identifiable {
        let module: String
        let replyFrom: String
        let vagAddress: String?
        let name: String?
        /// "a" or "b" when only one side has the module.
        let onlyIn: String?
        var identityChanges: [IdentityChange] = []
        var items: [ValueDiff] = []
        var id: String { module }
    }

    struct FeatureDiff: Equatable, Identifiable {
        let id: String
        let name: String
        let nameTR: String
        let a: String
        let b: String
    }

    struct Diff: Equatable {
        var modules: [ModuleDiff] = []
        var changed = 0
        var features: [FeatureDiff] = []
        var identical: Bool { modules.isEmpty }
    }

    static func diffValue(module: String, did: String, _ va: Value?, _ vb: Value?) -> ValueDiff {
        let ha = normHex(va?.hex), hb = normHex(vb?.hex)
        var out = ValueDiff(module: module, kind: (va ?? vb)?.kind ?? kind(did), did: did, a: ha, b: hb,
                            aUnreadable: va?.unreadable, bUnreadable: vb?.unreadable, status: .same)
        guard va != nil, vb != nil else { out.status = vb == nil ? .onlyA : .onlyB; return out }
        guard let ha, let hb, let ba = FeatureRef.bytes(ha), let bb = FeatureRef.bytes(hb) else {
            out.status = ha == nil && hb == nil ? .same : .unreadable
            return out
        }
        guard ba.count == bb.count else { out.status = .lengthDiffers; return out }
        out.bytes = zip(ba, bb).enumerated().compactMap { i, p in p.0 == p.1 ? nil : ByteChange(byte: i, from: p.0, to: p.1) }
        out.status = out.bytes.isEmpty ? .same : .changed
        return out
    }

    /// What differs between two documents (`a` = the older / the backup, `b` = the newer / the car now): per
    /// module the identification that changed and every value that differs, byte by byte; and the catalogue
    /// features whose state differs.
    static func diff(_ a: Document, _ b: Document, catalog: FeatureEngine.Catalog) -> Diff {
        var out = Diff()
        let order = a.modules.map(\.module) + b.modules.map(\.module).filter { a.module($0) == nil }
        for key in order {
            let ma = a.module(key), mb = b.module(key)
            guard let ref = ma ?? mb else { continue }
            var row = ModuleDiff(module: key, replyFrom: ref.replyFrom, vagAddress: ref.vagAddress, name: ref.name,
                                 onlyIn: ma != nil && mb != nil ? nil : (ma != nil ? "a" : "b"))
            if let ma, let mb {
                for k in ["part_number", "software", "hardware"] {
                    if let x = ma.ident(k), let y = mb.ident(k), !x.isEmpty, !y.isEmpty, x != y {
                        row.identityChanges.append(IdentityChange(key: k, a: x, b: y))
                    }
                }
                let dids = ma.values.map(\.did) + mb.values.map(\.did).filter { ma.value($0) == nil }
                for did in dids {
                    let item = diffValue(module: key, did: did, ma.value(did), mb.value(did))
                    if item.status != .same {
                        row.items.append(item)
                        out.changed += 1
                    }
                }
            }
            if row.onlyIn != nil || !row.identityChanges.isEmpty || !row.items.isEmpty { out.modules.append(row) }
        }
        let carA = car(of: a), carB = car(of: b), valuesA = values(of: a), valuesB = values(of: b)
        for f in catalog.features {
            let ea = FeatureEngine.evaluate(f, carA, valuesA), eb = FeatureEngine.evaluate(f, carB, valuesB)
            guard ea.availability == .available, eb.availability == .available, !ea.needsRead, !eb.needsRead,
                  let sa = ea.state, let sb = eb.state, sa != sb else { continue }
            out.features.append(FeatureDiff(id: ea.id, name: ea.name, nameTR: ea.nameTR, a: sa, b: sb))
        }
        return out
    }
}
