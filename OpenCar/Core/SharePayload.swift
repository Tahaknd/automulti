/// One session as it is sent to AutoMulti when the person has chosen to share: schema 1 of the contract in
/// the website repository's `docs/data-sharing.md`, which is the single source of truth for every field
/// name here. Change it there first.
///
/// Keys are spelled out rather than derived with `convertToSnakeCase`, because that strategy turns
/// `calibrationIDs` into `calibration_i_ds` and the server would quietly store it as an unknown field.
/// Absent values are written as `null` rather than left out, the way the contract shows them, so "the car
/// did not say" is visibly different from "this client does not know the field".
///
/// Pure: building, trimming and encoding need nothing but Foundation. Reading the database and the
/// redaction of the traffic happen before a value of this type exists.
import Foundation

struct SharePayload: Codable, Equatable {
    var schema = 1
    /// The version of the sharing contract this body follows. v2 (2026-12-11) adds the parts below — backups,
    /// the write journal, the raw capture blob and the connection log — and the partial-VIN token rule. The
    /// server stores unknown fields, so a v2 body is accepted unchanged by an API that has not deployed v2:
    /// nothing in these parts sends a VIN serial in clear, so there is no capability check (see
    /// `docs/data-sharing.md`, "Paylaşım v2").
    ///
    /// v3 (2026-12-12): `record`/`attempt` (contact that never became a session), `dtc_reads`, `end_reason`.
    ///
    /// v4 (2026-12-19): `readings` (what was read and decoded in the session) and `traffic_parts`, the count
    /// of full-traffic parts that follow the body as `PUT /v1/sessions/{id}/traffic/{n}`. Unlike v2 and v3
    /// this number is load-bearing: the parts are a second request, so a server that gates them on the
    /// version would take the body and silently drop the traffic if this still said 3.
    ///
    /// Optional so a payload queued by an earlier version of the app still decodes and is sent.
    var shareVersion: Int? = 4
    /// "session", or "attempt" for contact that never became one: a connection that failed or was given up.
    var record: String? = "session"
    var attempt: Attempt? = nil
    /// Set when samples, traffic or the capture were cut to fit the server's limits.
    var truncated = false
    var installID: String
    var sessionID: String
    var client: Client
    var session: Session
    var adapter: Adapter
    var vehicle: Vehicle
    var ecus: [ECU]
    var capabilities: [Capability]
    var dtcs: [DTC]
    var samples: [Sample]
    var events: [Event]
    var traffic: [TrafficLine]
    /// VAG module-scan results — present only when a scan ran in this session (see `docs/data-sharing.md`).
    /// Optional, so a session without a scan omits the key entirely rather than sending `null` or `[]`.
    var modules: [Module]? = nil

    // MARK: - Share v2 parts (all optional: omitted when absent, never `null`)

    /// Every coding/adaptation backup this app read from the car in this session (never imported files, never
    /// the owner's note). See `docs/data-sharing.md` §3.
    var backups: [Backup]? = nil
    /// Every Pro-mode write made in this session: module, DID, old/new/read-back bytes, outcome and NRC. Never
    /// the user's label.
    var writes: [Write]? = nil
    /// One record per confirmed listed batch (a feature change, a restore, an undo) made this session.
    var writeBatches: [WriteBatch]? = nil
    /// The raw adapter traffic, every line kind, packed (gzip + base64) and capped. Serial and local
    /// identifiers already removed per line before packing.
    var capture: CaptureBlob? = nil
    /// The session's own notes and connection events (info / error lines), addresses and names scrubbed.
    var connectionLog: [LogLine]? = nil
    /// Every fault-code read of the session with the kinds that answered, so "no codes" and "no answer" differ.
    var dtcReads: [DTCRead]? = nil
    /// v4: values read and decoded in this session (clutch health, brand-module reads, module scan).
    var readings: [Reading]? = nil
    /// v4: how many parts of the full traffic follow (`PUT /v1/sessions/{id}/traffic/{n}`).
    var trafficParts: Int? = nil

