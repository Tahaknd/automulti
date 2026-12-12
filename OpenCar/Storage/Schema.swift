/// The tables, kept column-for-column with the desktop engine and the React Native app.
///
/// Only the tables this app actually writes are here. The names, types and meanings are the shared ones, so
/// an export from this phone lines up with one from the laptop and a later sync service does not have to
/// translate between two designs.
enum Schema {
    /// A column added after a table first shipped. `CREATE TABLE IF NOT EXISTS` does nothing to a table
    /// that is already there, so each of these is added to an existing database when it is opened
    /// (`Database.open`). Additive and nullable only: old rows keep NULL, and an older build that opens the
    /// same file simply does not read the column.
    struct AddedColumn: Equatable {
        let table: String
        let column: String
        let type: String
    }

    static let addedColumns: [AddedColumn] = [
        // The ECU a live sample came from (reply header, "7E8"). The desktop's migration 0004_sample_ecu.
        AddedColumn(table: "telemetry_samples", column: "ecu", type: "TEXT"),
    ]

    /// The `ALTER TABLE` statements an existing database still needs, given the columns each table has.
    static func migrations(existing: [String: Set<String>]) -> [String] {
        addedColumns.compactMap { c in
            guard let columns = existing[c.table], !columns.contains(c.column) else { return nil }
            return "ALTER TABLE \(c.table) ADD COLUMN \(c.column) \(c.type);"
        }
    }

    static let statements: [String] = [
        """
        CREATE TABLE IF NOT EXISTS vehicles (
          id TEXT PRIMARY KEY,
          created_at REAL NOT NULL,
          updated_at REAL NOT NULL,
          is_simulated INTEGER NOT NULL DEFAULT 0,
          nickname TEXT,
          manufacturer TEXT NOT NULL,
          model TEXT NOT NULL,
          model_year INTEGER,
          engine TEXT,
          fuel_type TEXT,
          vin TEXT,
          vin_source TEXT,
          vin_verified_at REAL,
          obd_standard TEXT,
          last_known_mileage_km REAL,
          last_connected_at REAL,
          last_diag_status TEXT,
          notes TEXT
        );
        """,
        "CREATE UNIQUE INDEX IF NOT EXISTS vehicles_vin ON vehicles(vin) WHERE vin IS NOT NULL;",

        """
        CREATE TABLE IF NOT EXISTS diagnostic_sessions (
          id TEXT PRIMARY KEY,
          vehicle_id TEXT NOT NULL REFERENCES vehicles(id) ON DELETE CASCADE,
          started_at REAL NOT NULL,
          ended_at REAL,
          data_source TEXT NOT NULL,
          transport TEXT,
          protocol TEXT,
          adapter_identity TEXT,
          note TEXT
        );
        """,
        "CREATE INDEX IF NOT EXISTS sessions_vehicle ON diagnostic_sessions(vehicle_id, started_at DESC);",

        """
        CREATE TABLE IF NOT EXISTS telemetry_samples (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          session_id TEXT NOT NULL REFERENCES diagnostic_sessions(id) ON DELETE CASCADE,
          signal TEXT NOT NULL,
          ts REAL NOT NULL,
          value REAL,
          latency_ms REAL,
          error TEXT,
          ecu TEXT
        );
        """,
        "CREATE INDEX IF NOT EXISTS samples_session ON telemetry_samples(session_id, signal, ts);",

        """
        CREATE TABLE IF NOT EXISTS dtc_snapshots (
          id TEXT PRIMARY KEY,
          vehicle_id TEXT NOT NULL REFERENCES vehicles(id) ON DELETE CASCADE,
          session_id TEXT REFERENCES diagnostic_sessions(id) ON DELETE SET NULL,
          read_at REAL NOT NULL,
          data_source TEXT NOT NULL,
          kinds TEXT NOT NULL DEFAULT '[]',
          errors TEXT NOT NULL DEFAULT '[]'
        );
        """,

        """
        CREATE TABLE IF NOT EXISTS dtc_records (
          id TEXT PRIMARY KEY,
          snapshot_id TEXT NOT NULL REFERENCES dtc_snapshots(id) ON DELETE CASCADE,
          code TEXT NOT NULL,
          raw TEXT NOT NULL,
          kind TEXT NOT NULL,
          ecu TEXT NOT NULL,
          status_byte INTEGER,
          protocol TEXT NOT NULL
        );
        """,
        "CREATE INDEX IF NOT EXISTS dtc_records_snapshot ON dtc_records(snapshot_id);",

        """
        CREATE TABLE IF NOT EXISTS ecu_snapshots (
          id TEXT PRIMARY KEY,
          vehicle_id TEXT NOT NULL REFERENCES vehicles(id) ON DELETE CASCADE,
          session_id TEXT REFERENCES diagnostic_sessions(id) ON DELETE SET NULL,
          read_at REAL NOT NULL,
          address TEXT NOT NULL,
          name TEXT,
          supported_pids TEXT NOT NULL DEFAULT '[]',
          supported_mids TEXT NOT NULL DEFAULT '[]'
        );
        """,

        // Backups of a car's control units (2026-12-11), the desktop's migration 0005 column for column.
        // New tables only: a database from an older build gains them on open and nothing existing changes.
        """
        CREATE TABLE IF NOT EXISTS vehicle_backups (
          id TEXT PRIMARY KEY,
          vehicle_id TEXT REFERENCES vehicles(id) ON DELETE CASCADE,
          session_id TEXT,
          created_at REAL NOT NULL,
          source TEXT NOT NULL,
          status TEXT NOT NULL,
          adapter TEXT,
          data_source TEXT,
          package_version TEXT,
          vin TEXT,
          note TEXT,
          sha256 TEXT
        );
        """,
        "CREATE INDEX IF NOT EXISTS ix_vehicle_backups_vehicle_id ON vehicle_backups(vehicle_id, created_at DESC);",

        """
        CREATE TABLE IF NOT EXISTS backup_modules (
          id TEXT PRIMARY KEY,
          backup_id TEXT NOT NULL REFERENCES vehicle_backups(id) ON DELETE CASCADE,
          position INTEGER NOT NULL,
          module TEXT NOT NULL,
          reply_from TEXT NOT NULL,
          vag_address TEXT,
          name TEXT,
          identification TEXT NOT NULL DEFAULT '{}',
          read_at REAL NOT NULL,
          UNIQUE (backup_id, module)
        );
        """,
        "CREATE INDEX IF NOT EXISTS ix_backup_modules_backup_id ON backup_modules(backup_id);",

        """
        CREATE TABLE IF NOT EXISTS backup_values (
          id TEXT PRIMARY KEY,
          module_id TEXT NOT NULL REFERENCES backup_modules(id) ON DELETE CASCADE,
          position INTEGER NOT NULL,
          kind TEXT NOT NULL,
          did TEXT NOT NULL,
          value_hex TEXT,
          unreadable TEXT,
          read_at REAL NOT NULL,
          UNIQUE (module_id, did)
        );
        """,
        "CREATE INDEX IF NOT EXISTS ix_backup_values_module_id ON backup_values(module_id);",

        """
        CREATE TABLE IF NOT EXISTS app_settings (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL,
          updated_at REAL NOT NULL
        );
        """,
    ]
}
