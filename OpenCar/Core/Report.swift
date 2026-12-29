/// A report about a vehicle, built only from what that vehicle said.
///
/// This is evidence, not a diagnosis. It states which signals were read, over how many sessions, within
/// what range, and which fault codes the ECUs held — each with the identifier it came from, so any line can
/// be traced back to a request. It never concludes what is wrong with the car.
///
/// The last section is not a disclaimer bolted on: it is the part that makes the rest trustworthy. A reader
/// who does not know what the report could not see cannot judge what it shows.
import Foundation

struct ReportInput {
    struct Session {
        let startedAt: Double
        let endedAt: Double?
        let transport: String?
        let proto: String?
        let sampleCount: Int
        /// When the vehicle last answered in this session. A session the app never got to close — the
        /// phone went to sleep, iOS suspended us — has no end time, and reporting it as no length at all
        /// hid real recordings. The last answer is the end of what was actually read.
        let lastSampleAt: Double?

        /// How long the vehicle was read, as far as the recording shows. Nil only when nothing came back.
        var span: TimeInterval? {
            guard let end = endedAt ?? lastSampleAt, end > startedAt else { return nil }
            return end - startedAt
        }

        /// Whether the session was closed properly, as opposed to its length being read off the samples.
        var endedCleanly: Bool { endedAt != nil }
    }

    struct SignalSummary {
        let key: String
        let name: String
        let unit: String
        let identifier: String?
        let count: Int
        let min: Double
        let max: Double
        let mean: Double
    }

    struct Fault {
        let code: String
        let kind: String
        let ecu: String
        let statusByte: UInt8?
        let readAt: Double
        let proto: String
    }

    /// A report is of a moment or of a history, and it has to say which.
    enum Scope: Equatable {
        case session(startedAt: Double)
        case allSessions
    }

    let vehicle: VehicleRecord
    let scope: Scope
    let facts: VehicleIdentity?
    let sessions: [Session]
    let signals: [SignalSummary]
    let faults: [Fault]
    let ecus: [(address: String, name: String?)]
    let generatedAt: Double
    /// Names of signals the vehicle announced but only ever answered with an empty value (`ReportFilter`).
    var notReported: [String] = []
}

