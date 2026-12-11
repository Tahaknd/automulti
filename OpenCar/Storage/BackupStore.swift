import Foundation

/// The backups of a car's control units in the database (`vehicle_backups` / `backup_modules` /
/// `backup_values`), and the lookup the write gate uses (`covering`). The desktop's `BackupStore`.
///
/// A backup belongs to one vehicle of the garage and carries when it was taken, with which adapter and with
/// which data package. Its `source` says where the bytes came from: `capture` and `auto` were read from the
/// car by this app; `import` is a file, which can be compared and restored from but never opens the write
/// gate and never says what the car is made of.
final class BackupStore {
    private let db: Database
    private let clock: () -> Double

    init(database: Database = .shared, clock: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
        db = database
        self.clock = clock
    }

    enum StoreError: LocalizedError {
        case notFound
        var errorDescription: String? { String(localized: "BACKUP_NOT_FOUND") }
    }

    struct Summary: Equatable, Identifiable {
        let id: String
        let vehicleID: String?
        let createdAt: Double
        let source: String
        /// `running`, `complete`, `partial` (cut short), `cancelled`.
        let status: String
        let adapter: String?
        let packageVersion: String?
        let note: String?
        let vin: String?
        let modules: Int
        let values: Int
        let unreadable: Int

        var isOwnRead: Bool { CarBackup.gateSources.contains(source) }
        var date: Date { Date(timeIntervalSince1970: createdAt) }
    }

    // MARK: - Writing

    @discardableResult
    func create(vehicleID: String?, sessionID: String?, source: String, adapter: String?, dataSource: String?, vin: String?,
                packageVersion: String?, status: String = "running", note: String? = nil, createdAt: Double? = nil) throws -> String {
        let id = DB.uuid()
        try db.run(
            """
            INSERT INTO vehicle_backups (id, vehicle_id, session_id, created_at, source, status, adapter, data_source,
              package_version, vin, note) VALUES (?,?,?,?,?,?,?,?,?,?,?)
            """,
            [.text(id), DB.text(vehicleID), DB.text(sessionID), .real(createdAt ?? clock()), .text(source), .text(status),
             DB.text(adapter), DB.text(dataSource), DB.text(packageVersion), DB.text(vin?.uppercased()), DB.text(note)])
        seal(id)
        return id
    }

    private func exists(_ id: String) throws -> Bool {
        try db.first("SELECT id FROM vehicle_backups WHERE id = ?", [.text(id)]) != nil
    }

