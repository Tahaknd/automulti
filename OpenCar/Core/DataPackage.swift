import Foundation

/// The shared OBD data package: the definitions both AutoMulti apps decode with.
///
/// The package lives in the automulti.com repository (`obd-data/`) and is vendored here byte for byte by
/// `tools/sync-obd-data.sh` into `OpenCar/Resources/obd-data`, which is bundled as a folder so that its
/// sub-directories survive. This file is the only loader: one root directory, typed tables, each read from
/// disk the first time it is asked for and then kept.
///
/// Two rules shape it.
///
/// It never crashes and never throws. A table whose file is missing, unreadable, of another schema version
/// or simply not JSON comes back empty, and the reason is kept in `diagnostics` for the traffic log. The
/// callers all have a sensible answer for "the table does not know": a raw code, an English fallback, a
/// compiled-in decoder.
///
/// It takes a plain directory. Nothing here needs a bundle, so the same code reads the package from the
/// app, from the test bundle and from a checkout on a Mac without Xcode (`DataPackage(root:)`).
///
/// The write policy is deliberately not loaded from here (`WritePolicy` stays a literal): an allowlist that
/// a resource file can change is not an allowlist. `service(_:)` exists so a test can hold the two against
/// each other.
final class DataPackage: @unchecked Sendable {
    /// The `schema` value this loader understands. A file that states another one is not read.
    static let supportedSchema = 1
    static let folderName = "obd-data"

    /// Nil when the package could not be found at all; every table is then empty.
    let root: URL?

    /// Where the brand index may be kept between starts (the app's Caches folder). Nil = not kept.
    let cacheDirectory: URL?

    private let lock = NSRecursiveLock()
    private var cache: [String: AnyObject] = [:]
    private var problems: [String] = []
    /// The one brand module that is kept decoded: the last one opened.
    private var openBrand: BrandModule?
    private let brandIndexLock = NSLock()
    private var builtBrandIndex: [BrandIndexEntry]?

    init(root: URL?, cacheDirectory: URL? = nil) {
        self.root = root
        self.cacheDirectory = cacheDirectory
        if root == nil { problems.append("data package not found: every table is empty") }
    }

    /// Why a table is empty or shorter than it should be. Empty when everything asked for so far loaded.
    var diagnostics: [String] {
        lock.lock(); defer { lock.unlock() }
        return problems
    }

    // MARK: - The app's copy

    private static let sharedLock = NSLock()
    private static var shared: DataPackage?

    /// The copy bundled with the app. Found on first use; a missing folder gives an empty package with a
    /// diagnostic, never a crash.
    static var bundled: DataPackage {
        sharedLock.lock(); defer { sharedLock.unlock() }
        if let shared { return shared }
        let found = located(in: [.main])
        shared = found
        return found
    }

    /// Makes `package` the one `bundled` returns. For the test bundle, which is not always hosted by the
    /// app, and for the command-line checks that read the package from a directory. Call it before
    /// anything decodes: tables that were already built from another copy are not rebuilt.
    static func install(_ package: DataPackage) {
        sharedLock.lock(); defer { sharedLock.unlock() }
        shared = package
    }

    /// The first of `bundles` that carries the package folder.
    static func located(in bundles: [Bundle]) -> DataPackage {
        for bundle in bundles {
            let candidates = [
                bundle.url(forResource: folderName, withExtension: nil),
                bundle.resourceURL?.appendingPathComponent(folderName, isDirectory: true),
            ]
            for case let url? in candidates
            where FileManager.default.fileExists(atPath: url.appendingPathComponent("MANIFEST.json").path) {
                let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                return DataPackage(root: url, cacheDirectory: caches?.appendingPathComponent("obd-data-index", isDirectory: true))
            }
        }
        return DataPackage(root: nil)
    }

    // MARK: - Loading

    func note(_ message: String) {
        lock.lock(); defer { lock.unlock() }
        if !problems.contains(message) { problems.append(message) }
    }

    /// Builds a table once and keeps it. The lock is recursive because one table may be built from another.
    private func table<T>(_ name: String, _ build: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        // Boxed, because several tables are optionals and "not built yet" must not look like "built, nil".
        if let hit = cache[name] as? Box<T> { return hit.value }
        let made = build()
        cache[name] = Box(value: made)
        return made
    }

    private final class Box<T> {
        let value: T
        init(value: T) { self.value = value }
    }