enum Report {
    /// Markdown, because it stays readable as plain text when it is pasted somewhere that cannot render it.
    static func markdown(_ i: ReportInput) -> String {
        var out: [String] = []
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        let when: (Double) -> String = { f.string(from: Date(timeIntervalSince1970: $0)) }

        switch i.scope {
        case .session(let started):
            out.append("# \(when(started))")
            out.append("")
            out.append("\(i.vehicle.title) — \(String(localized: "REPORT_ONE_SESSION"))")
        case .allSessions:
            out.append("# \(i.vehicle.title)")
            out.append("")
            out.append(String(localized: "REPORT_ALL_SESSIONS"))
        }
        out.append("")
        out.append("\(String(localized: "REPORT_GENERATED")) \(when(i.generatedAt))")
        out.append("")
        out.append("> \(String(localized: "REPORT_PREAMBLE"))")
        out.append("")

        // MARK: What the vehicle said it is
        out.append("## \(String(localized: "REPORT_VEHICLE"))")
        out.append("")
        var identity: [(String, String)] = []
        if let vin = i.vehicle.vin {
            identity.append((String(localized: "vin"), "`\(vin)` — \(String(localized: "read from the vehicle"))"))
        }
        if !i.vehicle.manufacturer.isEmpty {
            identity.append((String(localized: "built by"), i.vehicle.manufacturer))
        }
        if let fuel = i.vehicle.fuelType {
            identity.append((String(localized: "fuel type"),
                             "\(String(localized: String.LocalizationValue(fuel))) (01 51)"))
        }
        if let std = i.vehicle.obdStandard {
            identity.append((String(localized: "obd standard"), "\(std) (01 1C)"))
        }
        if let sensors = i.facts?.oxygenSensors, !sensors.isEmpty {
            identity.append((String(localized: "oxygen sensors"), sensors.joined(separator: ", ")))
        }
        if identity.isEmpty {
            out.append(String(localized: "REPORT_NO_IDENTITY"))
        } else {
            out.append("| | |")
            out.append("|---|---|")
            for (k, v) in identity { out.append("| \(k) | \(v) |") }
        }
        out.append("")

        if !i.ecus.isEmpty {
            out.append("**\(String(localized: "REPORT_ECUS"))**")
            out.append("")
            for e in i.ecus { out.append("- `\(e.address)` \(e.name ?? "")") }
            out.append("")
        }

        // MARK: Sessions
        out.append("## \(String(localized: "REPORT_SESSIONS")) (\(i.sessions.count))")
        out.append("")
        if i.sessions.isEmpty {
            out.append(String(localized: "REPORT_NO_SESSIONS"))
        } else {
            out.append("| \(String(localized: "REPORT_COL_WHEN")) | \(String(localized: "REPORT_COL_LENGTH")) | \(String(localized: "REPORT_COL_LINK")) | \(String(localized: "REPORT_COL_SAMPLES")) |")
            out.append("|---|---|---|---|")
            for s in i.sessions {
                let length = s.span.map(duration) ?? String(localized: "REPORT_UNFINISHED")
                out.append("| \(when(s.startedAt)) | \(length) | \(s.transport ?? "—") | \(s.sampleCount) |")
            }
        }
        out.append("")

        // MARK: Readings
        let readingsHeading = i.scope == .allSessions
            ? String(localized: "REPORT_READINGS")
            : String(localized: "REPORT_READINGS_SESSION")
        out.append("## \(readingsHeading)")
        out.append("")
        if i.signals.isEmpty {
            out.append(String(localized: "REPORT_NO_READINGS"))
        } else {
            out.append("| \(String(localized: "REPORT_COL_SIGNAL")) | \(String(localized: "REPORT_COL_ID")) | \(String(localized: "REPORT_COL_COUNT")) | \(String(localized: "REPORT_COL_RANGE")) | \(String(localized: "REPORT_COL_MEAN")) |")
            out.append("|---|---|---|---|---|")
            for s in i.signals {
                let name = String(localized: String.LocalizationValue(s.name))
                out.append("| \(name) | `\(s.identifier ?? "—")` | \(s.count) | \(num(s.min))–\(num(s.max)) \(s.unit) | \(num(s.mean)) \(s.unit) |")
            }
        }
        if let line = notReportedLine(i) {
            out.append("")
            out.append(line)
        }
        out.append("")

        // MARK: Fault codes
        out.append("## \(String(localized: "REPORT_FAULTS")) (\(i.faults.count))")
        out.append("")
        if i.faults.isEmpty {
            out.append(String(localized: "REPORT_NO_FAULTS"))
        } else {
            out.append("| \(String(localized: "REPORT_COL_CODE")) | \(String(localized: "REPORT_COL_MEANING")) | \(String(localized: "REPORT_COL_STATE")) | ECU | \(String(localized: "REPORT_COL_READ")) | \(String(localized: "REPORT_COL_SOURCE")) |")
            out.append("|---|---|---|---|---|---|")
            for d in i.faults {
                let state: String
                if let b = d.statusByte {
                    let s = DTCStatus(raw: b)
                    state = "\(String(localized: String.LocalizationValue(s.summaryKey))) (0x\(String(format: "%02X", b)))"
                } else {
                    state = String(localized: String.LocalizationValue(d.kind))
                }
                // The standard title, or the plain statement that the code is the manufacturer's own.
                let meaning = (DTCInfo.lookup(d.code).summary ?? "—").replacingOccurrences(of: "|", with: "/")
                out.append("| `\(d.code)` | \(meaning) | \(state) | \(d.ecu.isEmpty ? "—" : d.ecu) | \(when(d.readAt)) | \(d.proto) |")
            }
        }
        out.append("")

        // MARK: Limits
        out.append("## \(String(localized: "REPORT_LIMITS"))")
        out.append("")
        for key in ["REPORT_LIMIT_1", "REPORT_LIMIT_2", "REPORT_LIMIT_3", "REPORT_LIMIT_4"] {
            out.append("- \(String(localized: String.LocalizationValue(key)))")
        }
        out.append("")
        return out.joined(separator: "\n")
    }

    static func notReportedLine(_ i: ReportInput) -> String? {
        guard !i.notReported.isEmpty else { return nil }
        let names = i.notReported.map { String(localized: String.LocalizationValue($0)) }.joined(separator: ", ")
        return String(format: String(localized: "REPORT_NOT_REPORTED"), names)
    }

