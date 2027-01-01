import Foundation

/// Backup mode and the writes on the live connection: what the Backups and Features screens, and the raw
/// write fields of the module scan, do to a car. The desktop's `services/car_ops.py`.
///
/// Reads (no Pro mode): capturing a backup, reading the current state of the catalogue's features, comparing
/// a backup with the car. All of it is `22` to one module at a time.
///
/// Writes: a named feature, a restore from a backup, an undo, a value typed in under "Advanced". None of them
/// has a write path of its own: each becomes a *listed batch* (`WriteApprovals`: one confirmation that lists
/// every write; every write spends its own slot of that list), and each of those writes runs through
/// `writeListed` — Pro mode, the module that refused earlier, the safety acknowledgement, the module rules,
/// what the adapter can send, a speed read made now, the backup gate, the journal, the read-back. SFD is
/// never worked around: a protected module is shown as locked and nothing is sent to it. A feature, a
/// restore and a rollback never carry a login code.
///
/// The backup gate (`gate`, called for every write right before it is journalled, with the value the write
/// chain just read): a write goes out only when a backup read from this car by this app holds the module —
/// taken on this connection or within the last 24 hours — and the very value about to be replaced is
/// stored. Preparing a write takes that backup when it is missing (`ensureBackup`, reads only).
@MainActor
final class CarOps: ObservableObject {
    /// What the session knows, asked again every time it matters.
    struct Context {
        var vin: String?
        var modelYear: Int?
        var vehicleID: String?
        var sessionID: String?
        var adapterName: String?
        var proMode = false
        /// A VW-group car on 11-bit CAN: the catalogue's features and the coding DID apply.
        var isVAG = false
        /// The modules of this connection's scan, once one has finished; empty before.
        var scan: [VAGModuleResult] = []
        /// The module scan or a fault clear holds the adapter.
        var busyElsewhere = false
        /// The make, for what may be written while driving (`WhileDriving`).
        var family: ScanFamily? { isVAG ? .vag : ScanFamily.of(vin: vin) }
    }

    enum Problem: LocalizedError, Equatable {
        case notConnected, proOff, busy, moving, speedUnknown
        case safetyAck(String)
        case guardrail([String])
        case locked(String, WriteRefusal)
        case adapterCannotSend(length: Int, limit: Int)
        case noBackup(String)
        case cannotBackUp(did: String, module: String, why: String)
        case backupFailed(String)
        case storage(String)
        case noVehicle, noModules, captureRunning, notResumable, backupNotFound
        case otherCarBackup, otherCarWrite, backupVINDiffers
        case mismatch([String])
        case featureNotFound, notVAG
        case stale
        case length(new: Int, old: Int)
        case nothingToUndo
        case moduleUnknown(String)

        var errorDescription: String? {
            func s(_ key: String) -> String { String(localized: String.LocalizationValue(key)) }
            switch self {
            case .notConnected: return s("NOT_CONNECTED")
            case .proOff: return s("WRITE_NEEDS_PRO")
            case .busy: return s("WRITE_BUSY")
            case .moving: return s("WRITE_STATIONARY")
            case .speedUnknown: return s("WRITE_SPEED_UNKNOWN")
            case .safetyAck(let system): return String(format: s("WRITE_SAFETY_ACK"), system)
            case .guardrail(let problems): return problems.joined(separator: "\n")
            case .locked(let req, let refusal): return String(format: s("WRITE_MODULE_LOCKED"), req, refusal.message)
            case .adapterCannotSend(let length, let limit): return String(format: s("WRITE_ADAPTER_CANNOT_SEND"), length, limit)
            case .noBackup(let req): return String(format: s("GATE_NO_BACKUP"), req)
            case .cannotBackUp(let did, let module, let why): return String(format: s("GATE_CANNOT_BACK_UP"), did, module, why)
            case .backupFailed(let why): return String(format: s("GATE_BACKUP_FAILED"), why)
            case .storage(let why): return String(format: s("BACKUP_STORAGE"), why)
            case .noVehicle: return s("BACKUP_NO_VEHICLE")
            case .noModules: return s("BACKUP_NO_MODULES")
            case .captureRunning: return s("BACKUP_RUNNING")
            case .notResumable: return s("BACKUP_NOT_RESUMABLE")
            case .backupNotFound: return s("BACKUP_NOT_FOUND")
            case .otherCarBackup: return s("BACKUP_OTHER_CAR")
            case .otherCarWrite: return s("UNDO_OTHER_CAR")
            case .backupVINDiffers: return s("RESTORE_VIN_DIFFERS")
            case .mismatch(let warnings): return warnings.joined(separator: " ") + " " + s("RESTORE_CONFIRM_MISMATCH")
            case .featureNotFound: return s("FEATURE_NOT_FOUND")
            case .notVAG: return s("FEATURES_VAG_ONLY")
            case .stale: return CodingWrite.Refusal.stale.errorDescription
            case .length(let new, let old): return CodingWrite.Refusal.length(new: new, old: old).errorDescription
            case .nothingToUndo: return s("UNDO_NOTHING")
            case .moduleUnknown(let req): return String(format: s("WRITE_MODULE_UNKNOWN"), req)
            }
        }
    }

    // MARK: - State

    let store: BackupStore
    let approvals: WriteApprovals
    private let log: TrafficLog?
    private let package: DataPackage
    var context: () -> Context = { Context() }
    /// Called while a capture or a batch holds the car, so the live poll can stand back.
    var setBusy: (Bool) -> Void = { _ in }
    /// A verified write changed a module's coding: the scan's copy follows.
    var codingChanged: (_ req: String, _ coding: [UInt8]) -> Void = { _, _ in }

    private(set) var adapter: Elm327Adapter?
    /// Changes with every connection; an approval belongs to one.
    private(set) var connection = 0

    @Published private(set) var journal: WriteJournal
    /// Backups taken on this connection: they open the write gate whatever their age.
    private(set) var connectionBackups: Set<String> = []
    private var autoBackupID: String?
    /// Read from the car on this connection.
    @Published private(set) var values: FeatureEngine.Values = [:]
    @Published private(set) var locked = LockedModules()
    @Published private(set) var capture: CaptureRun?
    @Published private(set) var writing = false
    @Published private(set) var readingFeatures = false
    /// Writes an earlier run of the app began and never closed, for the car that is connected.
    @Published private(set) var interrupted: [WriteJournal.Entry] = []
    /// Bumped when the stored backups change, so a list redraws.
    @Published private(set) var backupsChanged = 0
    private var cancelRequested = false

    struct CaptureRun: Equatable {
        /// `running`, `complete`, `partial`, `cancelled`.
        var state: String
        var backupID: String
        var done: Int
        var total: Int
        var module: String?
        var error: String?
    }

    init(store: BackupStore = BackupStore(), journal: WriteJournal = WriteJournal(), approvals: WriteApprovals = WriteApprovals(),
         log: TrafficLog? = nil, package: DataPackage = .bundled) {
        self.store = store
        self.journal = journal
        self.approvals = approvals
        self.log = log
        self.package = package
    }

    /// The catalogue to use instead of the package's (tests).
    var catalogOverride: FeatureEngine.Catalog?
    private var catalog: FeatureEngine.Catalog { catalogOverride ?? FeatureEngine.catalog("vag", package: package) }

    /// A new connection: nothing of the last one carries over.
    func attach(_ adapter: Elm327Adapter) {
        reset()
        self.adapter = adapter
        connection += 1
    }