    private func read<T: Decodable & PackageFile>(_ relative: String, as type: T.Type, optional: Bool = false) -> T? {
        guard let root else { return nil }
        let url = root.appendingPathComponent(relative)
        guard let data = try? Data(contentsOf: url) else {
            if !optional { note("\(relative): missing or unreadable") }
            return nil
        }
        do {
            let file = try JSONDecoder().decode(T.self, from: data)
            guard file.schema == DataPackage.supportedSchema else {
                note("\(relative): schema \(file.schema), this app reads schema \(DataPackage.supportedSchema)")
                return nil
            }
            if file.dropped > 0 { note("\(relative): \(file.dropped) entries could not be read and were skipped") }
            return file
        } catch {
            note("\(relative): not a readable data file (\(DataPackage.describe(error)))")
            return nil
        }
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _): return "missing key '\(key.stringValue)'"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
            return "wrong type at '\(context.codingPath.map(\.stringValue).joined(separator: "."))'"
        case DecodingError.dataCorrupted: return "corrupt JSON"
        default: return "decode error"
        }
    }

    // MARK: - Package version

    private struct Manifest: Decodable {
        let package: String?
        let version: String?
        let files: [String: String]?
    }

    private var manifest: Manifest? {
        table("manifest") { () -> Manifest? in
            guard let root else { return nil }
            guard let data = try? Data(contentsOf: root.appendingPathComponent("MANIFEST.json")),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data)
            else {
                note("MANIFEST.json: missing or unreadable")
                return nil
            }
            return manifest
        }
    }

    /// The package version the definitions came from (e.g. `2026.12.1`), for the session identity: a
    /// recording should say which tables decoded it.
    var version: String? { manifest?.version }

    /// Relative path → SHA-256, as written by the package's `sync.py`. The tests re-hash against it.
    var manifestFiles: [String: String] { manifest?.files ?? [:] }

    // MARK: - BMW control units

    /// Notes on BMW head units and the cluster (`units/bmw.json`); nil when the file is missing or unreadable.
    var bmwUnits: BMWUnits? {
        table("bmw_units") { read("units/bmw.json", as: BMWUnits.self) }
    }

    // MARK: - Mode 01 / 02 PIDs

    struct PIDTable {
        let pids: [PIDDef]
        let byID: [UInt8: PIDDef]
        /// Field key or alias → where it is defined.
        let byFieldKey: [String: (pid: PIDDef, field: FieldDef)]
        var monitors: [String: MonitorNameDef] = [:]
    }

    var pidTable: PIDTable {
        table("pids") {
            let file = read("pids/sae_j1979_mode01.json", as: PIDFile.self)
            let pids = file?.pids.items ?? []
            let monitors = Dictionary((file?.monitors.items ?? []).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            var byID: [UInt8: PIDDef] = [:]
            var byKey: [String: (pid: PIDDef, field: FieldDef)] = [:]
            for pid in pids {
                if byID[pid.id] == nil { byID[pid.id] = pid }
                for field in pid.fields {
                    if byKey[field.key] == nil { byKey[field.key] = (pid, field) }
                }
            }
            // Aliases second, so a legacy key can never shadow a current one.
            for pid in pids {
                for field in pid.fields {
                    for alias in field.aliases where byKey[alias] == nil { byKey[alias] = (pid, field) }
                }
            }
            return PIDTable(pids: pids, byID: byID, byFieldKey: byKey, monitors: monitors)
        }
    }

    var pids: [PIDDef] { pidTable.pids }
    /// The readiness monitors of PID 01 / 41 by key (`misfire`, `catalyst` …), with their names.
    var monitorNames: [String: MonitorNameDef] { pidTable.monitors }
    func pid(_ id: UInt8) -> PIDDef? { pidTable.byID[id] }
    /// A field by its key or by one of its aliases (the keys older recordings were stored under).
    func field(_ key: String) -> (pid: PIDDef, field: FieldDef)? { pidTable.byFieldKey[key] }

    // MARK: - UDS negative response codes

    var nrcs: [UInt8: NRCDef] {
        table("nrc") {
            let list = read("uds/nrc.json", as: NRCFile.self)?.nrcs.items ?? []
            return Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    func nrc(_ id: UInt8) -> NRCDef? { nrcs[id] }

    // MARK: - Services

    var services: [UInt8: ServiceDef] {
        table("services") {
            let list = read("uds/services.json", as: ServiceFile.self)?.services.items ?? []
            // One SID can be listed once per protocol (UDS, KWP2000, OBD); the first entry is the UDS/OBD one.
            return Dictionary(list.map { ($0.sid, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    func service(_ sid: UInt8) -> ServiceDef? { services[sid] }

    // MARK: - Data identifiers

    var dids: [DIDDef] {
        table("dids") { read("uds/dids.json", as: DIDFile.self)?.dids.items ?? [] }
    }

    /// The entry for one DID: the one listed on its own when there is one, otherwise the range it falls in.
    func did(_ id: UInt16) -> DIDDef? {
        let all = dids
        return all.first { $0.last == nil && $0.id == id }
            ?? all.first { entry in entry.last.map { entry.id <= id && id <= $0 } ?? false }
    }

    // MARK: - Fault codes

    var dtcRules: DTCRulesFile? {
        table("dtc_rules") { read("dtc/dtc_rules.json", as: DTCRulesFile.self) }
    }

    var dtcRanges: [DTCRange] { dtcRules?.ranges.items ?? [] }
    var statusBits: [StatusBitDef] { dtcRules?.statusBits.items ?? [] }

    var failureTypes: [UInt8: FailureTypeDef] {
        table("failure_types") {
            Dictionary((dtcRules?.failureTypes.items ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    func failureType(_ id: UInt8) -> FailureTypeDef? { failureTypes[id] }

    /// The category a failure-type byte falls in, whether or not the byte has an entry of its own.
    func failureCategory(_ id: UInt8) -> FailureCategoryDef? {
        dtcRules?.failureCategories.items.first { $0.first <= id && id <= $0.last }
    }

    /// `generic`, `manufacturer` or `reserved` from the package's ranges; `unknown` for anything that is
    /// not a five-character J2012 code.
    func dtcOwner(_ code: String) -> DataDecode.DTCOwner { DataDecode.dtcOwner(code, ranges: dtcRanges) }

    /// The title files are by far the largest in the package (thousands of entries each). They have their
    /// own lock and cache so that parsing one — which `prepareDTCTitles` does off the main thread — does
    /// not hold up every other table behind the package's common lock.
    private let titleLock = NSLock()
    private var titleCache: [String: [String: String]] = [:]

    private func titles(_ relative: String, optional: Bool) -> [String: String] {
        titleLock.lock(); defer { titleLock.unlock() }
        if let hit = titleCache[relative] { return hit }
        let made = (read(relative, as: DTCFile.self, optional: optional)?.codes ?? [:]).mapValues(\.title)
        titleCache[relative] = made
        return made
    }

    /// Parses the title files now. Meant to be called from a background task at start-up, so the first
    /// fault code shown does not pay for the parse on the main thread.
    func prepareDTCTitles(turkish: Bool) {
        _ = titles("dtc/generic_dtc.json", optional: false)
        if turkish { _ = titles("dtc/generic_dtc.tr.json", optional: true) }
    }

    /// Whether a title lookup would return at once.
    func dtcTitlesReady(turkish: Bool) -> Bool {
        titleLock.lock(); defer { titleLock.unlock() }
        return titleCache["dtc/generic_dtc.json"] != nil && (!turkish || titleCache["dtc/generic_dtc.tr.json"] != nil)
    }

    /// The generic (ISO/SAE-controlled) title of a five-character code, e.g. `P0301`. Turkish when asked
    /// for and the package carries it, English otherwise; nil when the package has no title — which is the
    /// normal case for a manufacturer-controlled code.
    func dtcTitle(_ code: String, turkish: Bool = false) -> String? {
        let key = code.uppercased()
        if turkish, let title = titles("dtc/generic_dtc.tr.json", optional: true)[key] { return title }
        return titles("dtc/generic_dtc.json", optional: false)[key]
    }

    // MARK: - Mode 06

    var mode06: Mode06File? {
        table("mode06") { read("pids/mode06.json", as: Mode06File.self) }
    }

    var mode06Units: [UInt8: Mode06Unit] {
        table("mode06_units") {
            Dictionary((mode06?.units.items ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    func mode06Unit(_ id: UInt8) -> Mode06Unit? { mode06Units[id] }

    /// The monitor an on-board monitor ID belongs to. The package lists them as ranges.
    func monitor(_ mid: UInt8) -> MIDDef? {
        mode06?.mids.items.first { $0.first <= mid && mid <= $0.last }
    }

    /// A test ID. Standard TIDs are defined per monitor range; with `mid` given, the entry for that monitor
    /// wins over one without a range.
    func test(_ tid: UInt8, mid: UInt8? = nil) -> TIDDef? {
        let candidates = (mode06?.tids.items ?? []).filter { $0.id == tid }
        if let mid, let exact = candidates.first(where: { entry in
            guard let first = entry.midFirst, let last = entry.midLast else { return false }
            return first <= mid && mid <= last
        }) { return exact }
        return candidates.first { $0.midFirst == nil }
    }

    // MARK: - Mode 09

    var infoTypes: [UInt8: InfoTypeDef] {
        table("mode09") {
            let list = read("pids/mode09.json", as: Mode09File.self)?.infotypes.items ?? []
            return Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    func infoType(_ id: UInt8) -> InfoTypeDef? { infoTypes[id] }

    // MARK: - ELM327

    /// Adapter error and status strings, in file order: the first entry that matches a line wins, and
    /// several entries rely on that order (see the file's notes), so this is a list and not a dictionary.
    var elmErrors: [ElmErrorDef] {
        table("elm_errors") { read("elm327/errors.json", as: ElmErrorFile.self)?.errors.items ?? [] }
    }

    /// The ELM327 protocol numbers (`ATSP n` / `ATDPN`), in file order.
    var elmProtocols: [ElmProtocolDef] {
        table("elm_protocols") { read("elm327/commands.json", as: ElmCommandsFile.self)?.protocols.items ?? [] }
    }

    /// The recommended start-up sequence (`elm327/commands.json` `init_sequence`), in file order.
    var elmInitSequence: [ElmInitStep] {
        table("elm_init") { read("elm327/commands.json", as: ElmCommandsFile.self)?.initSequence?.items ?? [] }
    }

    /// The clone fingerprint probes (`elm327/adapters.json` `clone_probes`).
    var elmCloneProbes: [ElmCloneProbe] {
        table("elm_clone_probes") { read("elm327/adapters.json", as: ElmAdaptersFile.self, optional: true)?.cloneProbes.items ?? [] }
    }

    func elmProtocol(_ id: Character) -> ElmProtocolDef? {
        elmProtocols.first { $0.id == String(id).uppercased() }
    }

    // MARK: - OBDonUDS (SAE J1979-2)

    var obdOnUds: ObdOnUdsFile? {
        table("obd_on_uds") { read("pids/j1979_2_dids.json", as: ObdOnUdsFile.self) }
    }

    /// ZEVonUDS (SAE J1979-3): battery-electric and fuel-cell vehicles.
    var zevOnUds: ZevOnUdsFile? {
        table("zev_on_uds") { read("pids/j1979_3_zev.json", as: ZevOnUdsFile.self, optional: true) }
    }

    /// SAE J1979-DA lookup tables: extended data records, test routines.
    var obdTables: ObdTablesFile? {
        table("obd_tables") { read("pids/j1979_da_tables.json", as: ObdTablesFile.self, optional: true) }
    }

    /// `brands/renault/can_ecus.json`: the Renault / Dacia request / response id pairs (`RenaultECUs`).
    var renaultCanECUs: RenaultECUFile? {
        table("renault_can_ecus") { read("brands/renault/can_ecus.json", as: RenaultECUFile.self, optional: true) }
    }

    /// A UDS DID of either file (J1979-2 first). F4xx/F5xx that stand for a classic PID resolve to it.
    func udsDID(_ id: UInt16) -> UdsDIDDef? {
        obdOnUds?.dids.items.first { $0.id == id } ?? zevOnUds?.dids.items.first { $0.id == id }
    }

    /// The data length of a DID: its own `bytes`, else the classic PID's (F4xx) or InfoType's.
    func udsDIDLength(_ id: UInt16) -> Int? {
        if let def = udsDID(id) {
            if let bytes = def.bytes { return bytes }
            if let pid = def.pid { return self.pid(pid)?.bytes }
        }
        if id >> 8 == 0xF4 { return pid(UInt8(id & 0xFF))?.bytes }
        return nil
    }

    /// Every DID length this package knows, for `DataDecode.udsReadDIDs` / `udsSnapshots`.
    var udsDIDLengths: [UInt16: Int] {
        table("uds_did_lengths") {
            var out: [UInt16: Int] = [:]
            for p in pids { if let b = p.bytes { out[0xF400 | UInt16(p.id)] = b } }
            for d in (obdOnUds?.dids.items ?? []) + (zevOnUds?.dids.items ?? []) where out[d.id] == nil {
                if let b = d.bytes ?? d.pid.flatMap({ pid($0)?.bytes }) { out[d.id] = b }
            }
            return out
        }
    }

    // MARK: - Brand modules

    /// A brand file that holds read parameters. `brands/<brand>/features.json` (package 2026.12.5) is another
    /// kind of file — the named coding features, read by `FeatureEngine` — and is not a module.
    static func isBrandModule(_ path: String) -> Bool {
        path.hasPrefix("brands/") && path.hasSuffix(".json") && !path.hasSuffix("/features.json")
    }

    /// The brand files of the package (`brands/<brand>/*.json`) in path order, each as one index line:
    /// title, VIN prefixes, standing, licence, how many rows. The files are found through the manifest,
    /// so a file that was not vendored by the sync is not read. A file that does not decode, or does not
    /// state `verified` or `community`, is left out with a diagnostic: a module whose standing is unknown
    /// must not be shown as if it were known.
    ///
    /// Building it reads every brand file (about 7.5 MB) once without decoding the rows; the result is
    /// kept in `cacheDirectory` under the package version, and a later start reads that small file
    /// instead. Ask for it off the main thread (`BrandIndexStore`).
    var brandIndex: [BrandIndexEntry] {
        // Its own lock, not the tables' one: building takes a moment, and the main thread must be able
        // to look up a PID or a fault title meanwhile. Order is always this lock, then the tables' lock.
        brandIndexLock.lock(); defer { brandIndexLock.unlock() }
        if let builtBrandIndex { return builtBrandIndex }
        let made = { () -> [BrandIndexEntry] in
            let files = manifestFiles.filter { DataPackage.isBrandModule($0.key) }
            if let cached = storedBrandIndex(files: files) {
                cached.notes.forEach(note)
                return cached.entries
            }
            var entries: [BrandIndexEntry] = []
            var notes: [String] = []
            for relative in files.keys.sorted() {
                let before = diagnostics.count
                guard let header = read(relative, as: BrandHeader.self) else {
                    notes += diagnostics.dropFirst(before)
                    continue
                }
                guard BrandModule.statuses.contains(header.status) else {
                    let message = "\(relative): status '\(header.status)' is neither verified nor community; module not loaded"
                    note(message)
                    notes.append(message)
                    continue
                }
                entries.append(header.entry(path: relative, sha: files[relative] ?? ""))
            }
            storeBrandIndex(BrandIndexCache(version: version ?? "", files: files, entries: entries, notes: notes))
            return entries
        }()
        builtBrandIndex = made
        return made
    }

    /// Whether the index is already in memory, so that asking for it costs nothing.
    var brandIndexReady: Bool {
        brandIndexLock.lock(); defer { brandIndexLock.unlock() }
        return builtBrandIndex != nil
    }

    private func brandIndexURL() -> URL? {
        guard let cacheDirectory, let version, !version.isEmpty else { return nil }
        return cacheDirectory.appendingPathComponent(BrandIndexCache.fileName(version: version))
    }

    /// The index kept from an earlier start, if it was made from exactly these files.
    private func storedBrandIndex(files: [String: String]) -> BrandIndexCache? {
        guard let url = brandIndexURL(), let data = try? Data(contentsOf: url),
              let cached = try? JSONDecoder().decode(BrandIndexCache.self, from: data),
              cached.version == version, cached.files == files
        else { return nil }
        return cached
    }

    /// Best effort: an index that cannot be written is simply built again next time.
    private func storeBrandIndex(_ index: BrandIndexCache) {
        guard let url = brandIndexURL(), let data = try? JSONEncoder().encode(index) else { return }
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Indexes of other package versions are of no use to anybody.
        for old in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where old.hasPrefix("brand-index-") && old != url.lastPathComponent {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(old))
        }
        try? data.write(to: url, options: .atomic)
    }

    /// One brand module, decoded from its file. A share-alike pack is up to 850 kB of JSON and a
    /// thousand rows, so: call this off the main thread, and only for a module somebody opened. The
    /// last module decoded is kept (one, not all of them); `releaseBrandModule` lets go of it.
    func brandModule(id: String) -> BrandModule? {
        lock.lock()
        let kept = openBrand
        lock.unlock()
        if let kept, kept.id == id { return kept }
        guard let entry = brandIndex.first(where: { $0.id == id }),
              let file = read(entry.path, as: BrandFile.self)
        else { return nil }
        let module = BrandModule(path: entry.path, file: file)
        lock.lock()
        openBrand = module
        lock.unlock()
        return module
    }

    /// A notice file of the package (`brands/NOTICE.md`, `dtc/NOTICE.md`), paragraph by paragraph, for
    /// the licences screen. Only a file the manifest lists; empty when it is not there.
    func noticeParagraphs(_ relative: String) -> [String] {
        guard let root, relative.hasSuffix("NOTICE.md"), manifestFiles[relative] != nil,
              let data = try? Data(contentsOf: root.appendingPathComponent(relative)),
              let text = String(data: data, encoding: .utf8)
        else { return [] }
        return text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }
    }

    func releaseBrandModule() {
        lock.lock(); defer { lock.unlock() }
        openBrand = nil
    }
}

// MARK: - Language

/// The app's language, read the way the rest of the app reads it (see `ModuleScanView`): the package's
/// tables carry `name` and `name_tr` side by side, and this picks one.
enum AppLanguage {
    /// Set by a test to read the package in one language without changing the process's locale.
    static var forced: Bool?
    static var isTurkish: Bool { forced ?? (Bundle.main.preferredLocalizations.first == "tr") }

    static func pick(_ english: String, _ turkish: String?) -> String {
        if isTurkish, let turkish, !turkish.isEmpty { return turkish }
        return english
    }
}

// MARK: - File models
//
// Decodable only, and only the keys this app reads: a key the package adds later is ignored, and one bad
// entry in a list is skipped (and counted) instead of losing the whole file.

extension BrandHeader: PackageFile {
    var dropped: Int { 0 }
}

protocol PackageFile {
    var schema: Int { get }
    /// List entries that could not be decoded.
    var dropped: Int { get }
}

/// A JSON array read entry by entry.
struct LossyList<Element: Decodable>: Decodable {
    let items: [Element]
    let dropped: Int

    private struct Skip: Decodable {}

    init(items: [Element], dropped: Int) {
        self.items = items
        self.dropped = dropped
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var items: [Element] = []
        var dropped = 0
        while !container.isAtEnd {
            if let item = try? container.decode(Element.self) {
                items.append(item)
            } else {
                _ = try? container.decode(Skip.self)   // step over the entry that did not fit
                dropped += 1
            }
        }
        self.items = items
        self.dropped = dropped
    }
}

/// Identifiers are written as hex text in the package (`"0C"`, `"F190"`).
func hexValue<T: FixedWidthInteger>(_ container: KeyedDecodingContainer<AnyKey>, _ key: String, as: T.Type) throws -> T {
    let text = try container.decode(String.self, forKey: AnyKey(key))
    guard let value = T(text, radix: 16) else {
        throw DecodingError.dataCorruptedError(forKey: AnyKey(key), in: container, debugDescription: "not hex: \(text)")
    }
    return value
}

func optionalHex<T: FixedWidthInteger>(_ container: KeyedDecodingContainer<AnyKey>, _ key: String, as: T.Type) throws -> T? {
    guard container.contains(AnyKey(key)) else { return nil }
    return try hexValue(container, key, as: T.self)
}

struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

extension KeyedDecodingContainer where Key == AnyKey {
    func string(_ key: String) throws -> String { try decode(String.self, forKey: AnyKey(key)) }
    func optionalString(_ key: String) -> String? { try? decodeIfPresent(String.self, forKey: AnyKey(key)) }
    func optionalInt(_ key: String) -> Int? { try? decodeIfPresent(Int.self, forKey: AnyKey(key)) }
    func optionalDouble(_ key: String) -> Double? { try? decodeIfPresent(Double.self, forKey: AnyKey(key)) }
    func optionalBool(_ key: String) -> Bool? { try? decodeIfPresent(Bool.self, forKey: AnyKey(key)) }
}

/// One value inside a PID (or, later, a brand parameter).
struct FieldDef: Decodable {
    struct Flag: Decodable {
        let bit: Int
        let key: String
        let name: String
        let nameTR: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            bit = try c.decode(Int.self, forKey: AnyKey("bit"))
            key = try c.string("key")
            name = try c.string("name")
            nameTR = c.optionalString("name_tr")
        }
    }

    let key: String
    let name: String
    let nameTR: String?
    /// A FORMULA.md expression over the data bytes. Nil for a text field.
    let formula: String?
    let unit: String?
    let min: Double?
    let max: Double?
    /// Formula result (an integer, written in decimal) → label.
    let labels: [String: String]?
    /// The same in Turkish (`enum_tr`, package 2026.12.4). A value it lacks falls back to `labels`.
    let labelsTR: [String: String]?
    let flags: [Flag]?
    /// `ascii` or `hex`: the bytes `[offset, offset + length)` shown as text instead of a number.
    let text: String?
    let offset: Int
    let length: Int?
    /// Other keys this value has been stored under.
    let aliases: [String]
    /// The field exists only when this formula is non-zero (a support bit, a not-used marker).
    let validIf: String?
    let notes: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        key = try c.string("key")
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
        formula = c.optionalString("formula")
        unit = c.optionalString("unit")
        min = c.optionalDouble("min")
        max = c.optionalDouble("max")
        labels = try? c.decodeIfPresent([String: String].self, forKey: AnyKey("enum"))
        labelsTR = try? c.decodeIfPresent([String: String].self, forKey: AnyKey("enum_tr"))
        flags = (try? c.decodeIfPresent(LossyList<Flag>.self, forKey: AnyKey("flags")))?.items
        text = c.optionalString("text")
        offset = c.optionalInt("offset") ?? 0
        length = c.optionalInt("length")
        aliases = (try? c.decodeIfPresent([String].self, forKey: AnyKey("aliases"))) ?? []
        validIf = c.optionalString("valid_if")
        notes = c.optionalString("notes")
        guard formula != nil || text != nil else {
            throw DecodingError.dataCorruptedError(
                forKey: AnyKey("formula"), in: c, debugDescription: "field '\(key)' has neither formula nor text")
        }
    }

    /// The label of one enumerated value, in the app's language.
    func label(_ value: String) -> String? {
        labels?[value].map { AppLanguage.pick($0, labelsTR?[value]) }
    }

    /// Every label in the app's language: Turkish where the package has it, English for the rest.
    var shownLabels: [String: String]? {
        guard let labels else { return nil }
        guard AppLanguage.isTurkish, let labelsTR else { return labels }
        return labels.merging(labelsTR.filter { !$0.value.isEmpty }) { _, turkish in turkish }
    }

    /// Scaled number, as opposed to a code with labels, a bit set or text. Only these can be plotted.
    var isNumeric: Bool { formula != nil && labels == nil && flags == nil && text == nil }
}

struct PIDDef: Decodable {
    let id: UInt8
    let key: String
    let name: String
    let nameTR: String?
    let bytes: Int?
    /// `supported_bitmap` or `monitor_status`: decoded natively, not by formulas.
    let decoder: String?
    let fields: [FieldDef]
    let category: String?
    /// How fast the value moves: `fast`, `medium`, `slow`, `static`.
    let tier: String?
    let fuel: String?
    /// False for the PIDs a freeze frame never carries (PID 01, for one).
    let freezeFrame: Bool?
    let source: String?
    let confidence: String?
    let notes: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try hexValue(c, "id", as: UInt8.self)
        key = try c.string("key")
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
        bytes = c.optionalInt("bytes")
        self.decoder = c.optionalString("decoder")
        fields = (try? c.decodeIfPresent(LossyList<FieldDef>.self, forKey: AnyKey("fields")))?.items ?? []
        category = c.optionalString("category")
        tier = c.optionalString("tier")
        fuel = c.optionalString("fuel")
        freezeFrame = c.optionalBool("freeze_frame")
        source = c.optionalString("source")
        confidence = c.optionalString("confidence")
        notes = c.optionalString("notes")
    }
}

/// A readiness monitor of PID 01 / 41 (`monitors[]`, package 2026.12.4): its key and its name.
struct MonitorNameDef: Decodable {
    let key: String
    let name: String
    let nameTR: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        key = try c.string("key")
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
    }
}

struct PIDFile: Decodable, PackageFile {
    let schema: Int
    let pids: LossyList<PIDDef>
    let monitors: LossyList<MonitorNameDef>
    var dropped: Int { pids.dropped + monitors.dropped }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        schema = try c.decode(Int.self, forKey: AnyKey("schema"))
        pids = try c.decode(LossyList<PIDDef>.self, forKey: AnyKey("pids"))
        monitors = (try? c.decodeIfPresent(LossyList<MonitorNameDef>.self, forKey: AnyKey("monitors"))) ?? LossyList(items: [], dropped: 0)
    }
}

struct NRCDef: Decodable {
    let id: UInt8
    /// The ISO name in camelCase, e.g. `conditionsNotCorrect`.
    let key: String
    let name: String
    let nameTR: String?
    let meaning: String?
    let meaningTR: String?
    /// What a client does about it: wait, retry, retry_later, unsupported, refused, conditions, security, fail.
    let action: String

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try hexValue(c, "id", as: UInt8.self)
        key = try c.string("key")
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
        meaning = c.optionalString("meaning")
        meaningTR = c.optionalString("meaning_tr")
        action = try c.string("action")
    }
}

struct NRCFile: Decodable, PackageFile {
    let schema: Int
    let nrcs: LossyList<NRCDef>
    var dropped: Int { nrcs.dropped }
}

struct ServiceDef: Decodable {
    let sid: UInt8
    let key: String
    let name: String
    let nameTR: String?
    /// read, session, write, actuate, security, flash, reset, clear or comms. Only `read` never changes the vehicle.
    let access: String
    let proto: String?
    let hasSubfunction: Bool
    /// The sub-functions the package lists. One carries its own `access` only where it differs from the
    /// service's (10 02 programming session is `flash`).
    let subfunctions: [Subfunction]

    struct Subfunction: Decodable {
        let id: UInt8
        let key: String?
        let access: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            id = try hexValue(c, "id", as: UInt8.self)
            key = c.optionalString("key")
            access = c.optionalString("access")
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        sid = try hexValue(c, "sid", as: UInt8.self)
        key = try c.string("key")
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
        access = try c.string("access")
        proto = c.optionalString("protocol")
        hasSubfunction = c.optionalBool("has_subfunction") ?? false
        subfunctions = (try? c.decodeIfPresent(LossyList<Subfunction>.self, forKey: AnyKey("subfunctions")))?.items ?? []
    }

    /// The access class of one sub-function: its own where the package gives one, the service's otherwise.
    func access(subfunction: UInt8) -> String {
        subfunctions.first { $0.id == subfunction & 0x7F }?.access ?? access
    }
}

struct ServiceFile: Decodable, PackageFile {
    let schema: Int
    let services: LossyList<ServiceDef>
    var dropped: Int { services.dropped }
}

struct DIDDef: Decodable {
    let id: UInt16
    /// Set for a range entry: the last DID of the range, inclusive.
    let last: UInt16?
    let key: String
    let name: String
    let nameTR: String?
    /// ascii, hex, bcd_date, number or opaque.
    let format: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try hexValue(c, "id", as: UInt16.self)
        last = try optionalHex(c, "last", as: UInt16.self)
        key = try c.string("key")
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
        format = c.optionalString("format")
    }
}

struct DIDFile: Decodable, PackageFile {
    let schema: Int
    let dids: LossyList<DIDDef>
    var dropped: Int { dids.dropped }
}

struct DTCRange: Decodable {
    let first: String
    let last: String
    /// generic, manufacturer or reserved.
    let owner: String
}

struct FailureTypeDef: Decodable {
    let id: UInt8
    let name: String
    let nameTR: String?
    let category: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try hexValue(c, "id", as: UInt8.self)
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
        category = c.optionalString("category")
    }
}

struct StatusBitDef: Decodable {
    let bit: Int
    let key: String
    let name: String
    let nameTR: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        bit = try c.decode(Int.self, forKey: AnyKey("bit"))
        key = try c.string("key")
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
    }
}

/// A failure-type category: the byte range it covers (SAE J2012-DA), e.g. 10–1F Electrical.
struct FailureCategoryDef: Decodable {
    let first: UInt8
    let last: UInt8
    let name: String
    let nameTR: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        first = try hexValue(c, "first", as: UInt8.self)
        last = try hexValue(c, "last", as: UInt8.self)
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
    }
}

struct DTCRulesFile: Decodable, PackageFile {
    let schema: Int
    let ranges: LossyList<DTCRange>
    let failureTypes: LossyList<FailureTypeDef>
    let statusBits: LossyList<StatusBitDef>
    let failureCategories: LossyList<FailureCategoryDef>
    var dropped: Int { ranges.dropped + failureTypes.dropped + statusBits.dropped + failureCategories.dropped }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        schema = try c.decode(Int.self, forKey: AnyKey("schema"))
        ranges = try c.decode(LossyList<DTCRange>.self, forKey: AnyKey("ranges"))
        failureTypes = try c.decode(LossyList<FailureTypeDef>.self, forKey: AnyKey("failure_types"))
        statusBits = try c.decode(LossyList<StatusBitDef>.self, forKey: AnyKey("status_bits"))
        failureCategories = (try? c.decodeIfPresent(LossyList<FailureCategoryDef>.self, forKey: AnyKey("failure_categories")))
            ?? LossyList(items: [], dropped: 0)
    }
}

/// A code's title: written either as a bare string or as an object with its own source.
struct DTCTitle: Decodable {
    let title: String

    init(from decoder: Decoder) throws {
        if let plain = try? decoder.singleValueContainer().decode(String.self) {
            title = plain
        } else {
            title = try decoder.container(keyedBy: AnyKey.self).string("title")
        }
    }
}

struct DTCFile: Decodable, PackageFile {
    let schema: Int
    let language: String?
    let codes: [String: DTCTitle]
    var dropped: Int { 0 }
}

struct MIDDef: Decodable {
    let first: UInt8
    let last: UInt8
    let key: String?
    let name: String
    let nameTR: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        first = try hexValue(c, "first", as: UInt8.self)
        last = try hexValue(c, "last", as: UInt8.self)
        key = c.optionalString("key")
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
    }
}

struct TIDDef: Decodable {
    let id: UInt8
    let midFirst: UInt8?
    let midLast: UInt8?
    let name: String
    let nameTR: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try hexValue(c, "id", as: UInt8.self)
        midFirst = try optionalHex(c, "mid_first", as: UInt8.self)
        midLast = try optionalHex(c, "mid_last", as: UInt8.self)
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
    }
}

/// A Unit-and-Scaling ID: how a Mode 06 test value and its limits are turned into a number with a unit.
struct Mode06Unit: Decodable {
    let id: UInt8
    let name: String
    var nameTR: String? = nil
    let scale: Double
    let offset: Double
    let unit: String
    /// The 16-bit word is two's complement (IDs 0x81-0xFE).
    let signed: Bool

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try hexValue(c, "id", as: UInt8.self)
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
        scale = try c.decode(Double.self, forKey: AnyKey("scale"))
        offset = try c.decode(Double.self, forKey: AnyKey("offset"))
        unit = c.optionalString("unit") ?? ""
        signed = c.optionalBool("signed") ?? false
    }

    init(id: UInt8, name: String, scale: Double, offset: Double, unit: String, signed: Bool) {
        self.id = id
        self.name = name
        self.scale = scale
        self.offset = offset
        self.unit = unit
        self.signed = signed
    }
}

struct Mode06File: Decodable, PackageFile {
    let schema: Int
    let mids: LossyList<MIDDef>
    let tids: LossyList<TIDDef>
    let units: LossyList<Mode06Unit>
    var dropped: Int { mids.dropped + tids.dropped + units.dropped }
}

struct InfoTypeDef: Decodable {
    let id: UInt8
    let key: String
    let name: String
    let nameTR: String?
    /// supported_bitmap, count, ascii, ascii_items, hex_items or counters.
    let format: String
    let itemBytes: Int?
    let counterNames: [String]
    /// The same counters named in Turkish (`counter_names_tr`), index for index.
    let counterNamesTR: [String]
    /// `record` InfoTypes: the bytes of one record (or of each item, `itemBytes`) and their fields.
    let bytes: Int?
    let fields: [FieldDef]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try hexValue(c, "id", as: UInt8.self)
        key = try c.string("key")
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
        format = try c.string("format")
        itemBytes = c.optionalInt("item_bytes")
        counterNames = (try? c.decodeIfPresent([String].self, forKey: AnyKey("counter_names"))) ?? []
        counterNamesTR = (try? c.decodeIfPresent([String].self, forKey: AnyKey("counter_names_tr"))) ?? []
        bytes = c.optionalInt("bytes")
        fields = (try? c.decodeIfPresent(LossyList<FieldDef>.self, forKey: AnyKey("fields")))?.items ?? []
    }
}

