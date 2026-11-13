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
                let length = s.endedAt.map { duration($0 - s.startedAt) } ?? String(localized: "REPORT_UNFINISHED")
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
        out.append("")

        // MARK: Fault codes
        out.append("## \(String(localized: "REPORT_FAULTS")) (\(i.faults.count))")
        out.append("")
        if i.faults.isEmpty {
            out.append(String(localized: "REPORT_NO_FAULTS"))
        } else {
            out.append("| \(String(localized: "REPORT_COL_CODE")) | \(String(localized: "REPORT_COL_STATE")) | ECU | \(String(localized: "REPORT_COL_READ")) | \(String(localized: "REPORT_COL_SOURCE")) |")
            out.append("|---|---|---|---|---|")
            for d in i.faults {
                let state: String
                if let b = d.statusByte {
                    let s = DTCStatus(raw: b)
                    state = "\(String(localized: String.LocalizationValue(s.summaryKey))) (0x\(String(format: "%02X", b)))"
                } else {
                    state = String(localized: String.LocalizationValue(d.kind))
                }
                out.append("| `\(d.code)` | \(state) | \(d.ecu.isEmpty ? "—" : d.ecu) | \(when(d.readAt)) | \(d.proto) |")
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

    private static func num(_ v: Double) -> String {
        abs(v) >= 100 || v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v)
    }

    private static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s) s" }
        return "\(s / 60) min \(s % 60) s"
    }
}