    func detach() {
        reset()
        adapter = nil
        connection += 1
    }

    /// Forget everything that belongs to one connection.
    private func reset() {
        approvals.revokeAll()
        connectionBackups = []
        autoBackupID = nil
        values = [:]
        locked.reset()
        capture = nil
        cancelRequested = false
        interrupted = []
    }

    /// Pro mode was switched: off ends every approval, whether it was shown or already running.
    func proModeChanged(on: Bool) { if !on { approvals.revokeAll() } }

    private func note(_ text: String, error: Bool = false) { log?.record(error ? .error : .info, text) }

    private func require() throws -> Elm327Adapter {
        guard let adapter else { throw Problem.notConnected }
        return adapter
    }

    /// Writes a previous run of the app began and never closed (the app was closed, the phone died, the
    /// adapter was pulled): the journal holds the old bytes, the module may hold either. Said once per
    /// connection, when their car — or a car, for entries without a VIN — is connected.
    @discardableResult
    func surfaceInterruptedWrites() -> [WriteJournal.Entry] {
        interrupted = journal.interrupted(vin: context().vin)
        for e in interrupted {
            note("a write to module \(e.req) (DID \(e.did)) was interrupted before it finished: what the module holds now is not known; old value \(e.oldHex)", error: true)
        }
        return interrupted
    }

    // MARK: - The car

    enum InventorySource: Equatable { case scan, backup(Double) }

    /// The car's control units: from this connection's module scan, else from the newest backup this app
    /// read from this car itself. An imported file never says what the car is made of.
    func inventory() -> (modules: [FeatureEngine.Module], source: InventorySource?) {
        let ctx = context()
        if !ctx.scan.isEmpty {
            return (ctx.scan.map { m in
                var coding: String?, codingLocked = false
                switch m.coding {
                case .bytes(let hex): coding = hex
                case .locked: codingLocked = true
                case .unsupported: break
                }
                return FeatureEngine.Module(req: m.req.uppercased(), resp: m.resp.uppercased(), vagAddress: m.vagAddress, name: m.friendlyName,
                                            nameTR: m.friendlyNameTR, partNumber: m.partNumber, systemName: m.systemName, software: m.software,
                                            codingLocked: codingLocked, codingHex: coding)
            }, .scan)
        }
        guard let vid = ctx.vehicleID,
              let newest = store.list(vehicleID: vid).first(where: { $0.modules > 0 && $0.isOwnRead }),
              let doc = store.document(newest.id) else { return ([], nil) }
        return (CarBackup.car(of: doc).modules, .backup(doc.createdAt))
    }

    func car() -> FeatureEngine.Car {
        let ctx = context()
        let found = inventory()
        return FeatureEngine.Car(vin: ctx.vin, modelYear: ctx.modelYear, modules: found.modules, locked: locked.ids, scanned: found.source != nil)
    }

    struct ModuleRef: Equatable {
        var req: String
        var resp: String
        var vagAddress: String?
        var name: String?
        var nameTR: String?
    }

    /// Name and VAG address of a module id, from the inventory (nil fields when unknown).
    func moduleRef(_ req: String, _ resp: String) -> ModuleRef {
        let known = inventory().modules.first { $0.req == req.uppercased() }
        return ModuleRef(req: req.uppercased(), resp: resp.uppercased(), vagAddress: known?.vagAddress, name: known?.name, nameTR: known?.nameTR)
    }

    /// What a module does when a wrong value there is dangerous, in the words of the acknowledgement.
    func safetySystem(_ req: String, vagAddress: String?, name: String?) -> String? {
        let ctx = context()
        if let scanned = ctx.scan.first(where: { $0.req.uppercased() == req.uppercased() }) { return ModuleSafety.critical(scanned) }
        if let known = VAGTools.safetyCritical(req) ?? name.flatMap(ModuleSafety.function(named:)) { return known }
        if let vagAddress, FeatureEngine.safetyAddresses.contains(vagAddress.uppercased()) { return name ?? "safety-relevant control unit" }
        return ctx.isVAG || name != nil ? nil : ModuleSafety.unidentified
    }

    // MARK: - Reads

    /// `22 <did>` to one module. A value the module does not give is recorded as unreadable with the reason;
    /// it is never filled in. Throws only when the link or the adapter fails.
    func readValue(_ req: String, _ resp: String, did: UInt16) async throws -> FeatureEngine.ReadValue {
        try await readValues(req, resp, dids: [did])[0]
    }

    private func readValues(_ req: String, _ resp: String, dids: [UInt16]) async throws -> [FeatureEngine.ReadValue] {
        let a = try require()
        guard await a.fitsBus(req), await a.fitsBus(resp) else {
            return dids.map { _ in .unreadable("this id does not exist on the bus connected") }
        }
        let answers = try await a.scanModule(request: req, reply: resp, reads: dids.map(UDSIdent.request), timeout: 1.5)
        return zip(dids, answers).map { did, replies in Self.classify(replies, did: did, package: package) }
    }

    static func classify(_ replies: [EcuResponse], did: UInt16, package: DataPackage = .bundled) -> FeatureEngine.ReadValue {
        if let data = UDSIdent.data(replies, did: did) { return .bytes(data) }
        let negatives = replies.map(\.payload).filter { $0.count >= 3 && $0[0] == 0x7F }
        if let final = negatives.last(where: { $0[2] != 0x78 }) {
            let name = package.nrc(final[2])?.name ?? "refused"
            return .unreadable(String(format: "refused: NRC %02X (%@)", Int(final[2]), name))
        }
        if !negatives.isEmpty { return .unreadable("no final answer (response pending)") }
        return .unreadable(replies.isEmpty ? "no answer" : "unexpected answer")
    }

