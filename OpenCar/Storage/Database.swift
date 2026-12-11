/// A thin SQLite layer, on the system library so the app carries no dependency.
///
/// The schema is the one the desktop engine and the React Native app already use, column for column, so a
/// vehicle, a session or a fault code means the same thing in all three. That parity is the point: a
/// reading taken on the phone has to be comparable with one taken on the laptop.
///
/// Everything is local to this phone. Identifiers are UUID strings and every row carries a timestamp, so a
/// sync service can be added later without rewriting what is already stored.
import Foundation
import SQLite3

/// SQLite keeps a pointer to text we hand it; this tells it to copy instead.
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum DBError: LocalizedError {
    case open(String)
    case query(String)

    var errorDescription: String? {
        switch self {
        case .open(let m): return "could not open the database: \(m)"
        case .query(let m): return "database error: \(m)"
        }
    }
}

/// One value going into, or coming out of, a statement.
enum DBValue {
    case null
    case int(Int64)
    case real(Double)
    case text(String)

    var intValue: Int64? { if case .int(let v) = self { return v }; return nil }
    var doubleValue: Double? {
        switch self {
        case .real(let v): return v
        case .int(let v): return Double(v)
        default: return nil
        }
    }
    var stringValue: String? { if case .text(let v) = self { return v }; return nil }
    var boolValue: Bool { (intValue ?? 0) != 0 }
}

typealias DBRow = [String: DBValue]

final class Database {
    static let shared = Database()

    private var handle: OpaquePointer?
    /// SQLite is not thread-safe the way it is used here, and the poll loop writes while the UI reads.
    private let lock = NSLock()

    /// Nil for the app's own database in its documents folder; a test opens one somewhere else.
    private let customPath: String?

    init(path: String? = nil) { customPath = path }

    var path: String {
        if let customPath { return customPath }
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("opencar.db").path
    }

    func open() throws {
        lock.lock()
        defer { lock.unlock() }
        guard handle == nil else { return }
        var h: OpaquePointer?
        guard sqlite3_open(path, &h) == SQLITE_OK, let h else {
            throw DBError.open(String(cString: sqlite3_errmsg(h)))
        }
        handle = h
        do {
            // WAL survives a crash mid-session better than the default journal, which matters when the phone is
            // in a car and the app can be killed at any moment.
            try execUnlocked("PRAGMA journal_mode=WAL;")
            try execUnlocked("PRAGMA foreign_keys=ON;")
            for statement in Schema.statements {
                try execUnlocked(statement)
            }
            // Columns added since a table first shipped (see `Schema.addedColumns`).
            var existing: [String: Set<String>] = [:]
            for table in Set(Schema.addedColumns.map(\.table)) { existing[table] = try columnsUnlocked(of: table) }
            for statement in Schema.migrations(existing: existing) {
                try execUnlocked(statement)
            }
        } catch {
            // Not left half open: a later `open()` would return at once as if the schema were in place,
            // and every insert that names a column the migration did not add would fail unseen. Closed,
            // the next `open()` tries the whole thing again (every statement is safe to repeat).
            sqlite3_close(h)
            handle = nil
            throw error
        }
    }

    /// The column names of a table, from `PRAGMA table_info`. Caller holds the lock.
    private func columnsUnlocked(of table: String) throws -> Set<String> {
        guard let handle else { throw DBError.query("the database is not open") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK else {
            throw DBError.query(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(stmt) }
        var out = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = sqlite3_column_text(stmt, 1) { out.insert(String(cString: name)) }
        }
        return out
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        if let handle { sqlite3_close(handle) }
        handle = nil
    }

    private func execUnlocked(_ sql: String) throws {
        guard let handle else { throw DBError.query("the database is not open") }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &err) != SQLITE_OK {
            let message = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw DBError.query(message)
        }
    }

    /// Runs a statement that returns nothing.
    @discardableResult
    func run(_ sql: String, _ params: [DBValue] = []) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw DBError.query(String(cString: sqlite3_errmsg(handle)))
        }
        return Int(sqlite3_changes(handle))
    }

    func query(_ sql: String, _ params: [DBValue] = []) throws -> [DBRow] {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }

        var rows: [DBRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            var row: DBRow = [:]
            for i in 0..<sqlite3_column_count(stmt) {
                let name = String(cString: sqlite3_column_name(stmt, i))
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: row[name] = .int(sqlite3_column_int64(stmt, i))
                case SQLITE_FLOAT: row[name] = .real(sqlite3_column_double(stmt, i))
                case SQLITE_TEXT: row[name] = .text(String(cString: sqlite3_column_text(stmt, i)))
                default: row[name] = .null
                }
            }
            rows.append(row)
        }
        return rows
    }

    func first(_ sql: String, _ params: [DBValue] = []) throws -> DBRow? {
        try query(sql, params).first
    }

    private func prepare(_ sql: String, _ params: [DBValue]) throws -> OpaquePointer? {
        guard let handle else { throw DBError.query("the database is not open") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DBError.query("\(String(cString: sqlite3_errmsg(handle))) — in: \(sql)")
        }
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            switch p {
            case .null: sqlite3_bind_null(stmt, idx)
            case .int(let v): sqlite3_bind_int64(stmt, idx, v)
            case .real(let v): sqlite3_bind_double(stmt, idx, v)
            case .text(let v): sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT)
            }
        }
        return stmt
    }
}

// MARK: - Small helpers used across the stores

enum DB {
    static func now() -> Double { Date().timeIntervalSince1970 }
    static func uuid() -> String { UUID().uuidString }

    static func text(_ s: String?) -> DBValue { s.map { .text($0) } ?? .null }
    static func real(_ d: Double?) -> DBValue { d.map { .real($0) } ?? .null }
    static func int(_ i: Int?) -> DBValue { i.map { .int(Int64($0)) } ?? .null }
    static func bool(_ b: Bool) -> DBValue { .int(b ? 1 : 0) }
}