extension InfoTypeDef {
    /// The counter names in the app's language. The Turkish list is used only when it names every counter:
    /// the names are matched by position, and a shorter list would put a name on the wrong number.
    var shownCounterNames: [String] {
        AppLanguage.isTurkish && counterNamesTR.count == counterNames.count && !counterNames.isEmpty ? counterNamesTR : counterNames
    }
}

struct Mode09File: Decodable, PackageFile {
    let schema: Int
    let infotypes: LossyList<InfoTypeDef>
    var dropped: Int { infotypes.dropped }
}

// MARK: - ELM327 tables

/// One adapter error or status string (`elm327/errors.json`).
struct ElmErrorDef: Decodable, Equatable {
    let key: String
    /// exact, prefix, suffix or contains — tested against the line in upper case with every space removed.
    let match: String
    let pattern: String
    let meaning: String?
    let meaningTR: String?
    let recoverable: Bool
    /// The client's first reaction: ignore, no_data, retry, retry_slower, next_protocol, check_ignition,
    /// reinit, unsupported_command or fail.
    let action: String

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        key = try c.string("key")
        match = try c.string("match")
        pattern = try c.string("pattern")
        meaning = c.optionalString("meaning")
        meaningTR = c.optionalString("meaning_tr")
        recoverable = c.optionalBool("recoverable") ?? false
        action = try c.string("action")
    }

    init(key: String, match: String, pattern: String, action: String, meaning: String? = nil) {
        self.key = key
        self.match = match
        self.pattern = pattern
        self.meaning = meaning
        self.meaningTR = nil
        self.recoverable = true
        self.action = action
    }

    /// A line the adapter prints as information, not as a failure (OK, the banner, SEARCHING...).
    var isStatus: Bool { action == "ignore" }
}