    struct Attempt: Codable, Equatable {
        var event: String
        var detail: String?
    }

    struct DTCRead: Codable, Equatable {
        var readAt: String
        var kinds: [String]
        var errors: [String]

        enum CodingKeys: String, CodingKey {
            case kinds, errors
            case readAt = "read_at"
        }
    }

    enum CodingKeys: String, CodingKey {
        case schema, truncated
        case shareVersion = "share_version"
        case installID = "install_id"
        case sessionID = "session_id"
        case client, session, adapter, vehicle, ecus, capabilities, dtcs, samples, events, traffic, modules
        case backups, writes, capture, record, attempt, readings
        case trafficParts = "traffic_parts"
        case dtcReads = "dtc_reads"
        case writeBatches = "write_batches"
        case connectionLog = "connection_log"
    }

    struct Client: Codable, Equatable {
        var app = "ios"
        var appVersion: String
        var os = "iOS"
        var osVersion: String
        var locale: String?

        enum CodingKeys: String, CodingKey {
            case app, os, locale
            case appVersion = "app_version"
            case osVersion = "os_version"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(app, forKey: .app)
            try c.encode(appVersion, forKey: .appVersion)
            try c.encode(os, forKey: .os)
            try c.encode(osVersion, forKey: .osVersion)
            try c.encode(locale, forKey: .locale)
        }
    }

    struct Session: Codable, Equatable {
        var startedAt: String
        var endedAt: String?
        var dataSource: String
        var transport: String?
        var proto: String?
        var endReason: String?

        enum CodingKeys: String, CodingKey {
            case startedAt = "started_at"
            case endedAt = "ended_at"
            case dataSource = "data_source"
            case transport
            case proto = "protocol"
            case endReason = "end_reason"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(startedAt, forKey: .startedAt)
            try c.encode(endedAt, forKey: .endedAt)
            try c.encode(dataSource, forKey: .dataSource)
            try c.encode(transport, forKey: .transport)
            try c.encode(proto, forKey: .proto)
            try c.encode(endReason, forKey: .endReason)
        }
    }

    struct Adapter: Codable, Equatable {
        /// What the adapter said it is (ATI / STI).
        var identity: String?
        /// The Bluetooth LE advertised name. Never the host and port of a Wi-Fi adapter, never the
        /// peripheral identifier iOS assigned (that is per phone, so it would be a device identifier).
        var deviceName: String?
        var chip: String?

        enum CodingKeys: String, CodingKey {
            case identity, chip
            case deviceName = "device_name"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(identity, forKey: .identity)
            try c.encode(deviceName, forKey: .deviceName)
            try c.encode(chip, forKey: .chip)
        }
    }

    /// No nickname, notes, photo or mileage: those are the owner's, not the car's.
    struct Vehicle: Codable, Equatable {
        /// The only place the whole VIN appears. Hashed with a server-side key and dropped on arrival.
        var vin: String?
        var vinPrefix: String?
        var vinSource: String?
        var manufacturer: String?
        var model: String?
        var modelYear: Int?
        var engine: String?
        var fuelType: String?
        var obdStandard: String?
        var calibrationIDs: [String]
        var cvns: [String]

        enum CodingKeys: String, CodingKey {
            case vin, manufacturer, model, engine, cvns
            case vinPrefix = "vin_prefix"
            case vinSource = "vin_source"
            case modelYear = "model_year"
            case fuelType = "fuel_type"
            case obdStandard = "obd_standard"
            case calibrationIDs = "calibration_ids"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(vin, forKey: .vin)
            try c.encode(vinPrefix, forKey: .vinPrefix)
            try c.encode(vinSource, forKey: .vinSource)
            try c.encode(manufacturer, forKey: .manufacturer)
            try c.encode(model, forKey: .model)
            try c.encode(modelYear, forKey: .modelYear)
            try c.encode(engine, forKey: .engine)
            try c.encode(fuelType, forKey: .fuelType)
            try c.encode(obdStandard, forKey: .obdStandard)
            try c.encode(calibrationIDs, forKey: .calibrationIDs)
            try c.encode(cvns, forKey: .cvns)
        }
    }