    private static func text(_ data: [UInt8]) -> String {
        String(decoding: data.filter { $0 >= 32 && $0 < 127 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    /// Reads one module for a backup: identification, coding and the adaptation DIDs in `dids`.
    private func captureModule(_ m: ModuleRef, dids: [String], coding: Bool, identification: Bool = true) async throws -> CarBackup.Module {
        let ident = identification ? CarBackup.identDIDs : []
        var wanted = (coding ? [CarBackup.codingDID] : []) + dids.map { $0.uppercased() }.filter { $0 != CarBackup.codingDID || !coding }
        var seen = Set<String>()
        wanted = Array(wanted.filter { seen.insert($0).inserted }.prefix(CarBackup.maxValuesPerModule))
        let numbers = ident.map(\.did) + wanted.compactMap { UInt16($0, radix: 16) }
        let got = try await readValues(m.req, m.resp, dids: numbers)
        let now = Date().timeIntervalSince1970
        var module = CarBackup.Module(module: m.req, replyFrom: m.resp, vagAddress: m.vagAddress, name: m.name, readAt: now)
        for (i, entry) in ident.enumerated() { module.identification[entry.key] = .some(got[i].data.map(Self.text)) }
        for (i, did) in wanted.enumerated() where ident.count + i < got.count {
            let value = got[ident.count + i]
            var why: String?
            if case .unreadable(let reason) = value { why = reason }
            module.values.append(CarBackup.Value(kind: CarBackup.kind(did), did: did, hex: value.data.map(CarBackup.spaced), unreadable: why, readAt: now))
        }
        return module
    }

    private func remember(_ module: CarBackup.Module) {
        for v in module.values {
            values[.init(module.module, v.did)] = v.bytes.map { .bytes($0) } ?? .unreadable(v.unreadable ?? "")
        }
    }

    /// The adaptation identifiers a backup reads on a module: those a catalogue feature uses there (VW
    /// group), and those this app has written there before (the journal). Never a range, never a guess.
    private func moduleDIDs(_ req: String, vagAddress: String?) -> [String] {
        let ctx = context()
        var dids = Set<String>()
        if let vagAddress, ctx.isVAG { dids.formUnion(FeatureEngine.stepDIDs(catalog)[vagAddress.uppercased()] ?? []) }
        for e in journal.forModule(req.uppercased()) where e.did.uppercased() != CarBackup.codingDID
            && (e.vin == nil || e.vin?.uppercased() == ctx.vin?.uppercased()) && e.did.count == 4 {
            dids.insert(e.did.uppercased())
        }
        return dids.sorted()
    }

    // MARK: - Backups

    private func autoBackup() throws -> String {
        if let id = autoBackupID, store.createdAt(id) == nil { autoBackupID = nil }   // deleted meanwhile
        if let id = autoBackupID { return id }
        let ctx = context()
        do {
            let id = try store.create(vehicleID: ctx.vehicleID, sessionID: ctx.sessionID, source: "auto", adapter: ctx.adapterName, dataSource: "vehicle",
                                      vin: ctx.vin, packageVersion: package.version, status: "complete", note: "taken before a write")
            autoBackupID = id
            connectionBackups.insert(id)
            backupsChanged += 1
            return id
        } catch { throw Problem.storage(error.localizedDescription) }
    }

    struct BackupRef: Equatable {
        let id: String
        let createdAt: Double?
    }

    /// Makes sure a backup that opens the write gate holds `req` and every identifier in `dids` — reading now
    /// what is missing (reads only). Throws when a value to be replaced cannot be read: without the old
    /// value there is no write.
    func ensureBackup(_ req: String, _ resp: String, dids: [String]) async throws -> BackupRef {
        let ctx = context()
        let req = req.uppercased(), resp = resp.uppercased()
        let ref = moduleRef(req, resp)
        var covering = store.covering(vehicleID: ctx.vehicleID, module: req, connectionBackups: connectionBackups)
        do {
            if covering == nil {
                let wanted = dids.map { $0.uppercased() }
                let module = try await captureModule(ref, dids: moduleDIDs(req, vagAddress: ref.vagAddress) + wanted,
                                                     coding: ctx.isVAG || wanted.contains(CarBackup.codingDID))
                let auto = try autoBackup()
                try store.putModule(auto, module)
                remember(module)
                covering = auto
                backupsChanged += 1
                note("\(req): backed up before a write")
            }
            var seen = Set<String>()
            for did in dids.map({ $0.uppercased() }) where seen.insert(did).inserted {
                if store.covering(vehicleID: ctx.vehicleID, module: req, connectionBackups: connectionBackups, did: did) != nil { continue }
                guard let number = UInt16(did, radix: 16) else { throw Problem.cannotBackUp(did: did, module: req, why: "not an identifier") }
                let value = try await readValue(req, resp, did: number)
                values[.init(req, did)] = value
                guard case .bytes(let data) = value else {
                    var why = ""
                    if case .unreadable(let reason) = value { why = reason }
                    throw Problem.cannotBackUp(did: did, module: req, why: why)
                }
                try store.addValue(try autoBackup(), req: req, resp: resp, vagAddress: ref.vagAddress, name: ref.name, did: did, hex: CarBackup.spaced(data))
                backupsChanged += 1
            }
        } catch let p as Problem {
            throw p
        } catch let e as DBError {
            throw Problem.storage(e.localizedDescription)
        } catch let e as BackupStore.StoreError {
            throw Problem.storage(e.localizedDescription)
        } catch {
            throw Problem.backupFailed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        let holder = dids.first.flatMap { store.covering(vehicleID: ctx.vehicleID, module: req, connectionBackups: connectionBackups, did: $0) } ?? covering
        guard let holder else { throw Problem.noBackup(req) }
        return BackupRef(id: holder, createdAt: store.createdAt(holder))
    }

    /// The backup gate of one write, with the old value just read by the write chain. Returns the id of the
    /// backup that holds the value; throws (nothing is written) when no backup of the module exists for this
    /// car from this connection or the last 24 hours.
    func gate(_ req: String, _ resp: String, did: String, old: [UInt8]) throws -> String {
        let ctx = context()
        let req = req.uppercased(), did = did.uppercased()
        guard store.covering(vehicleID: ctx.vehicleID, module: req, connectionBackups: connectionBackups) != nil else {
            throw Problem.noBackup(req)
        }
        if let holder = store.covering(vehicleID: ctx.vehicleID, module: req, connectionBackups: connectionBackups, did: did) { return holder }
        // The module is backed up, this value was not in it: it is added now, before the write.
        let ref = moduleRef(req, resp)
        let auto = try autoBackup()
        do {
            try store.addValue(auto, req: req, resp: resp, vagAddress: ref.vagAddress, name: ref.name, did: did, hex: CarBackup.spaced(old))
        } catch { throw Problem.storage(error.localizedDescription) }
        guard store.covering(vehicleID: ctx.vehicleID, module: req, connectionBackups: connectionBackups, did: did) != nil else {
            throw Problem.noBackup(req)
        }
        return auto
    }

    func cancelCapture() {
        if capture?.state == "running" { cancelRequested = true }
    }

    /// Back up this car: every module the scan found — identification, coding, the known adaptation values.
    /// Reads only, so no Pro mode. Runs module by module; `cancelCapture` stops it after the module in
    /// flight, and a cancelled or interrupted backup can be resumed (`resume` = its id): the modules it
    /// already holds are not read again.
    @discardableResult
    func captureBackup(resume: String? = nil, note text: String? = nil) async throws -> BackupStore.Summary {
        let a = try require()
        let ctx = context()
        guard let vid = ctx.vehicleID else { throw Problem.noVehicle }
        guard capture?.state != "running" else { throw Problem.captureRunning }
        guard !ctx.busyElsewhere, !writing else { throw Problem.busy }
        let found = inventory().modules
        guard !found.isEmpty else { throw Problem.noModules }
        var done = Set<String>()
        var resumedOwn = false
        let backupID: String
        if let resume {
            guard let doc = store.document(resume) else { throw Problem.backupNotFound }
            guard doc.vehicleID == vid, ["partial", "cancelled", "running"].contains(doc.status ?? ""), doc.isOwnRead else { throw Problem.notResumable }
            done = Set(doc.modules.map(\.module))
            backupID = resume
            resumedOwn = connectionBackups.contains(resume)
            store.finish(backupID, status: "running")
        } else {
            do {
                backupID = try store.create(vehicleID: vid, sessionID: ctx.sessionID, source: "capture", adapter: ctx.adapterName, dataSource: "vehicle",
                                            vin: ctx.vin, packageVersion: package.version, note: text)
            } catch { throw Problem.storage(error.localizedDescription) }
        }
        cancelRequested = false
        capture = CaptureRun(state: "running", backupID: backupID, done: done.count, total: found.count, module: nil, error: nil)
        note("backup started: \(found.count) modules" + (resume != nil ? " (resumed)" : ""))
        setBusy(true)
        // Anything that ends the loop early — a cancel, the adapter, an error nobody expected — leaves the
        // backup "partial"; "complete" is only written after the last module.
        var status = "partial"
        var failure: String?
        var finished = true
        for m in found {
            if done.contains(m.req) { continue }
            if cancelRequested { status = "cancelled"; finished = false; break }
            guard adapter === a else { failure = String(localized: "BACKUP_ADAPTER_GONE"); finished = false; break }
            capture?.module = m.req
            do {
                let module = try await captureModule(ModuleRef(req: m.req, resp: m.resp, vagAddress: m.vagAddress, name: m.name, nameTR: m.nameTR),
                                                     dids: moduleDIDs(m.req, vagAddress: m.vagAddress), coding: ctx.isVAG)
                try store.putModule(backupID, module)
                remember(module)
                done.insert(m.req)
                capture?.done = done.count
            } catch {
                failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                finished = false
                break
            }
        }
        if finished { status = "complete" }
        cancelRequested = false
        store.finish(backupID, status: status)
        setBusy(false)
        capture?.state = status
        capture?.module = nil
        capture?.error = failure
        backupsChanged += 1
        if (resume == nil || resumedOwn) && adapter === a {
            // A backup begun on an earlier connection holds modules read back then: resuming it does not
            // make those "taken on this connection" (the write gate would open on week-old bytes). The
            // 24-hour rule still applies to it through its own date.
            connectionBackups.insert(backupID)
        }
        guard let summary = store.list(vehicleID: vid).first(where: { $0.id == backupID }) else { throw Problem.backupNotFound }
        note("backup \(status): \(summary.modules) modules, \(summary.values) values, \(summary.unreadable) unreadable")
        if status == "partial" { throw Problem.backupFailed(failure ?? "") }
        return summary
    }

    /// What the car holds now for every module and value of `doc` — a backup-shaped document, not stored.
    func nowDocument(_ doc: CarBackup.Document) async throws -> CarBackup.Document {
        let ctx = context()
        var now = CarBackup.Document(createdAt: Date().timeIntervalSince1970, source: "now", vin: ctx.vin, modelYear: ctx.modelYear,
                                     adapter: ctx.adapterName, dataSource: "vehicle", packageVersion: package.version)
        setBusy(true)
        defer { setBusy(false) }
        for m in doc.modules {
            let dids = m.values.map(\.did)
            let module = try await captureModule(ModuleRef(req: m.module, resp: m.replyFrom, vagAddress: m.vagAddress, name: m.name),
                                                 dids: dids, coding: dids.contains(CarBackup.codingDID))
            remember(module)
            now.modules.append(module)
        }
        return now
    }

    /// A backup of the car that is connected, or a refusal.
    private func ownBackup(_ backupID: String) throws -> CarBackup.Document {
        guard let doc = store.document(backupID) else { throw Problem.backupNotFound }
        guard let vid = context().vehicleID, doc.vehicleID == vid else { throw Problem.otherCarBackup }
        return doc
    }

    func diffWithCar(_ backupID: String) async throws -> CarBackup.Diff {
        let doc = try ownBackup(backupID)
        do { return CarBackup.diff(doc, try await nowDocument(doc), catalog: catalog) } catch let p as Problem { throw p } catch {
            throw Problem.backupFailed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func diff(_ a: String, _ b: String) throws -> CarBackup.Diff {
        guard let da = store.document(a), let db = store.document(b) else { throw Problem.backupNotFound }
        return CarBackup.diff(da, db, catalog: catalog)
    }

    /// Files an `automulti.backup` under the vehicle that is connected (`vehicleID` / `vin` given: under
    /// that garage vehicle, without a connection). A file from another car is refused.
    @discardableResult
    func importBackup(_ data: Data, vehicleID: String? = nil, vin: String? = nil) throws -> String {
        let ctx = context()
        guard let vid = vehicleID ?? ctx.vehicleID else { throw Problem.noVehicle }
        let doc = try CarBackup.importFile(data, profileVIN: vehicleID == nil ? ctx.vin : vin)
        let stamp = ISO8601DateFormatter().string(from: Date())
        do {
            let id = try store.add(imported: doc, vehicleID: vid, note: "imported \(stamp)")
            backupsChanged += 1
            return id
        } catch { throw Problem.storage(error.localizedDescription) }
    }

    func exportBackup(_ backupID: String) -> Data? { store.document(backupID)?.exported() }

    func deleteBackup(_ backupID: String) {
        try? store.delete(backupID)
        connectionBackups.remove(backupID)
        backupsChanged += 1
    }

    // MARK: - Features

    func featureRows() -> [FeatureEngine.Row] {
        guard context().isVAG else { return [] }
        let c = car()
        return catalog.features.map { FeatureEngine.evaluate($0, c, values) }
    }

    static let maxFeatureReads = 300

    /// Reads, now, the values the catalogue's features of this car are made of (one `22` each). Read-only.
    func readFeatures(only: String? = nil) async throws {
        _ = try require()
        guard context().isVAG else { return }
        let c = car()
        var order: [FeatureEngine.ValueKey] = []
        var reply: [FeatureEngine.ValueKey: String] = [:]
        for f in catalog.features where (only == nil || f["id"]?.string == only) && FeatureEngine.featureProblems(f).isEmpty {
            // every variant documented for this car: which one fits is decided by what is read (coding length)
            for variant in FeatureEngine.applyingVariants(f, c) where variant["sfd"]?.string != "required" {
                for st in FeatureRef.steps(variant) {
                    guard let module = c.module(FeatureRef.address(st)), !module.codingLocked else { continue }
                    let key = FeatureEngine.ValueKey(module.req, FeatureRef.did(st))
                    if reply[key] == nil { order.append(key) }
                    reply[key] = module.resp
                }
            }
        }
        readingFeatures = true
        setBusy(true)
        defer { readingFeatures = false; setBusy(false) }
        for key in order.prefix(Self.maxFeatureReads) {
            guard let did = UInt16(key.did, radix: 16), let resp = reply[key] else { continue }
            values[key] = try await readValue(key.req, resp, did: did)
        }
    }

    // MARK: - Preparing a write

    struct Change: Equatable, Identifiable {
        let item: WriteApprovals.Item
        let bytes: [CarBackup.ByteChange]
        /// The safety function of the module, when it has one.
        let safety: String?
        let backup: BackupRef
        var id: String { item.req + "/" + item.didText }
    }

    struct Skipped: Equatable, Identifiable {
        enum Why: Equatable { case notInBackup, unreadableNow(String), lengthDiffers(backup: Int, car: Int), same, alreadyOld, changedSince }
        let module: String
        let did: String
        let why: Why
        var id: String { module + "/" + did }
    }

    /// What the confirmation shows: everything that would be written, and the token that makes exactly that
    /// happen, once.
    struct Prepared: Equatable {
        var token: String?
        var expiresAt: Date?
        var kind: WriteApprovals.Kind
        var title: String
        var changes: [Change] = []
        /// The oldest backup that holds one of the values about to be replaced.
        var backup: BackupRef?
        var rollback = false
        /// Nothing to write: the car already holds this.
        var unchanged = false
        var skipped: [Skipped] = []
        var warnings: [String] = []
        var imported = false
        var feature: FeatureEngine.Row?
        var fromState: String?
        var toState: String?
        var risk: String?
        var featureDiffs: [CarBackup.FeatureDiff] = []
    }

    private func requirePro() throws {
        _ = try require()
        let ctx = context()
        guard ctx.proMode else {
            approvals.revokeAll()
            throw Problem.proOff
        }
        guard !ctx.busyElsewhere, !writing, capture?.state != "running" else { throw Problem.busy }
    }

    /// The common second half of preparing a batch: gates, backups, the listed approval, the confirmation.
    private func issue(_ kind: WriteApprovals.Kind, title: String, writes: [FeatureEngine.PlannedWrite], rollback: Bool, acknowledgeSafety: Bool,
                       risk: String? = nil, loginCode: UInt32? = nil, undoOf: [Int: UUID] = [:], base: Prepared) async throws -> Prepared {
        try requirePro()
        let a = try require()
        let ctx = context()
        for w in writes {
            if let refusal = locked.blocks(w.req, loginCodeGiven: loginCode != nil) { throw Problem.locked(w.req, refusal) }
            let system = safetySystem(w.req, vagAddress: w.vagAddress, name: w.moduleName)
            if (system != nil || risk == "high"), !acknowledgeSafety {
                throw Problem.safetyAck(system ?? w.moduleName ?? w.req)
            }
            guard w.new.count == w.old.count else { throw Problem.length(new: w.new.count, old: w.old.count) }
            // 2E + identifier + value: can this adapter send it at all? Said here, before anything is read
            // or confirmed, and checked again by the adapter when the write is made.
            let extended = w.req.contains(":")
            guard await a.fitsBus(w.req), await a.fitsBus(w.resp) else { throw Problem.moduleUnknown(w.req) }
            if !(await a.fitsOneRequest(3 + w.new.count, extended: extended)) {
                throw Problem.adapterCannotSend(length: 3 + w.new.count, limit: Elm327Adapter.singleFrameLimit(extended: extended))
            }
            if w.did == CarBackup.codingDID, ctx.isVAG {
                let problems = VAGTools.codingWriteGuard(vagAddress: w.vagAddress, oldHex: VAGTools.spaced(w.old), newHex: VAGTools.spaced(w.new), vin: ctx.vin)
                if !problems.isEmpty { throw Problem.guardrail(problems) }
            }
        }
        let speed = await a.stationaryNow()
        if speed == .unknown { throw Problem.speedUnknown }
        guard writes.allSatisfy({ speed.allowsWrite(to: $0.req, family: ctx.family) }) else { throw Problem.moving }
        var out = base
        var items: [WriteApprovals.Item] = []
        for (i, w) in writes.enumerated() {
            let backup = try await ensureBackup(w.req, w.resp, dids: [w.did])
            if out.backup == nil || (backup.createdAt ?? 0) < (out.backup?.createdAt ?? 0) { out.backup = backup }
            let label = title + ": " + (w.what.isEmpty ? "\(w.kind) \(w.did)" : w.what.joined(separator: "; "))
            let item = WriteApprovals.Item(req: w.req, resp: w.resp, did: w.didNumber, new: w.new, expectOld: w.old, acknowledgeSafety: acknowledgeSafety,
                                           loginCode: loginCode, label: String(label.prefix(200)), undoOf: undoOf[i], vagAddress: w.vagAddress,
                                           moduleName: w.moduleName, moduleNameTR: w.moduleNameTR, what: w.what)
            items.append(item)
            out.changes.append(Change(item: item, bytes: CodingWrite.diff(w.old, w.new).map { CarBackup.ByteChange(byte: $0.byte, from: $0.from, to: $0.to) },
                                      safety: safetySystem(w.req, vagAddress: w.vagAddress, name: w.moduleName), backup: backup))
        }
        let batch = try approvals.issue(kind, items: items, connection: connection, title: title, rollback: rollback,
                                        featureID: out.feature?.id, targetState: out.toState, backupID: out.backup?.id)
        note("prepared (\(kind.rawValue)): \(title), \(items.count) write(s)")
        out.token = batch.token
        out.expiresAt = batch.expiresAt
        out.kind = kind
        out.title = title
        out.rollback = rollback
        out.risk = risk
        return out
    }

    /// Step 1 of switching a named setting: read every step's value now, work out the writes, check the
    /// gates, back up, and hand out one approval for exactly the listed writes. Nothing is written.
    func prepareFeature(_ id: String, state: String, acknowledgeSafety: Bool = false) async throws -> Prepared {
        guard context().isVAG else { throw Problem.notVAG }
        guard let f = catalog.feature(id) else { throw Problem.featureNotFound }
        try requirePro()
        try await readFeatures(only: id)
        let c = car()
        let before = FeatureEngine.evaluate(f, c, values)
        let writes = try FeatureEngine.planWrites(f, c, values, state: state)
        var row = before
        // A setting that reaches a safety-relevant module is high risk whatever the catalogue entry says.
        let risk = FeatureEngine.risk(f)
        row.risk = risk
        var base = Prepared(kind: .feature, title: before.name, feature: row, fromState: before.state, toState: state, risk: risk)
        if writes.isEmpty {
            base.unchanged = true
            return base
        }
        let title = "\(before.name): \(before.state ?? "?") → \(state)"
        return try await issue(.feature, title: title, writes: writes, rollback: true, acknowledgeSafety: acknowledgeSafety, risk: risk, base: base)
    }

    struct RestoreItem: Hashable {
        let module: String
        let did: String
        init(_ module: String, _ did: String) { self.module = module.uppercased(); self.did = did.uppercased() }
    }

    /// Step 1 of a restore. `items` names what to put back; nil = everything that differs; `featureID` = only
    /// that feature's bits. The car is read now and compared; what is equal, unreadable (on either side) or
    /// of another length is left out and listed under `skipped` — a value of another length is never
    /// restored. A backup whose VIN is not the connected car's is refused. A module whose part number or
    /// software is no longer the backup's, or could not be compared, and a file that does not say which car
    /// it was read from, need `acknowledgeMismatch`. Nothing is written here.
    func prepareRestore(_ backupID: String, items: [RestoreItem]? = nil, featureID: String? = nil, acknowledgeSafety: Bool = false,
                        acknowledgeMismatch: Bool = false) async throws -> Prepared {
        try requirePro()
        let doc = try ownBackup(backupID)
        let imported = !doc.isOwnRead
        let backupVIN = doc.vin?.uppercased().nilIfEmpty, carVIN = context().vin?.uppercased().nilIfEmpty
        if let backupVIN, let carVIN, backupVIN != carVIN { throw Problem.backupVINDiffers }
        let now: CarBackup.Document
        do { now = try await nowDocument(doc) } catch let p as Problem { throw p } catch {
            throw Problem.backupFailed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        let d = CarBackup.diff(doc, now, catalog: catalog)
        let bak = CarBackup.values(of: doc), cur = CarBackup.values(of: now)
        var wanted: Set<RestoreItem>?
        var masks: [RestoreItem: [UInt8]] = [:]
        var title = String(format: String(localized: "RESTORE_TITLE"), Date(timeIntervalSince1970: doc.createdAt).formatted(date: .abbreviated, time: .shortened))
        if let featureID {
            guard let f = catalog.feature(featureID), FeatureEngine.featureProblems(f).isEmpty else { throw Problem.featureNotFound }
            let c = CarBackup.car(of: now)
            guard let variant = FeatureEngine.selectedVariant(f, c, cur) else { throw FeatureEngine.PlanError.notAvailable(.notApplicable) }
            for st in FeatureRef.steps(variant) {
                guard let module = c.module(FeatureRef.address(st)) else { throw FeatureEngine.PlanError.notAvailable(.moduleMissing) }
                let key = RestoreItem(module.req, FeatureRef.did(st))
                let size = cur[.init(key.module, key.did)]?.data?.count ?? 0
                var mask = masks[key] ?? [UInt8](repeating: 0, count: size)
                if let m = FeatureRef.mask(st), let byte = st["byte"]?.integer {   // a field: bits of one byte
                    if byte < size { mask[byte] |= m }
                } else {                                                             // the whole adaptation value
                    mask = [UInt8](repeating: 0xFF, count: size)
                }
                masks[key] = mask
            }
            wanted = Set(masks.keys)
            title = String(format: String(localized: "RESTORE_FEATURE_TITLE"), AppLanguage.pick(f["name"]?.string ?? featureID, f["name_tr"]?.string))
        } else if let items {
            wanted = Set(items)
        }
        var writes: [FeatureEngine.PlannedWrite] = []
        var base = Prepared(kind: .restore, title: title, imported: imported, featureDiffs: d.features)
        var mismatched: [String] = []
        var doubts: [(String, [String])] = []
        for m in doc.modules {
            for v in m.values {
                let key = RestoreItem(m.module, v.did)
                if let wanted, !wanted.contains(key) { continue }
                let vk = FeatureEngine.ValueKey(m.module, v.did)
                guard var new = bak[vk]?.data else { base.skipped.append(Skipped(module: m.module, did: v.did, why: .notInBackup)); continue }
                guard let old = cur[vk]?.data else {
                    var why = ""
                    if case .unreadable(let reason)? = cur[vk] { why = reason }
                    base.skipped.append(Skipped(module: m.module, did: v.did, why: .unreadableNow(why)))
                    continue
                }
                guard old.count == new.count else {
                    base.skipped.append(Skipped(module: m.module, did: v.did, why: .lengthDiffers(backup: new.count, car: old.count)))
                    continue
                }
                if let mask = masks[key], mask.count == old.count {
                    new = zip(zip(old, new), mask).map { ($0.0.0 & ~$0.1) | ($0.0.1 & $0.1) }
                }
                if new == old { base.skipped.append(Skipped(module: m.module, did: v.did, why: .same)); continue }
                let differs = d.modules.first { $0.module == m.module }
                if let changes = differs?.identityChanges, !changes.isEmpty, !mismatched.contains(m.module) {
                    mismatched.append(m.module)
                    base.warnings.append(String(format: String(localized: "RESTORE_WARN_OTHER_UNIT"), m.module,
                                                changes.map { "\($0.key.replacingOccurrences(of: "_", with: " ")) \($0.a) → \($0.b)" }.joined(separator: ", ")))
                }
                // "The same unit" must be something that was compared, not something nobody could check: a
                // part number the car no longer gives out, or a file that never said what it was read from.
                let here = now.module(m.module)
                let unknown = (imported ? ["part_number", "software"] : ["part_number"]).filter { k in
                    let then = m.ident(k)?.nilIfEmpty, present = here?.ident(k)?.nilIfEmpty
                    return (then != nil || imported) && !(then != nil && present != nil)
                }
                if !unknown.isEmpty, !doubts.contains(where: { $0.0 == m.module }) { doubts.append((m.module, unknown)) }
                writes.append(FeatureEngine.PlannedWrite(req: m.module, resp: m.replyFrom, vagAddress: m.vagAddress, moduleName: m.name, moduleNameTR: m.name,
                                                         did: v.did, old: old, new: new, what: [String(localized: "RESTORE_WHAT")]))
            }
        }
        for (module, what) in doubts {
            base.warnings.append(String(format: String(localized: "RESTORE_WARN_UNCOMPARED"), module, what.map { $0.replacingOccurrences(of: "_", with: " ") }.joined(separator: ", ")))
        }
        if imported, !writes.isEmpty, backupVIN == nil || carVIN == nil {
            base.warnings.append(String(localized: backupVIN == nil ? "RESTORE_WARN_NO_VIN_FILE" : "RESTORE_WARN_NO_VIN_CAR"))
        }
        if !base.warnings.isEmpty, !acknowledgeMismatch { throw Problem.mismatch(base.warnings) }
        if imported { base.warnings.insert(String(localized: "RESTORE_WARN_IMPORTED"), at: 0) }
        if writes.isEmpty {
            base.unchanged = true
            return base
        }
        return try await issue(.restore, title: title, writes: writes, rollback: false, acknowledgeSafety: acknowledgeSafety, base: base)
    }

    /// Step 1 of undoing journal entries (one write, or everything one confirmed batch changed), newest
    /// first. Each undo is the journal's ordinary one: the old bytes back, only if the module still holds
    /// what that write put there. A write made on another car is not undone on this one.
    func prepareUndo(_ entries: [WriteJournal.Entry], loginCode: UInt32? = nil, acknowledgeSafety: Bool = false) async throws -> Prepared {
        try requirePro()
        let ctx = context()
        let usable = entries.filter(\.canUndo).sorted { $0.date > $1.date }
        if usable.contains(where: { $0.vin != nil && $0.vin?.uppercased() != ctx.vin?.uppercased() }) { throw Problem.otherCarWrite }
        guard !usable.isEmpty else { throw Problem.nothingToUndo }
        var writes: [FeatureEngine.PlannedWrite] = []
        var undoOf: [Int: UUID] = [:]
        let first = usable.last?.label?.components(separatedBy: ": ").first ?? usable.last.map { "DID \($0.did)" } ?? ""
        var base = Prepared(kind: .undo, title: String(format: String(localized: "UNDO_TITLE"), first))
        for e in usable {
            guard let did = UInt16(e.did, radix: 16), let old = VAGTools.hexBytes(e.oldHex), let new = VAGTools.hexBytes(e.newHex) else { continue }
            let value: FeatureEngine.ReadValue
            do { value = try await readValue(e.req, e.resp, did: did) } catch {
                throw Problem.backupFailed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            values[.init(e.req, e.did)] = value
            switch value {
            case .unreadable(let why): base.skipped.append(Skipped(module: e.req, did: e.did, why: .unreadableNow(why)))
            case .bytes(let data) where data == old: base.skipped.append(Skipped(module: e.req, did: e.did, why: .alreadyOld))
            case .bytes(let data) where data != new: base.skipped.append(Skipped(module: e.req, did: e.did, why: .changedSince))
            case .bytes:
                undoOf[writes.count] = e.id
                let ref = moduleRef(e.req, e.resp)
                writes.append(FeatureEngine.PlannedWrite(req: e.req.uppercased(), resp: e.resp.uppercased(), vagAddress: e.vagAddress ?? ref.vagAddress,
                                                         moduleName: ref.name ?? e.module, moduleNameTR: ref.nameTR ?? e.module, did: e.did.uppercased(),
                                                         old: new, new: old, what: ["undo: \(e.label ?? "DID \(e.did)")"]))
            }
        }
        if writes.isEmpty {
            base.unchanged = true
            return base
        }
        return try await issue(.undo, title: base.title, writes: writes, rollback: false, acknowledgeSafety: acknowledgeSafety,
                               loginCode: writes.count == 1 ? loginCode : nil, undoOf: undoOf, base: base)
    }

    /// Step 1 of a write the user typed in (Module scan › Advanced): the whole new value of one identifier of
    /// one scanned module. `expectOld`: what the screen showed when the user edited it. The only path that
    /// takes a login code, and only the one the user supplies.
    func prepareRaw(req: String, resp: String, did: UInt16, value: [UInt8], expectOld: [UInt8]?, loginCode: UInt32? = nil,
                    acknowledgeSafety: Bool = false) async throws -> Prepared {
        try requirePro()
        let ref = moduleRef(req, resp)
        let didText = String(format: "%04X", Int(did))
        let current: FeatureEngine.ReadValue
        do { current = try await readValue(ref.req, ref.resp, did: did) } catch {
            throw Problem.backupFailed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        values[.init(ref.req, didText)] = current
        guard case .bytes(let old) = current else {
            var why = ""
            if case .unreadable(let reason) = current { why = reason }
            throw Problem.cannotBackUp(did: didText, module: ref.req, why: why)
        }
        if let expectOld, expectOld != old { throw Problem.stale }
        guard value.count == old.count else { throw Problem.length(new: value.count, old: old.count) }
        let title = "\(AppLanguage.pick(ref.name ?? ref.req, ref.nameTR)) · DID \(didText)"
        var base = Prepared(kind: .raw, title: title)
        if value == old {
            base.unchanged = true
            return base
        }
        let write = FeatureEngine.PlannedWrite(req: ref.req, resp: ref.resp, vagAddress: ref.vagAddress, moduleName: ref.name, moduleNameTR: ref.nameTR,
                                               did: didText, old: old, new: value)
        return try await issue(.raw, title: title, writes: [write], rollback: false, acknowledgeSafety: acknowledgeSafety, loginCode: loginCode, base: base)
    }

    // MARK: - Running a batch

    enum Holds: String, Equatable { case old, new, unknown }

    struct Step: Equatable, Identifiable {
        let index: Int
        let req: String
        let did: String
        let label: String
        let old: [UInt8]
        let new: [UInt8]
        var readback: [UInt8]?
        var verified = false
        var journalID: UUID?
        var reason: String?
        var refusal: WriteRefusal?
        /// What the module holds after everything that was done, as far as anybody could read it.
        var holds = Holds.unknown
        /// nil: no put-back was attempted.
        var rolledBack: Bool?
        var rollbackReason: String?
        var id: Int { index }
    }

    enum Outcome: String, Equatable {
        /// Every write read back correctly.
        case applied
        /// Nothing changed: the first write did not happen.
        case failed
        /// A later write failed and everything written before it was put back and verified.
        case rolledBack = "rolled_back"
        /// Some of it is in the car and some is not.
        case partial
        /// Nobody could read what the module holds.
        case unknown
    }

    struct Result: Equatable {
        let batchID: String
        let kind: WriteApprovals.Kind
        let title: String
        let outcome: Outcome
        let steps: [Step]
        let notSent: Int
        let message: String
        var feature: FeatureEngine.Row?
        var ok: Bool { outcome == .applied }
        var canUndo: Bool { outcome == .applied || outcome == .partial }
    }

    private struct WriteOut {
        var verified = false
        var readback: [UInt8]?
        var journalID: UUID?
        var reason: String?
        var refusal: WriteRefusal?
    }

    /// One write of an approved list, through every gate of a single write. `rollback`: the put-back of a
    /// slot already taken (its old bytes, expecting its new bytes). Never throws for what the car or a gate
    /// said: that is in the result. Throws only what the approval itself refuses.
    private func writeListed(_ grant: WriteApprovals.Grant, _ index: Int, batchID: String, rollback: Bool = false, undoOf: UUID? = nil) async -> WriteOut {
        var out = WriteOut()
        func fail(_ error: Error) -> WriteOut {
            out.reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return out
        }
        let item: WriteApprovals.Item
        do {
            if rollback {
                item = try grant.takeRollback(index, connection: connection)
            } else {
                guard grant.batch.items.indices.contains(index) else { return fail(WriteApprovals.Refused.notNext) }
                let listed = grant.batch.items[index]
                item = try grant.take(index, req: listed.req, resp: listed.resp, did: listed.did, new: listed.new, expectOld: listed.expectOld, connection: connection)
            }
        } catch { return fail(error) }
        let ctx = context()
        guard let a = adapter else { return fail(Problem.notConnected) }
        guard ctx.proMode else { return fail(Problem.proOff) }
        let didText = item.didText
        if let refusal = locked.blocks(item.req, loginCodeGiven: item.loginCode != nil, rollbackOf: rollback ? didText : nil) {
            return fail(Problem.locked(item.req, refusal))
        }
        if let system = safetySystem(item.req, vagAddress: item.vagAddress, name: item.moduleName), !item.acknowledgeSafety {
            return fail(Problem.safetyAck(system))
        }
        guard item.new.count == item.expectOld.count else { return fail(Problem.length(new: item.new.count, old: item.expectOld.count)) }
        if didText == CarBackup.codingDID, ctx.isVAG {
            let problems = VAGTools.codingWriteGuard(vagAddress: item.vagAddress, oldHex: VAGTools.spaced(item.expectOld),
                                                     newHex: VAGTools.spaced(item.new), vin: ctx.vin)
            if !problems.isEmpty { return fail(Problem.guardrail(problems)) }
        }
        let extended = item.req.contains(":")
        if !(await a.fitsOneRequest(3 + item.new.count, extended: extended)) {
            return fail(Problem.adapterCannotSend(length: 3 + item.new.count, limit: Elm327Adapter.singleFrameLimit(extended: extended)))
        }
        let entryID = UUID()
        let base = WriteJournal.Entry(id: entryID, vin: ctx.vin, req: item.req, resp: item.resp, module: item.moduleName ?? item.req, did: didText,
                                      oldHex: "", newHex: VAGTools.spaced(item.new), undoOf: rollback ? undoOf : item.undoOf, batchID: batchID,
                                      label: rollback ? "put back: " + item.label : item.label, vagAddress: item.vagAddress)
        var begun: Bool { journal.entries.contains { $0.id == entryID } }
        do {
            let result = try await a.writeDID(
                request: item.req, reply: item.resp, family: ctx.family, did: item.did, value: item.new, expectOld: item.expectOld, loginCode: item.loginCode,
                pro: ctx.proMode, confirmed: true,
                onBackup: { @MainActor old in
                    // The backup gate, on the value the chain just read; then the journal. Either one
                    // failing means the write request is never sent.
                    var e = base
                    e.backupID = try self.gate(item.req, item.resp, did: didText, old: old)
                    e.oldHex = VAGTools.spaced(old)
                    try self.journal.begin(e)
                })
            out.readback = result.readback
            out.verified = result.verified && !result.unchanged
            if begun {
                out.journalID = entryID
                journal.finish(entryID, verified: result.verified, outcome: result.verified ? .verified : .unverified, readback: result.readback)
            }
            if !result.verified { out.reason = String(localized: "WRITE_RESULT_MISMATCH") }
            if result.unchanged { out.reason = String(localized: "WRITE_RESULT_UNCHANGED") }
            if result.verified, !result.unchanged {
                values[.init(item.req, didText)] = .bytes(item.new)
                if didText == CarBackup.codingDID { codingChanged(item.req, item.new) }
            }
            note("\(item.req): DID \(didText) " + (result.unchanged ? "already had this value" : result.verified ? "written and verified" : "written, read-back differs"),
                 error: !(result.verified || result.unchanged))
            return out
        } catch {
            out.reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            var outcome = WriteJournal.Outcome.unverified
            switch error {
            case let refusal as CodingWrite.Refusal:
                switch refusal {
                case .writeRefused(let nrc?):
                    out.refusal = locked.note(item.req, service: 0x2E, nrc: nrc, did: didText)
                    outcome = .refused
                case .sessionRefused(let nrc?): out.refusal = locked.note(item.req, service: 0x10, nrc: nrc, did: didText)
                case .loginRefused(let nrc) where nrc != 0: out.refusal = locked.note(item.req, service: 0x27, nrc: nrc, did: didText)
                case .outcomeUnknown(let readback):
                    out.readback = readback
                    outcome = .unknown
                default: break
                }
            default: break
            }
            if let refusal = out.refusal { out.reason = refusal.message }
            // What the journal says must be what is known: a module that refused did not change, a module
            // that never gave a final answer may have. Neither is recorded as the other.
            if begun {
                out.journalID = entryID
                journal.finish(entryID, verified: false, outcome: outcome, readback: out.readback)
            }
            note("\(item.req): DID \(didText) not written: \(out.reason ?? "")", error: true)
            return out
        }
    }

    private static func step(_ index: Int, _ item: WriteApprovals.Item, _ out: WriteOut) -> Step {
        var s = Step(index: index, req: item.req, did: item.didText, label: item.label, old: item.expectOld, new: item.new)
        s.readback = out.readback
        s.verified = out.verified
        s.journalID = out.journalID
        s.reason = out.reason
        s.refusal = out.refusal
        if out.verified {
            s.holds = .new
        } else if out.journalID == nil || out.readback == item.expectOld || out.refusal != nil {
            s.holds = .old   // refused before or by the module, or the read-back shows the old bytes
        } else if out.readback == item.new {
            s.holds = .new
        } else {
            s.holds = .unknown
        }
        return s
    }

    /// A write whose outcome is not known (the chain ended after the request may have left, or the read-back
    /// got no answer): read the value once more and record what the module really holds. A read only; when
    /// it fails too, the step stays `unknown` and is reported as that. The write is never sent again.
    private func settle(_ item: WriteApprovals.Item, _ step: inout Step) async {
        guard let value = try? await readValue(item.req, item.resp, did: item.did), case .bytes(let data) = value else { return }
        values[.init(item.req, item.didText)] = value
        step.readback = data
        if data == step.old { step.holds = .old } else if data == step.new { step.holds = .new }
        if let id = step.journalID { journal.finish(id, verified: false, outcome: step.holds == .old ? .refused : .unverified, readback: data) }
    }

    /// Step 2: make the listed writes, in order, each through every gate of a single write. The first one
    /// that fails or cannot be verified stops the run. What that write left in the module is then *read* —
    /// never assumed, never sent again — and a feature puts back what was changed: the failed write itself
    /// when the module turns out to hold its new value, then the writes made before it (the listed old
    /// bytes, journalled as undo). The result says, per module, what it holds now.
    func run(_ token: String?) async throws -> Result {
        guard !writing, capture?.state != "running", !context().busyElsewhere else { throw Problem.busy }
        guard context().proMode else {
            approvals.revokeAll()   // Pro mode was switched off: nothing that was approved survives it
            throw Problem.proOff
        }
        let grant = try approvals.consume(token, connection: connection)
        writing = true
        setBusy(true)
        defer {
            grant.close()
            writing = false
            setBusy(false)
        }
        let batch = grant.batch
        let batchID = String(UUID().uuidString.prefix(12)).lowercased()
        var steps: [Step] = []
        var failed: Int?
        for (i, item) in batch.items.enumerated() {
            let out = await writeListed(grant, i, batchID: batchID)
            steps.append(Self.step(i, item, out))
            if !steps[i].verified { failed = i; break }
        }
        if let f = failed, steps[f].holds == .unknown { await settle(batch.items[f], &steps[f]) }
        if let f = failed, let id = steps[f].journalID, steps[f].refusal == nil, steps[f].holds != .unknown,
           journal.entries.first(where: { $0.id == id })?.outcome == .unknown {
            // The chain's own read-back already showed which value is there: the journal says what was read.
            journal.finish(id, verified: false, outcome: steps[f].holds == .old ? .refused : .unverified, readback: steps[f].readback)
        }
        if let f = failed, batch.rollback {
            let first = steps[f].holds == .new ? f : f - 1
            for j in stride(from: first, through: 0, by: -1) {
                let back = await writeListed(grant, j, batchID: batchID, rollback: true, undoOf: steps[j].journalID)
                steps[j].rolledBack = back.verified
                steps[j].rollbackReason = back.reason
                steps[j].holds = back.verified ? .old : .new
            }
        }
        let outcome = Self.outcome(steps, failed: failed, rollback: batch.rollback)
        var result = Result(batchID: batchID, kind: batch.kind, title: batch.title, outcome: outcome, steps: steps,
                            notSent: batch.items.count - steps.count,
                            message: Self.message(outcome, steps: steps, failed: failed, total: batch.items.count, rollback: batch.rollback))
        note("\(batch.kind.rawValue) \(batchID): \(outcome.rawValue)", error: outcome != .applied)
        if let fid = batch.featureID, let f = catalog.feature(fid) { result.feature = FeatureEngine.evaluate(f, car(), values) }
        return result
    }

    static func outcome(_ steps: [Step], failed: Int?, rollback: Bool) -> Outcome {
        guard let failed else { return .applied }
        let bad = steps[failed]
        let stuck = steps.prefix(failed + 1).contains { $0.rolledBack == false }
        if stuck { return .partial }
        if bad.holds == .unknown { return .unknown }   // never "not changed": nobody could read what this module holds
        if bad.holds == .new { return .partial }       // no rollback in this batch: the write landed, unverified at the time
        if bad.rolledBack == true { return .rolledBack }
        if failed == 0 { return .failed }
        return rollback ? .rolledBack : .partial
    }

    static func message(_ outcome: Outcome, steps: [Step], failed: Int?, total: Int, rollback: Bool) -> String {
        func s(_ key: String) -> String { String(localized: String.LocalizationValue(key)) }
        guard let failed else { return String(format: s("BATCH_APPLIED"), total, total) }
        let bad = steps[failed]
        let why = bad.refusal?.message ?? bad.reason ?? s("WRITE_RESULT_MISMATCH")
        let earlier = failed
        let stuck = steps.prefix(failed + 1).filter { $0.rolledBack == false }
        let stopped = String(format: s("BATCH_STOPPED"), failed + 1, total, bad.req, why)
        let putBack = earlier > 0 && rollback && !stuck.contains(where: { $0.index < failed }) ? " " + String(format: s("BATCH_PUT_BACK"), earlier) : ""
        if !stuck.isEmpty {
            var names: [String] = []
            for m in stuck.map(\.req) where !names.contains(m) { names.append(m) }
            return stopped + " " + String(format: s("BATCH_STUCK"), names.joined(separator: ", "))
        }
        switch outcome {
        case .unknown: return stopped + " " + s("BATCH_UNKNOWN") + putBack
        case .partial where bad.holds == .new:
            return stopped + " " + s("BATCH_LANDED") + (earlier > 0 ? " " + String(format: s("BATCH_EARLIER_KEPT"), earlier) : "")
        case .rolledBack where bad.rolledBack == true:
            return String(format: s("BATCH_NOT_CHANGED"), bad.req, why) + " " + s("BATCH_LANDED_PUT_BACK") + putBack
        case .failed: return String(format: s("BATCH_NOT_CHANGED"), bad.req, why) + " " + s("BATCH_HOLDS_OLD")
        case .partial: return stopped + " " + s("BATCH_HOLDS_OLD") + " " + String(format: s("BATCH_EARLIER_KEPT"), earlier)
        default: return String(format: s("BATCH_NOT_CHANGED"), bad.req, why) + " " + s("BATCH_HOLDS_OLD") + putBack
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
