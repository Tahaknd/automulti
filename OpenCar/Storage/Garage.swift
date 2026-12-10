/// Vehicles, recognised rather than entered.
///
/// Nobody types a car into this app. When a connection succeeds the vehicle has already told us who it is,
/// and that is what gets stored: the VIN it reported, the fuel type it reported, the standard it conforms
/// to. Connect to the same car again and the same record is found, so sessions accumulate against one
/// vehicle instead of creating a new one each time.
///
/// A car that will not give a VIN is still recognised, by the set of ECUs and PIDs it answers with. That
/// fingerprint is not an identity in any formal sense — two identical cars would collide — so it is kept in
/// `app_settings` rather than pretending to be a VIN.
import Foundation

struct VehicleRecord: Identifiable, Equatable {
    let id: String
    var nickname: String?
    var manufacturer: String
    var model: String
    var modelYear: Int?
    var fuelType: String?
    var vin: String?
    var vinSource: String?
    var obdStandard: String?
    var lastConnectedAt: Double?
    var createdAt: Double

    /// What to call it on screen.
    ///
    /// A VIN is an identifier, not a name: seventeen characters tell the owner nothing at a glance. So the
    /// name is the best thing actually known — what the owner called it, else the manufacturer the VIN's
    /// WMI names, else a short tag. The VIN itself belongs in the detail, where it can be read carefully.
    ///
    /// The model is deliberately not invented. OBD does not carry it, so the only honest way for "Duster"
    /// to appear here is for the owner to type it.
    var title: String {
        if let n = nickname, !n.isEmpty { return n }
        var parts = [manufacturer, model].filter { !$0.isEmpty }
        if let y = modelYear, !parts.isEmpty { parts.append(String(y)) }
        if !parts.isEmpty { return parts.joined(separator: " ") }
        return "\(String(localized: "VEHICLE_FALLBACK_NAME")) \(shortTag)"
    }

    /// Four characters that distinguish this car from the next one in the list: the end of the VIN where
    /// there is one, otherwise the start of the record's own id.
    var shortTag: String {
        if let vin, vin.count >= 4 { return String(vin.suffix(4)) }
        return String(id.prefix(4))
    }

    /// Shown under the name: what it is, as far as the vehicle said.
    var subtitleFacts: [String] {
        var out: [String] = []
        if !manufacturer.isEmpty, nickname != nil { out.append(manufacturer) }
        if let f = fuelType { out.append(String(localized: String.LocalizationValue(f))) }
        if vin != nil { out.append(String(localized: "vin read")) }
        return out
    }
}

enum Garage {
    // MARK: - Recognition

    /// Finds the vehicle this connection belongs to, or records it for the first time.
    /// Returns the record and whether it had been seen before.
    @discardableResult
    static func recognise(
        vin: String?,
        facts: VehicleIdentity,
        ecus: [String],
        pids: Set<UInt8>,
        simulated: Bool = false
    ) throws -> (record: VehicleRecord, isNew: Bool) {
        let db = Database.shared

        if let vin, let row = try db.first("SELECT * FROM vehicles WHERE vin = ?", [.text(vin)]) {
            let record = map(row)
            try touch(record.id, facts: facts)
            return (try get(record.id) ?? record, false)
        }

        let print = fingerprint(ecus: ecus, pids: pids)
        if vin == nil,
           let row = try db.first("SELECT value FROM app_settings WHERE key = ?", [.text(print)]),
           let id = row["value"]?.stringValue,
           let existing = try get(id) {
            try touch(existing.id, facts: facts)
            return (try get(existing.id) ?? existing, false)
        }

        let id = DB.uuid()
        let now = DB.now()
        try db.run(
            """
            INSERT INTO vehicles (id, created_at, updated_at, is_simulated, manufacturer, model,
              model_year, fuel_type, vin, vin_source, vin_verified_at, obd_standard, last_connected_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
            """,
            [
                .text(id), .real(now), .real(now), DB.bool(simulated),
                // Only a manufacturer the WMI actually names (a region is not a manufacturer), and the model
                // year only where the maker always codes it in position 10 (BMW, VW group); elsewhere the VIN
                // cycle gives a candidate, not a fact.
                .text(facts.vinFacts?.manufacturer ?? ""),
                .text(""),
                VehicleID.statedModelYear(vin).map { .int(Int64($0)) } ?? .null,
                DB.text(facts.fuelType?.label),
                DB.text(vin),
                DB.text(vin == nil ? nil : "read"),
                DB.real(vin == nil ? nil : now),
                DB.text(facts.obdStandard),
                .real(now),
            ])

        if vin == nil {
            try db.run(
                "INSERT OR REPLACE INTO app_settings (key, value, updated_at) VALUES (?,?,?)",
                [.text(print), .text(id), .real(now)])
        }
        return (try get(id)!, true)
    }