struct ElmErrorFile: Decodable, PackageFile {
    let schema: Int
    let errors: LossyList<ElmErrorDef>
    var dropped: Int { errors.dropped }
}

/// One ELM327 protocol number.
struct ElmProtocolDef: Decodable, Equatable {
    /// `0`-`9`, `A`-`C`.
    let id: String
    let name: String
    /// auto, j1850, kline, can, j1939 or user_can.
    let bus: String
    let canIDBits: Int?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.string("id").uppercased()
        name = try c.string("name")
        bus = try c.string("bus")
        canIDBits = c.optionalInt("can_id_bits")
    }
}

struct ElmCommandsFile: Decodable, PackageFile {
    let schema: Int
    let protocols: LossyList<ElmProtocolDef>
    let initSequence: LossyList<ElmInitStep>?
    var dropped: Int { protocols.dropped + (initSequence?.dropped ?? 0) }

    enum CodingKeys: String, CodingKey {
        case schema, protocols
        case initSequence = "init_sequence"
    }
}

/// One step of the recommended start-up sequence. The schema has no timeout field: the file gives each
/// step's timeout in its `why` text ("Timeout 2 s."), and `timeout` reads it from there.
struct ElmInitStep: Decodable, Equatable {
    let cmd: String
    let why: String
    let onError: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        cmd = try c.string("cmd")
        why = c.optionalString("why") ?? ""
        onError = c.optionalString("on_error")
    }

    init(cmd: String, why: String) {
        self.cmd = cmd
        self.why = why
        self.onError = nil
    }

    /// The step's timeout in seconds, when its text states one as "Timeout <n> s".
    var timeout: TimeInterval? {
        guard let at = why.range(of: "Timeout ") else { return nil }
        let number = why[at.upperBound...].prefix { $0.isNumber || $0 == "." }
        let rest = why[at.upperBound...].dropFirst(number.count)
        guard rest.hasPrefix(" s"), let seconds = TimeInterval(number), seconds > 0, seconds <= 120 else { return nil }
        return seconds
    }
}