    private func insertModule(_ backupID: String, _ m: CarBackup.Module, position: Int) throws {
        let moduleID = DB.uuid()
        var ident: [String: Any] = [:]
        for (k, v) in m.identification { ident[k] = v ?? NSNull() }
        let json = (try? JSONSerialization.data(withJSONObject: ident, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        try db.run(
            "INSERT INTO backup_modules (id, backup_id, position, module, reply_from, vag_address, name, identification, read_at) VALUES (?,?,?,?,?,?,?,?,?)",
            [.text(moduleID), .text(backupID), .int(Int64(position)), .text(m.module.uppercased()), .text(m.replyFrom.uppercased()),
             DB.text(m.vagAddress), DB.text(m.name), .text(json), .real(m.readAt)])
        for (i, v) in m.values.enumerated() {
            let hex = CarBackup.normHex(v.hex)
            try db.run(
                "INSERT INTO backup_values (id, module_id, position, kind, did, value_hex, unreadable, read_at) VALUES (?,?,?,?,?,?,?,?)",
                [.text(DB.uuid()), .text(moduleID), .int(Int64(i)), .text(v.kind), .text(v.did.uppercased()), DB.text(hex),
                 DB.text(hex == nil ? v.unreadable : nil), .real(v.readAt ?? m.readAt)])
        }
    }

    /// Adds one captured module (or replaces it: a resumed capture reads an interrupted module again).
    func putModule(_ backupID: String, _ module: CarBackup.Module) throws {
        guard try exists(backupID) else { throw StoreError.notFound }
        let req = module.module.uppercased()
        var position = try db.first("SELECT COUNT(*) AS n FROM backup_modules WHERE backup_id = ?", [.text(backupID)])?["n"]?.intValue.map(Int.init) ?? 0
        if let old = try db.first("SELECT id, position FROM backup_modules WHERE backup_id = ? AND module = ?", [.text(backupID), .text(req)]),
           let oldID = old["id"]?.stringValue {
            position = old["position"]?.intValue.map(Int.init) ?? position
            try db.run("DELETE FROM backup_values WHERE module_id = ?", [.text(oldID)])
            try db.run("DELETE FROM backup_modules WHERE id = ?", [.text(oldID)])
        }
        try insertModule(backupID, module, position: position)
        seal(backupID)
    }

    /// Adds one value read just now to a backup (the module row is made when missing). An existing readable
    /// value is kept: the backup holds what was there first.
    func addValue(_ backupID: String, req: String, resp: String, vagAddress: String?, name: String?, did: String, hex: String?,
                  unreadable: String? = nil) throws {
        guard try exists(backupID) else { throw StoreError.notFound }
        let module = req.uppercased(), id = did.uppercased(), now = clock()
        var moduleID = try db.first("SELECT id FROM backup_modules WHERE backup_id = ? AND module = ?", [.text(backupID), .text(module)])?["id"]?.stringValue
        if moduleID == nil {
            let n = try db.first("SELECT COUNT(*) AS n FROM backup_modules WHERE backup_id = ?", [.text(backupID)])?["n"]?.intValue ?? 0
            let new = DB.uuid()
            try db.run(
                "INSERT INTO backup_modules (id, backup_id, position, module, reply_from, vag_address, name, identification, read_at) VALUES (?,?,?,?,?,?,?,?,?)",
                [.text(new), .text(backupID), .int(n), .text(module), .text(resp.uppercased()), DB.text(vagAddress), DB.text(name), .text("{}"), .real(now)])
            moduleID = new
        }
        guard let moduleID else { return }
        let value = CarBackup.normHex(hex)
        if let row = try db.first("SELECT id, value_hex FROM backup_values WHERE module_id = ? AND did = ?", [.text(moduleID), .text(id)]) {
            if row["value_hex"]?.stringValue == nil, let value, let rowID = row["id"]?.stringValue {
                try db.run("UPDATE backup_values SET value_hex = ?, unreadable = NULL, read_at = ? WHERE id = ?", [.text(value), .real(now), .text(rowID)])
            }
        } else {
            let n = try db.first("SELECT COUNT(*) AS n FROM backup_values WHERE module_id = ?", [.text(moduleID)])?["n"]?.intValue ?? 0
            try db.run(
                "INSERT INTO backup_values (id, module_id, position, kind, did, value_hex, unreadable, read_at) VALUES (?,?,?,?,?,?,?,?)",
                [.text(DB.uuid()), .text(moduleID), .int(n), .text(CarBackup.kind(id)), .text(id), DB.text(value),
                 DB.text(value == nil ? unreadable : nil), .real(now)])
        }
        seal(backupID)
    }

    func finish(_ backupID: String, status: String) {
        try? db.run("UPDATE vehicle_backups SET status = ? WHERE id = ?", [.text(status), .text(backupID)])
        seal(backupID)
    }

    private func seal(_ backupID: String) {
        guard let doc = document(backupID) else { return }
        try? db.run("UPDATE vehicle_backups SET sha256 = ? WHERE id = ?", [.text(doc.sha256), .text(backupID)])
    }

    func delete(_ backupID: String) throws {
        guard try exists(backupID) else { throw StoreError.notFound }
        // Written out, not left to ON DELETE CASCADE alone: the rows go whether or not foreign keys are on.
        try db.run("DELETE FROM backup_values WHERE module_id IN (SELECT id FROM backup_modules WHERE backup_id = ?)", [.text(backupID)])
        try db.run("DELETE FROM backup_modules WHERE backup_id = ?", [.text(backupID)])
        try db.run("DELETE FROM vehicle_backups WHERE id = ?", [.text(backupID)])
    }

    /// Files an imported document (already checked by `CarBackup.importFile`) under a vehicle.
    @discardableResult
    func add(imported doc: CarBackup.Document, vehicleID: String, note: String?) throws -> String {
        let id = try create(vehicleID: vehicleID, sessionID: nil, source: "import", adapter: doc.adapter, dataSource: doc.dataSource,
                            vin: doc.vin, packageVersion: doc.packageVersion, status: "complete", note: note, createdAt: doc.createdAt)
        for (i, m) in doc.modules.enumerated() { try insertModule(id, m, position: i) }
        seal(id)
        return id
    }

    // MARK: - Reading

    /// The backup as a document, with its database fields.
    func document(_ backupID: String) -> CarBackup.Document? {
        guard let b = try? db.first("SELECT * FROM vehicle_backups WHERE id = ?", [.text(backupID)]) else { return nil }
        let vehicleID = b["vehicle_id"]?.stringValue
        let vehicle = vehicleID.flatMap { try? db.first("SELECT manufacturer, model, model_year FROM vehicles WHERE id = ?", [.text($0)]) }
        func text(_ row: DBRow?, _ key: String) -> String? { row?[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        var doc = CarBackup.Document(
            createdAt: b["created_at"]?.doubleValue ?? 0, source: b["source"]?.stringValue ?? "capture", vin: b["vin"]?.stringValue,
            manufacturer: text(vehicle, "manufacturer"), model: text(vehicle, "model"), modelYear: vehicle?["model_year"]?.intValue.map(Int.init),
            adapter: b["adapter"]?.stringValue, dataSource: b["data_source"]?.stringValue, packageVersion: b["package_version"]?.stringValue,
            id: backupID, vehicleID: vehicleID, status: b["status"]?.stringValue, note: b["note"]?.stringValue)
        let modules = (try? db.query("SELECT * FROM backup_modules WHERE backup_id = ? ORDER BY position", [.text(backupID)])) ?? []
        for m in modules {
            guard let moduleID = m["id"]?.stringValue else { continue }
            var ident: [String: String?] = [:]
            if let raw = m["identification"]?.stringValue, let parsed = try? JSONValue.parse(raw) {
                for (k, v) in parsed.object?.pairs ?? [] { ident[k] = .some(v.string) }
            }
            let values = ((try? db.query("SELECT * FROM backup_values WHERE module_id = ? ORDER BY position", [.text(moduleID)])) ?? []).map { v in
                CarBackup.Value(kind: v["kind"]?.stringValue ?? "adaptation", did: v["did"]?.stringValue ?? "", hex: v["value_hex"]?.stringValue,
                                unreadable: v["unreadable"]?.stringValue, readAt: v["read_at"]?.doubleValue)
            }
            doc.modules.append(CarBackup.Module(module: m["module"]?.stringValue ?? "", replyFrom: m["reply_from"]?.stringValue ?? "",
                                                vagAddress: m["vag_address"]?.stringValue, name: m["name"]?.stringValue,
                                                readAt: m["read_at"]?.doubleValue ?? 0, identification: ident, values: values))
        }
        return doc
    }

    /// Newest first. `vehicleID` nil: every backup on the phone.
    func list(vehicleID: String?) -> [Summary] {
        let sql = """
            SELECT b.*, (SELECT COUNT(*) FROM backup_modules m WHERE m.backup_id = b.id) AS modules,
              (SELECT COUNT(*) FROM backup_values v JOIN backup_modules m ON v.module_id = m.id WHERE m.backup_id = b.id AND v.value_hex IS NOT NULL) AS readable,
              (SELECT COUNT(*) FROM backup_values v JOIN backup_modules m ON v.module_id = m.id WHERE m.backup_id = b.id AND v.value_hex IS NULL) AS unread
            FROM vehicle_backups b \(vehicleID == nil ? "" : "WHERE b.vehicle_id = ?") ORDER BY b.created_at DESC
            """
        let rows = (try? db.query(sql, vehicleID.map { [.text($0)] } ?? [])) ?? []
        return rows.compactMap { r in
            guard let id = r["id"]?.stringValue else { return nil }
            return Summary(id: id, vehicleID: r["vehicle_id"]?.stringValue, createdAt: r["created_at"]?.doubleValue ?? 0,
                           source: r["source"]?.stringValue ?? "", status: r["status"]?.stringValue ?? "", adapter: r["adapter"]?.stringValue,
                           packageVersion: r["package_version"]?.stringValue, note: r["note"]?.stringValue, vin: r["vin"]?.stringValue,
                           modules: Int(r["modules"]?.intValue ?? 0), values: Int(r["readable"]?.intValue ?? 0), unreadable: Int(r["unread"]?.intValue ?? 0))
        }
    }

    func createdAt(_ backupID: String) -> Double? {
        (try? db.first("SELECT created_at FROM vehicle_backups WHERE id = ?", [.text(backupID)]))?["created_at"]?.doubleValue
    }

    // MARK: - The write gate

    /// The newest backup that lets a write to `module` through: it holds that module and was read from the
    /// car by this app — on this connection (`connectionBackups`), or for this vehicle within the last
    /// 24 hours. With `did`: one that also holds that value, readable. An imported file never counts.
    func covering(vehicleID: String?, module: String, connectionBackups: Set<String>, did: String? = nil) -> String? {
        let rows = (try? db.query(
            """
            SELECT b.id, b.vehicle_id, b.created_at, m.id AS module_id FROM vehicle_backups b
            JOIN backup_modules m ON m.backup_id = b.id
            WHERE m.module = ? AND b.source IN ('capture', 'auto') ORDER BY b.created_at DESC
            """, [.text(module.uppercased())])) ?? []
        let cutoff = clock() - CarBackup.gateMaxAge
        for r in rows {
            guard let id = r["id"]?.stringValue, let moduleID = r["module_id"]?.stringValue else { continue }
            let recent = vehicleID != nil && r["vehicle_id"]?.stringValue == vehicleID && (r["created_at"]?.doubleValue ?? 0) >= cutoff
            guard connectionBackups.contains(id) || recent else { continue }
            guard let did else { return id }
            if (try? db.first("SELECT id FROM backup_values WHERE module_id = ? AND did = ? AND value_hex IS NOT NULL",
                              [.text(moduleID), .text(did.uppercased())])) != nil { return id }
        }
        return nil
    }
}