    struct ECU: Codable, Equatable {
        var address: String
        var name: String?
        var scope: String?

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(address, forKey: .address)
            try c.encode(name, forKey: .name)
            try c.encode(scope, forKey: .scope)
        }
    }

    struct Capability: Codable, Equatable {
        var signal: String
        var supported: Bool
        var ecu: String?

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(signal, forKey: .signal)
            try c.encode(supported, forKey: .supported)
            try c.encode(ecu, forKey: .ecu)
        }
    }

    struct DTC: Codable, Equatable {
        var readAt: String
        var code: String
        var raw: String
        var kind: String
        var ecu: String?
        var statusByte: Int?

        enum CodingKeys: String, CodingKey {
            case code, raw, kind, ecu
            case readAt = "read_at"
            case statusByte = "status_byte"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(readAt, forKey: .readAt)
            try c.encode(code, forKey: .code)
            try c.encode(raw, forKey: .raw)
            try c.encode(kind, forKey: .kind)
            try c.encode(ecu, forKey: .ecu)
            try c.encode(statusByte, forKey: .statusByte)
        }
    }

    struct Sample: Codable, Equatable {
        var ts: String
        var signal: String
        /// Finite or nil. JSON has no NaN, and a decoder that produced one did not produce a reading.
        var value: Double?
        var latencyMs: Double?
        var error: String?

        enum CodingKeys: String, CodingKey {
            case ts, signal, value, error
            case latencyMs = "latency_ms"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(ts, forKey: .ts)
            try c.encode(signal, forKey: .signal)
            try c.encode(value.flatMap { $0.isFinite ? $0 : nil }, forKey: .value)
            try c.encode(latencyMs.flatMap { $0.isFinite ? $0 : nil }, forKey: .latencyMs)
            try c.encode(error, forKey: .error)
        }
    }

    struct Event: Codable, Equatable {
        var ts: String
        var kind: String
        var note: String?

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(ts, forKey: .ts)
            try c.encode(kind, forKey: .kind)
            try c.encode(note, forKey: .note)
        }
    }

    struct TrafficLine: Codable, Equatable {
        var ts: String
        /// tx | rx | info | error — the app's own lines are kept, because "link up", "protocol: …" and the
        /// error that ended a session are as much a part of what happened as the bytes.
        var dir: String
        var text: String
    }

    // MARK: - Share v2 parts

    /// One backup this app read from the car. The serial is never sent: `vin` is a token (`[vin:<first 11>]`)
    /// and every text field has the serial masked. Imported files and the owner's note never travel here.
    struct Backup: Codable, Equatable {
        var createdAt: String
        var source: String
        var status: String?
        var dataSource: String?
        var packageVersion: String?
        /// The car's VIN as a token — never the full VIN.
        var vin: String?
        var modules: [BackupModule]

        enum CodingKeys: String, CodingKey {
            case source, status, vin, modules
            case createdAt = "created_at"
            case dataSource = "data_source"
            case packageVersion = "package_version"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(createdAt, forKey: .createdAt)
            try c.encode(source, forKey: .source)
            try c.encode(status, forKey: .status)
            try c.encode(dataSource, forKey: .dataSource)
            try c.encode(packageVersion, forKey: .packageVersion)
            try c.encode(vin, forKey: .vin)
            try c.encode(modules, forKey: .modules)
        }
    }

    struct BackupModule: Codable, Equatable {
        var module: String
        var replyFrom: String
        var vagAddress: String?
        var name: String?
        var readAt: String
        /// system_name / part_number / software / hardware; a VIN here is tokenised, the serial masked.
        var identification: [String: String]
        var values: [BackupValue]

        enum CodingKeys: String, CodingKey {
            case module, name, identification, values
            case replyFrom = "reply_from"
            case vagAddress = "vag_address"
            case readAt = "read_at"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(module, forKey: .module)
            try c.encode(replyFrom, forKey: .replyFrom)
            try c.encode(vagAddress, forKey: .vagAddress)
            try c.encode(name, forKey: .name)
            try c.encode(readAt, forKey: .readAt)
            try c.encode(identification, forKey: .identification)
            try c.encode(values, forKey: .values)
        }
    }

    struct BackupValue: Codable, Equatable {
        var kind: String
        var did: String
        /// The bytes read, serial masked and a VIN (DID F190) tokenised; nil when unreadable.
        var hex: String?
        var unreadable: String?
        var readAt: String?

        enum CodingKeys: String, CodingKey {
            case kind, did, hex, unreadable
            case readAt = "read_at"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(kind, forKey: .kind)
            try c.encode(did, forKey: .did)
            try c.encode(hex, forKey: .hex)
            try c.encode(unreadable, forKey: .unreadable)
            try c.encode(readAt, forKey: .readAt)
        }
    }

    /// One Pro-mode write. Never the user's label. A write whose VIN is another car's is not sent at all.
    struct Write: Codable, Equatable {
        var id: String
        var createdAt: String
        var module: String
        var replyFrom: String
        var vagAddress: String?
        var kind: String
        var did: String
        var oldHex: String?
        var newHex: String?
        var readbackHex: String?
        /// verified | unverified | rejected | unknown | pending.
        var state: String
        /// The module's negative response code, when one is known; else nil.
        var nrc: String?
        var undoOf: String?
        var undoable: Bool
        var batchID: String?
        var backupTaken: Bool

        enum CodingKeys: String, CodingKey {
            case id, module, kind, did, state, nrc
            case createdAt = "created_at"
            case replyFrom = "reply_from"
            case vagAddress = "vag_address"
            case oldHex = "old_hex"
            case newHex = "new_hex"
            case readbackHex = "readback_hex"
            case undoOf = "undo_of"
            case undoable
            case batchID = "batch_id"
            case backupTaken = "backup_taken"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(createdAt, forKey: .createdAt)
            try c.encode(module, forKey: .module)
            try c.encode(replyFrom, forKey: .replyFrom)
            try c.encode(vagAddress, forKey: .vagAddress)
            try c.encode(kind, forKey: .kind)
            try c.encode(did, forKey: .did)
            try c.encode(oldHex, forKey: .oldHex)
            try c.encode(newHex, forKey: .newHex)
            try c.encode(readbackHex, forKey: .readbackHex)
            try c.encode(state, forKey: .state)
            try c.encode(nrc, forKey: .nrc)
            try c.encode(undoOf, forKey: .undoOf)
            try c.encode(undoable, forKey: .undoable)
            try c.encode(batchID, forKey: .batchID)
            try c.encode(backupTaken, forKey: .backupTaken)
        }
    }

    /// One confirmed listed batch (feature change, restore or undo) as reconstructed from the journal.
    struct WriteBatch: Codable, Equatable {
        var id: String
        var createdAt: String
        var kind: String?
        var featureID: String?
        var undoOfBatch: String?
        /// applied | partial | rolled_back | failed | unknown, derived from the batch's writes.
        var outcome: String
        /// The ids of the writes listed under this batch.
        var writes: [String]

        enum CodingKeys: String, CodingKey {
            case id, kind, outcome, writes
            case createdAt = "created_at"
            case featureID = "feature_id"
            case undoOfBatch = "undo_of_batch"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(createdAt, forKey: .createdAt)
            try c.encode(kind, forKey: .kind)
            try c.encode(featureID, forKey: .featureID)
            try c.encode(undoOfBatch, forKey: .undoOfBatch)
            try c.encode(outcome, forKey: .outcome)
            try c.encode(writes, forKey: .writes)
        }
    }

    /// One connection-log line: a note the app made or a connection event, addresses and names scrubbed.
    struct LogLine: Codable, Equatable {
        var ts: String
        var level: String
        var event: String
        var detail: String?
    }

    /// The raw adapter traffic, every line kind, as one packed blob (JSON Lines, gzip, base64), capped at
    /// 1.5 MiB gzipped. Each line is `{"t": seconds since session start, "dir": …, "data": text}`; the serial
    /// and local identifiers are already removed from every line before packing.
    struct CaptureBlob: Codable, Equatable {
        var format = "jsonl+gzip+base64"
        var linesTotal: Int
        var linesSent: Int
        var truncated: Bool
        var bytesGz: Int
        var data: String

        enum CodingKeys: String, CodingKey {
            case format, truncated, data
            case linesTotal = "lines_total"
            case linesSent = "lines_sent"
            case bytesGz = "bytes_gz"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(format, forKey: .format)
            try c.encode(linesTotal, forKey: .linesTotal)
            try c.encode(linesSent, forKey: .linesSent)
            try c.encode(truncated, forKey: .truncated)
            try c.encode(bytesGz, forKey: .bytesGz)
            try c.encode(data, forKey: .data)
        }
    }

    /// One control module from a manufacturer (VAG) scan.
    ///
    /// There is deliberately no `vin` field: a module's F190 *is* the VIN, and it travels only in
    /// `vehicle.vin` where the server hashes and drops it. The serial is masked out of every text field here
    /// on the phone (`ShareBuilder`), the same serial already stripped from the raw scan traffic that rides
    /// in `traffic`. Absent values are written as `null`, the way the contract shows them.
    struct Module: Codable, Equatable {
        var req: String
        var resp: String
        var vagAddress: String?
        var name: String
        /// F197, the module's own statement of what it is. Authoritative.
        var systemName: String?
        var partNumber: String?
        var software: String?
        var hardware: String?
        /// The raw long-coding bytes as hex, or nil when the module is SFD-locked or did not offer coding.
        var coding: String?
        /// True when the coding is behind an SFD lock (NRC 0x31). Then `coding` is nil.
        var codingLocked: Bool
        var dtcs: [ModuleDTC]
        // The same identification fields as the desktop sends (nil where the module was not asked or did not say).
        var bmwAddress: String? = nil
        var supplier: String? = nil
        var serial: String? = nil
        var manufactured: String? = nil
        var session: String? = nil
        /// False when the module answered F190 with zeros (it does not store the VIN).
        var vinStored: Bool? = nil
        /// Whether the module's VIN equals the car's. The VIN itself is never sent here.
        var vinMatches: Bool? = nil
        /// The 19 02 status mask that answered ("2D" faults only, or "FF" every record), and how many records came.
        var dtcMask: String? = nil
        var dtcRecords: Int? = nil
        /// The identification DIDs the person had read from this module ("F18C": value), only when they did.
        /// Never F190: that is the VIN.
        var identification: [String: String]? = nil
        var truncated: Bool = false

        enum CodingKeys: String, CodingKey {
            case req, resp, name, software, hardware, coding, dtcs, supplier, serial, manufactured, session, truncated, identification
            case vagAddress = "vag_address"
            case systemName = "system_name"
            case partNumber = "part_number"
            case codingLocked = "coding_locked"
            case bmwAddress = "bmw_address"
            case vinStored = "vin_stored"
            case vinMatches = "vin_matches"
            case dtcMask = "dtc_mask"
            case dtcRecords = "dtc_records"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(req, forKey: .req)
            try c.encode(resp, forKey: .resp)
            try c.encode(vagAddress, forKey: .vagAddress)
            try c.encode(name, forKey: .name)
            try c.encode(systemName, forKey: .systemName)
            try c.encode(partNumber, forKey: .partNumber)
            try c.encode(software, forKey: .software)
            try c.encode(hardware, forKey: .hardware)
            try c.encode(coding, forKey: .coding)
            try c.encode(codingLocked, forKey: .codingLocked)
            try c.encode(bmwAddress, forKey: .bmwAddress)
            try c.encode(supplier, forKey: .supplier)
            try c.encode(serial, forKey: .serial)
            try c.encode(manufactured, forKey: .manufactured)
            try c.encode(session, forKey: .session)
            try c.encode(vinStored, forKey: .vinStored)
            try c.encode(vinMatches, forKey: .vinMatches)
            try c.encode(dtcMask, forKey: .dtcMask)
            try c.encode(dtcRecords, forKey: .dtcRecords)
            try c.encodeIfPresent(identification, forKey: .identification)
            try c.encode(truncated, forKey: .truncated)
            try c.encode(dtcs, forKey: .dtcs)
        }
    }

    /// One fault from a module's own memory (service 0x19). `status` is a stable English summary word;
    /// `status_byte` is the raw ISO 14229 status byte it is derived from.
    struct ModuleDTC: Codable, Equatable {
        var code: String
        var raw: String
        var statusByte: Int?
        var status: String
        var warningLamp: Bool = false
        var environment: Environment? = nil
        var snapshot: Snapshot? = nil

        /// The fault snapshot (ISO 14229 19 04, other makes): its header and bytes, as the desktop sends them.
        struct Snapshot: Codable, Equatable {
            var record: Int?
            var identifiers: Int?
            var firstDID: String?
            var raw: String

            static let maxChars = 2048

            enum CodingKeys: String, CodingKey {
                case record, identifiers, raw
                case firstDID = "first_did"
            }

            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(record, forKey: .record)
                try c.encode(identifiers, forKey: .identifiers)
                try c.encode(firstDID, forKey: .firstDID)
                try c.encode(raw, forKey: .raw)
            }
        }

        /// The decoded VW fault environment (19 06): the same keys as the desktop sends.
        struct Environment: Codable, Equatable {
            var priority: Int?
            var occurrences: Int?
            var aging: Int?
            var mileageKm: Int?
            var date: String?

            enum CodingKeys: String, CodingKey {
                case priority, occurrences, aging, date
                case mileageKm = "mileage_km"
            }

            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(priority, forKey: .priority)
                try c.encode(occurrences, forKey: .occurrences)
                try c.encode(aging, forKey: .aging)
                try c.encode(mileageKm, forKey: .mileageKm)
                try c.encode(date, forKey: .date)
            }
        }

        enum CodingKeys: String, CodingKey {
            case code, raw, status, environment, snapshot
            case statusByte = "status_byte"
            case warningLamp = "warning_lamp"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(code, forKey: .code)
            try c.encode(raw, forKey: .raw)
            try c.encode(statusByte, forKey: .statusByte)
            try c.encode(status, forKey: .status)
            try c.encode(warningLamp, forKey: .warningLamp)
            try c.encode(environment, forKey: .environment)
            try c.encode(snapshot, forKey: .snapshot)
        }
    }
}