/// One clone fingerprint probe (`elm327/adapters.json`): the command, what a genuine chip answers, and
/// what gives a clone away.
struct ElmCloneProbe: Decodable, Equatable {
    let cmd: String
    let genuine: String
    let tells: String

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        cmd = try c.string("cmd")
        genuine = c.optionalString("genuine") ?? ""
        tells = c.optionalString("tells") ?? ""
    }
}

struct ElmAdaptersFile: Decodable, PackageFile {
    let schema: Int
    let cloneProbes: LossyList<ElmCloneProbe>
    var dropped: Int { cloneProbes.dropped }

    enum CodingKeys: String, CodingKey {
        case schema
        case cloneProbes = "clone_probes"
    }
}

// MARK: - OBDonUDS

/// A DID of `j1979_2_dids.json` / `j1979_3_zev.json`. Either its own `fields`, a named `decoder`
/// (`uds_supported_dids`), or a pointer to the classic definition: `pid` (decode as that Mode 01 PID) or
/// `infotype` (as that Mode 09 InfoType).
struct UdsDIDDef: Decodable {
    let id: UInt16
    let key: String
    let name: String
    let nameTR: String?
    let bytes: Int?
    let decoder: String?
    let fields: [FieldDef]
    let category: String?
    let tier: String?
    let pid: UInt8?
    let infotype: UInt8?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try hexValue(c, "id", as: UInt16.self)
        key = try c.string("key")
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
        bytes = c.optionalInt("bytes")
        self.decoder = c.optionalString("decoder")
        fields = (try? c.decodeIfPresent(LossyList<FieldDef>.self, forKey: AnyKey("fields")))?.items ?? []
        category = c.optionalString("category")
        tier = c.optionalString("tier")
        pid = try optionalHex(c, "pid", as: UInt8.self)
        infotype = try optionalHex(c, "infotype", as: UInt8.self)
    }
}