    /// A car that gives no VIN is still the same car: the ECUs that answer and the PIDs they support are
    /// stable for a given model and engine. Good enough to group sessions, not good enough to be an identity.
    private static func fingerprint(ecus: [String], pids: Set<UInt8>) -> String {
        let e = ecus.sorted().joined(separator: ",")
        let p = pids.sorted().map { String($0, radix: 16) }.joined(separator: ",")
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in Array("\(e)|\(p)".utf8) {
            hash = (hash ^ UInt64(byte)) &* 0x1000_0000_01b3
        }
        return "fingerprint:" + String(hash, radix: 16)
    }

    /// Fills in anything the vehicle reported that we did not have before. Never overwrites a value with
    /// nothing: a car that stayed silent this time does not erase what it said last time.
    private static func touch(_ id: String, facts: VehicleIdentity) throws {
        try Database.shared.run(
            """
            UPDATE vehicles SET
              last_connected_at = ?, updated_at = ?,
              fuel_type = COALESCE(?, fuel_type),
              obd_standard = COALESCE(?, obd_standard),
              manufacturer = CASE WHEN manufacturer = '' THEN COALESCE(?, '') ELSE manufacturer END,
              model_year = COALESCE(model_year, ?)
            WHERE id = ?
            """,
            [
                .real(DB.now()), .real(DB.now()),
                DB.text(facts.fuelType?.label),
                DB.text(facts.obdStandard),
                DB.text(facts.vinFacts?.manufacturer),
                VehicleID.statedModelYear(facts.vin).map { .int(Int64($0)) } ?? .null,
                .text(id),
            ])
    }

    // MARK: - Reading back

    static func get(_ id: String) throws -> VehicleRecord? {
        try Database.shared.first("SELECT * FROM vehicles WHERE id = ?", [.text(id)]).map(map)
    }

    static func all() throws -> [VehicleRecord] {
        try Database.shared
            .query("SELECT * FROM vehicles ORDER BY last_connected_at DESC NULLS LAST, created_at DESC")
            .map(map)
    }

    static func rename(_ id: String, to nickname: String) throws {
        try Database.shared.run(
            "UPDATE vehicles SET nickname = ?, updated_at = ? WHERE id = ?",
            [DB.text(nickname.isEmpty ? nil : nickname), .real(DB.now()), .text(id)])
    }

    private static func map(_ r: DBRow) -> VehicleRecord {
        VehicleRecord(
            id: r["id"]?.stringValue ?? "",
            nickname: r["nickname"]?.stringValue,
            manufacturer: r["manufacturer"]?.stringValue ?? "",
            model: r["model"]?.stringValue ?? "",
            modelYear: r["model_year"]?.intValue.map(Int.init),
            fuelType: r["fuel_type"]?.stringValue,
            vin: r["vin"]?.stringValue,
            vinSource: r["vin_source"]?.stringValue,
            obdStandard: r["obd_standard"]?.stringValue,
            lastConnectedAt: r["last_connected_at"]?.doubleValue,
            createdAt: r["created_at"]?.doubleValue ?? 0)
    }
}
