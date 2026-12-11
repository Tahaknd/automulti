/// Every Mode 01 PID the vehicle announced, with what it currently reports.
///
/// The live grid shows the values that have arrived. This is the other view of the same session: the list
/// is the vehicle's own support bitmaps, one row per PID, so a PID that was announced and has not answered
/// (or answered "not available") is on it with "–" instead of being missing, and so is a PID this app has
/// no name for. Nothing here is asked of the vehicle; it is built from what the session already holds.
import Foundation

enum SupportedValues {
    /// Why a row has no live value of its own.
    enum Note: Equatable {
        /// Read by the session where it belongs (readiness, the vehicle's identity, the freeze frame) and
        /// shown there, not polled as a number.
        case elsewhere
        /// Described in the data package, but this app does not read it live.
        case notRead
        /// Announced by the vehicle, not described in the data package: it cannot be decoded.
        case unknown
    }

    /// The PIDs the session reads itself: monitor status (01, 41), freeze-frame DTC (02), oxygen sensor
    /// layout (13, 1D), OBD standard (1C), fuel type (51).
    static let readElsewhere: Set<UInt8> = [0x01, 0x02, 0x13, 0x1C, 0x1D, 0x41, 0x51]

    struct Value: Equatable {
        let key: String
        let name: String
        /// The reading as shown in the grid, or "–".
        let text: String
        let unit: String
        var available: Bool { text != SupportedValues.absent }
    }

    struct Row: Equatable, Identifiable {
        let pid: UInt8
        let name: String
        /// The ECUs that announced it, lowest address first.
        let ecus: [String]
        let values: [Value]
        let note: Note?
        var id: UInt8 { pid }
        /// `01 0C`, or `22 F40C` on a vehicle that speaks OBD on UDS.
        let identifier: String
    }

    static let absent = "–"

    /// One row per announced PID, in PID order. The support-bitmap PIDs (00, 20 … E0) are not data and are
    /// left out. `uds`: the vehicle speaks SAE J1979-2 / -3, where the same data is `22 F4xx`.
    static func rows(support: SupportMap, readings: [Reading], uds: Bool = false,
                     package: DataPackage = .bundled, signals: [SignalDef] = Signals.pollable) -> [Row] {
        let byKey = Dictionary(readings.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var byPid: [UInt8: [SignalDef]] = [:]
        for s in signals { if let pid = s.pid { byPid[pid, default: []].append(s) } }

        return support.all.subtracting(SupportMap.bitmapIDs).subtracting([0x00]).sorted().map { pid in
            let def = package.pid(pid)
            let fields = byPid[pid] ?? []
            let values = fields.map { s -> Value in
                guard let r = byKey[s.key], r.available else {
                    return Value(key: s.key, name: s.displayName, text: absent, unit: s.unit)
                }
                return Value(key: s.key, name: s.displayName, text: r.label ?? r.display, unit: r.unit)
            }
            let name = def.map { AppLanguage.pick($0.name, $0.nameTR) } ?? fields.first?.displayName ?? ""
            return Row(pid: pid, name: name, ecus: support.ecus(supporting: pid), values: values,
                       note: !fields.isEmpty ? nil : def == nil ? .unknown : readElsewhere.contains(pid) ? .elsewhere : .notRead,
                       identifier: uds ? String(format: "22 F4%02X", Int(pid)) : String(format: "01 %02X", Int(pid)))
        }
    }

    /// How many of the rows currently carry at least one value.
    static func reporting(_ rows: [Row]) -> Int {
        rows.filter { $0.values.contains(where: \.available) }.count
    }
}