/// A service row of the UDS files: what it is for and how many identifiers one request may carry.
struct UdsServiceDef: Decodable {
    let sid: String
    let key: String
    let name: String?
    let nameTR: String?
    let access: String?
    let maxIDs: Int?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        sid = try c.string("sid")
        key = try c.string("key")
        name = c.optionalString("name")
        nameTR = c.optionalString("name_tr")
        access = c.optionalString("access")
        maxIDs = c.optionalInt("max_ids")
    }
}

/// A rule row (timing, NRC handling…): a key and, for timing, a number.
struct UdsRuleDef: Decodable {
    let key: String
    let value: Double?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        key = try c.string("key")
        value = c.optionalDouble("value")
    }
}

struct ZevOnUdsFile: Decodable, PackageFile {
    let schema: Int
    let detection: LossyList<ObdOnUdsFile.DetectionStep>
    let services: LossyList<UdsServiceDef>
    let rules: LossyList<UdsRuleDef>
    let dids: LossyList<UdsDIDDef>
    var dropped: Int { detection.dropped + services.dropped + rules.dropped + dids.dropped }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        schema = try c.decode(Int.self, forKey: AnyKey("schema"))
        detection = try c.decode(LossyList<ObdOnUdsFile.DetectionStep>.self, forKey: AnyKey("detection"))
        services = (try? c.decodeIfPresent(LossyList<UdsServiceDef>.self, forKey: AnyKey("services"))) ?? LossyList(items: [], dropped: 0)
        rules = (try? c.decodeIfPresent(LossyList<UdsRuleDef>.self, forKey: AnyKey("rules"))) ?? LossyList(items: [], dropped: 0)
        dids = (try? c.decodeIfPresent(LossyList<UdsDIDDef>.self, forKey: AnyKey("dids"))) ?? LossyList(items: [], dropped: 0)
    }
}

