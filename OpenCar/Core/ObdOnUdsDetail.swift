/// Two on-demand reads of an OBD-on-UDS vehicle (SAE J1979-2) that the classic services have no
/// counterpart for: the fault codes behind one readiness group (`19 56`) and the extended data records of
/// one fault code (`19 06`, records 90–93 of J1979-DA Annex I).
///
/// Both are ReadDTCInformation, a read service, asked of one ECU on its physical id (their functional
/// support is optional). Nothing here is polled: each is asked when the person looking at the screen asks.
import Foundation

extension ObdOnUds {
    // MARK: - Readiness group detail (19 56)

    /// The readiness group identifier (RGID, SAE J1979-DA) of each F501 monitor, by this app's monitor key.
    static let readinessGroups: [String: UInt8] = [
        "MON_CATALYST": 0x01, "MON_HEATED_CATALYST": 0x02, "MON_MISFIRE": 0x03, "MON_EVAP": 0x04,
        "MON_SECONDARY_AIR": 0x05, "MON_FUEL_SYSTEM": 0x06, "MON_EXHAUST_SENSOR": 0x07, "MON_EGR": 0x08,
        "MON_PCV": 0x09, "MON_ENGINE_COOLING": 0x0A, "MON_COLD_START": 0x0B, "MON_VVT": 0x0C, "MON_DOR": 0x0D,
        "MON_COMPONENTS": 0x0E, "MON_OTHER": 0x0F, "MON_NMHC_CATALYST": 0x10, "MON_NOX_CATALYST": 0x11,
        "MON_BOOST_PRESSURE": 0x12, "MON_NOX_ADSORBER": 0x13, "MON_PM_FILTER": 0x14,
    ]

    /// DTC status bits 4 and 6 (ISO 14229-1): the code's monitor has not completed since the codes were
    /// cleared / in this operation cycle. Readiness is per code on these vehicles.
    static let notCompletedSinceClear: UInt8 = 0x10
    static let notCompletedThisCycle: UInt8 = 0x40

    /// `19 56 33 <RGID>`.
    static func readinessGroupRequest(_ rgid: UInt8) -> [UInt8] { [readDTC, 0x56, emissionsGroup, rgid] }

    struct ReadinessGroup: Equatable {
        struct Code: Equatable, Identifiable {
            /// `P0420-00`, or `SPN n FMI m`.
            let code: String
            let status: UInt8
            var completedSinceClear: Bool { status & ObdOnUds.notCompletedSinceClear == 0 }
            var completedThisCycle: Bool { status & ObdOnUds.notCompletedThisCycle == 0 }
            var id: String { code }
        }

        let key: String
        let rgid: UInt8
        let ecu: String
        /// Every fault code the ECU monitors in this group, with its own readiness.
        let codes: [Code]
        /// The codes whose monitor has not completed since the codes were cleared: what the group waits for.
        var waiting: [Code] { codes.filter { !$0.completedSinceClear } }
        /// Nil when the ECU lists no code for the group: there is nothing to be complete.
        var complete: Bool? { codes.isEmpty ? nil : waiting.isEmpty }
    }

    /// The answer to `readinessGroupRequest`. Nil when it is not `59 56` for that group (a refusal, another
    /// group's answer, a malformed list).
    static func readinessGroup(_ payload: [UInt8], key: String, rgid: UInt8, ecu: String) -> ReadinessGroup? {
        guard let list = try? DataDecode.udsDTCList(payload), list.subfunction == 0x56, list.readinessGroup == rgid else { return nil }
        let j2012 = (list.format ?? DataDecode.dtcFormatJ2012) == DataDecode.dtcFormatJ2012
        let codes = list.dtcs.map { d in
            ReadinessGroup.Code(code: j2012 ? "\(OBD.j2012Code(d.bytes[0], d.bytes[1]))-\(Bytes.hx(Int(d.bytes[2])))" : d.code,
                                status: d.status)
        }
        return ReadinessGroup(key: key, rgid: rgid, ecu: ecu, codes: codes)
    }

    // MARK: - Extended data of one fault code (19 06)

    /// The regulated OBD extended data records (J1979-DA Annex I). 94–9F are reserved for later use.
    static let extendedRecords: [UInt8] = [0x90, 0x91, 0x92, 0x93]

    /// `19 06 <DTC> <record>`. Nil for a record outside the regulated range, or a code that is not three bytes.
    static func extendedDataRequest(_ dtc: [UInt8], record: UInt8) -> [UInt8]? {
        guard dtc.count == 3, (0x90...0x9F).contains(record) else { return nil }
        return [readDTC, 0x06] + dtc + [record]
    }

    struct ExtendedRecord: Equatable, Identifiable {
        struct Line: Equatable {
            let name: String
            let value: String
        }

        let record: UInt8
        /// The record's name from the data package, in the app's language.
        let name: String
        let lines: [Line]
        var id: UInt8 { record }
    }

    /// One record's answer as rows for the screen. Nil when it is not `59 06` for that record, or does not decode.
    /// Record 92 carries test results: each is scaled with the Mode 06 unit table, like a monitor test.
    static func extendedRecord(_ payload: [UInt8], record: UInt8, format: UInt8 = DataDecode.dtcFormatJ2012,
                               package: DataPackage = .bundled) -> ExtendedRecord? {
        let def = package.obdTables?.record(record)
        guard payload.count >= 7, payload[0] == 0x59, payload[1] == 0x06, payload[6] == record,
              let decoded = try? DataDecode.udsExtendedData(payload, record: def?.fields, format: format) else { return nil }
        let name = def.map { AppLanguage.pick($0.name, $0.nameTR) } ?? String(format: "%02X", Int(record))
        var lines: [ExtendedRecord.Line] = []
        if let results = decoded.results {
            for (n, r) in results.enumerated() {
                let unit = UInt8(exactly: r.uasid).flatMap { package.mode06Unit($0) }
                func shown(_ raw: Int) -> String {
                    guard let unit else { return String(raw) }
                    let text = DecodedText.number(DataDecode.mode06Value(raw, unit: unit))
                    return unit.unit.isEmpty ? text : "\(text) \(unit.unit)"
                }
                let label = unit.map { AppLanguage.pick($0.name, $0.nameTR) } ?? String(format: "UASID %02X", r.uasid)
                lines.append(.init(name: "\(n + 1). \(label)", value: "\(shown(r.value))  [\(shown(r.min)) … \(shown(r.max))]"))
            }
        } else if let fields = decoded.fields {
            let names = Dictionary((def?.fields ?? []).map { ($0.key, AppLanguage.pick($0.name, $0.nameTR)) }, uniquingKeysWith: { a, _ in a })
            lines = fields.map { .init(name: names[$0.key] ?? $0.key, value: DecodedText.value($0)) }
        }
        if lines.isEmpty, !decoded.data.isEmpty { lines = [.init(name: name, value: Bytes.hex(decoded.data).uppercased())] }
        return ExtendedRecord(record: record, name: name, lines: lines)
    }
}