    private static func num(_ v: Double) -> String {
        abs(v) >= 100 || v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v)
    }

    private static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s) s" }
        return "\(s / 60) min \(s % 60) s"
    }
}

// MARK: - JSON

extension Report {
    /// The same report as data rather than prose, for another tool to read.
    ///
    /// Self-describing on purpose: every signal carries the identifier it was read from, its unit and the
    /// number of samples behind the range, and every fault carries its raw status byte alongside the
    /// decoded bits. Someone receiving this file should not need the app to interpret it — and should not
    /// be able to mistake a range seen in one session for a property of the car, which is why the limits
    /// travel with the data instead of being left on the screen.
    static func json(_ i: ReportInput) -> String {
        var scope: [String: Any] = [:]
        switch i.scope {
        case .session(let started):
            scope = ["kind": "session", "started_at": iso(started)]
        case .allSessions:
            scope = ["kind": "all_sessions"]
        }

        let doc: [String: Any] = [
            "format": "automulti.report",
            "format_version": 1,
            "generated_at": iso(i.generatedAt),
            "scope": scope,
            "disclaimer": String(localized: "REPORT_PREAMBLE"),
            "vehicle": vehicleJSON(i),
            "ecus": i.ecus.map { ["address": $0.address, "name": $0.name ?? NSNull()] as [String: Any] },
            "sessions": i.sessions.map { s -> [String: Any] in
                [
                    "started_at": iso(s.startedAt),
                    "ended_at": s.endedAt.map(iso) ?? NSNull(),
                    "ended_cleanly": s.endedCleanly,
                    "transport": s.transport ?? NSNull(),
                    "protocol": s.proto ?? NSNull(),
                    "sample_count": s.sampleCount,
                ]
            },
            "signals": i.signals.map { s -> [String: Any] in
                [
                    "key": s.key,
                    "name": s.name,
                    "identifier": s.identifier ?? NSNull(),
                    "unit": s.unit,
                    "sample_count": s.count,
                    "min": s.min,
                    "max": s.max,
                    "mean": s.mean,
                ]
            },
            "not_reported": i.notReported,
            "faults": i.faults.map { f -> [String: Any] in
                var out: [String: Any] = [
                    "code": f.code,
                    "ecu": f.ecu.isEmpty ? NSNull() : f.ecu,
                    "read_at": iso(f.readAt),
                    "protocol": f.proto,
                    "kind": f.kind,
                ]
                // English here whatever the app language: this file is read by programs.
                let info = DTCInfo.lookup(f.code, turkish: false)
                if info.owner != .unknown { out["owner"] = info.owner.rawValue }
                if let title = info.title { out["title"] = title }
                if let b = f.statusByte {
                    let s = DTCStatus(raw: b)
                    out["status_byte"] = Int(b)
                    out["status_bits"] = s.setBits
                    out["active"] = s.isActive
                }
                return out
            },
            "limits": ["REPORT_LIMIT_1", "REPORT_LIMIT_2", "REPORT_LIMIT_3", "REPORT_LIMIT_4"]
                .map { String(localized: String.LocalizationValue($0)) },
        ]

        guard let data = try? JSONSerialization.data(
            withJSONObject: doc, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
            let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }

    private static func vehicleJSON(_ i: ReportInput) -> [String: Any] {
        var v: [String: Any] = [
            "name": i.vehicle.title,
            "name_source": i.vehicle.nickname == nil ? "derived" : "entered by owner",
        ]
        if let vin = i.vehicle.vin {
            v["vin"] = vin
            v["vin_source"] = i.vehicle.vinSource ?? "read"
        }
        if !i.vehicle.manufacturer.isEmpty { v["manufacturer"] = i.vehicle.manufacturer }
        if let f = i.vehicle.fuelType { v["fuel_type"] = f }
        if let s = i.vehicle.obdStandard { v["obd_standard"] = s }
        // Absent on purpose, and said so rather than left to be guessed at.
        v["model"] = NSNull()
        v["model_note"] = String(localized: "MODEL_NOT_IN_OBD")
        return v
    }

    static func iso(_ t: Double) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date(timeIntervalSince1970: t))
    }
}