/// `brands/renault/can_ecus.json`: an addressing table (request id, response id, the table's own label).
struct RenaultECUFile: Decodable, PackageFile {
    struct ECU: Decodable {
        let key: String
        let name: String
        let tx: String
        let rx: String

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            key = try c.string("key")
            name = try c.string("name")
            tx = try c.string("tx").uppercased()
            rx = try c.string("rx").uppercased()
        }
    }

    let schema: Int
    let wmi: [String]
    let ecus: LossyList<ECU>
    var dropped: Int { ecus.dropped }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        schema = try c.decode(Int.self, forKey: AnyKey("schema"))
        wmi = (try? c.decodeIfPresent([String].self, forKey: AnyKey("wmi"))) ?? []
        ecus = (try? c.decodeIfPresent(LossyList<ECU>.self, forKey: AnyKey("ecus"))) ?? LossyList(items: [], dropped: 0)
    }
}

/// `pids/j1979_da_tables.json`: the extended data records of `19 06` with their fields.
struct ObdTablesFile: Decodable, PackageFile {
    struct Record: Decodable {
        let id: UInt8
        let key: String
        let name: String
        let nameTR: String?
        let fields: [FieldDef]

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            id = try hexValue(c, "id", as: UInt8.self)
            key = try c.string("key")
            name = try c.string("name")
            nameTR = c.optionalString("name_tr")
            fields = (try? c.decodeIfPresent(LossyList<FieldDef>.self, forKey: AnyKey("fields")))?.items ?? []
        }
    }

    let schema: Int
    let extendedDataRecords: LossyList<Record>
    var dropped: Int { extendedDataRecords.dropped }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        schema = try c.decode(Int.self, forKey: AnyKey("schema"))
        extendedDataRecords = (try? c.decodeIfPresent(LossyList<Record>.self, forKey: AnyKey("extended_data_records")))
            ?? LossyList(items: [], dropped: 0)
    }

    func record(_ id: UInt8) -> Record? { extendedDataRecords.items.first { $0.id == id } }
}