// MARK: - Small conversions the builder and the tests share

extension SharePayload {
    /// ISO-8601 in UTC with milliseconds, which is what the contract shows.
    static func iso(_ date: Date) -> String { isoFormatter.string(from: date) }
    static func iso(epoch: Double) -> String { iso(Date(timeIntervalSince1970: epoch)) }
    static func date(_ iso: String) -> Date? { isoFormatter.date(from: iso) }

    // ISO8601DateFormatter is documented as thread-safe; building one per sample would be the cost.
    nonisolated(unsafe) private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    /// The stored transport is a description for a person ("Wi-Fi TCP 192.168.0.10:35000", "Bluetooth LE
    /// IOS-Vlink"). The contract wants a kind, and the description carries an address and a device name
    /// that have no business on a server, so only the kind is kept.
    static func transportKind(_ description: String?) -> String? {
        guard let d = description?.lowercased() else { return nil }
        if d.hasPrefix("bluetooth le") || d.hasPrefix("ble") { return "ble" }
        if d.hasPrefix("wi-fi") || d.hasPrefix("wifi") || d.hasPrefix("tcp") { return "wifi" }
        return nil
    }

    /// The vehicles table says `read` for a VIN the car reported; the contract calls that `electronic`.
    static func vinSourceKind(_ stored: String?) -> String? {
        switch stored {
        case "read", "electronic": return "electronic"
        case "manual": return "manual"
        default: return nil
        }
    }
}