struct ObdOnUdsFile: Decodable, PackageFile {
    struct DIDRange: Decodable {
        let first: UInt16
        let last: UInt16
        let mapsTo: String

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            first = try hexValue(c, "first", as: UInt16.self)
            last = try hexValue(c, "last", as: UInt16.self)
            mapsTo = try c.string("maps_to")
        }
    }

    struct ServiceRow: Decodable {
        let classic: String
        let request: String?
    }

    struct DetectionStep: Decodable {
        let step: Int
        let request: String
    }

    let schema: Int
    let serviceMap: LossyList<ServiceRow>
    let didRanges: LossyList<DIDRange>
    let detection: LossyList<DetectionStep>
    let services: LossyList<UdsServiceDef>
    let rules: LossyList<UdsRuleDef>
    let dids: LossyList<UdsDIDDef>
    var dropped: Int { serviceMap.dropped + didRanges.dropped + detection.dropped + services.dropped + rules.dropped + dids.dropped }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        schema = try c.decode(Int.self, forKey: AnyKey("schema"))
        serviceMap = try c.decode(LossyList<ServiceRow>.self, forKey: AnyKey("service_map"))
        didRanges = try c.decode(LossyList<DIDRange>.self, forKey: AnyKey("did_ranges"))
        detection = try c.decode(LossyList<DetectionStep>.self, forKey: AnyKey("detection"))
        // Newer arrays: an older package without them still reads.
        services = (try? c.decodeIfPresent(LossyList<UdsServiceDef>.self, forKey: AnyKey("services"))) ?? LossyList(items: [], dropped: 0)
        rules = (try? c.decodeIfPresent(LossyList<UdsRuleDef>.self, forKey: AnyKey("rules"))) ?? LossyList(items: [], dropped: 0)
        dids = (try? c.decodeIfPresent(LossyList<UdsDIDDef>.self, forKey: AnyKey("dids"))) ?? LossyList(items: [], dropped: 0)
    }

    /// The request the package gives for a classic service (`"03"` → `19 42 33 08 1E`), as bytes. Nil for a
    /// row without one or with a variable part (`<DTC(3)>`).
    func request(classic: String) -> [UInt8]? {
        guard let text = serviceMap.items.first(where: { $0.classic == classic })?.request else { return nil }
        let parts = text.split(separator: " ")
        let bytes = parts.compactMap { UInt8($0, radix: 16) }
        return bytes.count == parts.count && !bytes.isEmpty ? bytes : nil
    }
}