// MARK: - Fitting the server's limits

/// The server takes at most 6 MiB gzipped and 16 MiB once opened, and at most 100 000 samples and 100 000
/// traffic lines. Past that, samples are cut first and traffic second — traffic is the more valuable of
/// the two — and each is cut from the middle, keeping the start and the end: the start is the handshake
/// and discovery, the end is whatever went wrong. `truncated` says that it happened.
enum ShareEncoding {
    struct Limits: Equatable {
        var compressed = 6 * 1024 * 1024
        var uncompressed = 16 * 1024 * 1024
        var rows = 100_000
    }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes]
        return e
    }

    /// The first `n` elements kept half from the front and half from the back.
    static func keepEnds<T>(_ list: [T], _ n: Int) -> [T] {
        guard n < list.count else { return list }
        guard n > 0 else { return [] }
        let head = (n + 1) / 2
        return Array(list.prefix(head)) + Array(list.suffix(n - head))
    }

    /// Cut to the row limits, then keep cutting until both size limits hold. Returns the payload as it will
    /// be sent and its gzip body, or nil if even an empty sample and traffic list does not fit — which
    /// would take a car with an absurd number of fault codes and is not worth sending in pieces.
    static func fit(_ payload: SharePayload, limits: Limits = Limits()) throws -> (payload: SharePayload, body: Data)? {
        var p = payload
        if p.samples.count > limits.rows { p.samples = keepEnds(p.samples, limits.rows); p.truncated = true }
        if p.traffic.count > limits.rows { p.traffic = keepEnds(p.traffic, limits.rows); p.truncated = true }

        let e = encoder()
        // Each pass cuts by the measured overshoot plus a margin, so this converges in two or three
        // passes; the bound is only there so a mistake can never spin.
        for _ in 0..<40 {
            let json = try e.encode(p)
            guard let gz = Gzip.compress(json) else { return nil }
            if json.count <= limits.uncompressed && gz.count <= limits.compressed { return (p, gz) }
            let ratio = min(Double(limits.uncompressed) / Double(json.count),
                            Double(limits.compressed) / Double(gz.count)) * 0.9
            guard let smaller = shrink(p, by: ratio) else { return nil }
            p = smaller
        }
        return nil
    }

    /// One cut: samples while there are any, then traffic. Nil when there is nothing left to cut. Also
    /// what a 413 from the server leads to, with a ratio of one half.
    static func shrink(_ payload: SharePayload, by ratio: Double) -> SharePayload? {
        var p = payload
        let r = max(0, min(ratio, 1))
        if !p.samples.isEmpty {
            p.samples = keepEnds(p.samples, min(p.samples.count - 1, Int(Double(p.samples.count) * r)))
        } else if !p.traffic.isEmpty {
            p.traffic = keepEnds(p.traffic, min(p.traffic.count - 1, Int(Double(p.traffic.count) * r)))
        } else if p.capture != nil {
            // Last to go: the raw capture already fits its own 1.5 MiB budget, so this only happens when
            // everything else has been cut and the body is still over the server's limit. Drop it whole.
            p.capture = nil
        } else {
            return nil
        }
        p.truncated = true
        return p
    }
}
