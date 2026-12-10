import Foundation

/// ISO 14229-1 Annex C identification DIDs (F180–F19F) and the DTC snapshot record (`19 04`): standard on every
/// make. The same table and decoding live in the desktop engine (`opencar/protocols/uds_ident.py`); keep the two
/// in step. A module answers the DIDs it implements; the rest are left out, never invented.
enum UDSIdent {
    struct Info {
        let key: String
        let label: String
        let labelTR: String
    }

    /// In ISO order, which is also the display order.
    ///
    /// Which DIDs are asked for, and the key each is stored under, are fixed here: the first is what goes
    /// on the wire and the second is shared with the desktop. The names shown come from the data package
    /// (`uds/dids.json`), which holds the same strings; the ones written below are used when it cannot be read.
    static let dids: [(UInt16, Info)] = builtin.map { did, info in
        guard let entry = DataPackage.bundled.did(did), entry.last == nil else { return (did, info) }
        return (did, Info(key: info.key, label: entry.name, labelTR: entry.nameTR ?? info.labelTR))
    }

    static let builtin: [(UInt16, Info)] = [
        (0xF180, Info(key: "boot_software", label: "Boot software", labelTR: "Önyükleme yazılımı")),
        (0xF181, Info(key: "application_software", label: "Application software", labelTR: "Uygulama yazılımı")),
        (0xF182, Info(key: "application_data", label: "Application data", labelTR: "Uygulama verisi")),
        (0xF183, Info(key: "boot_fingerprint", label: "Boot software fingerprint", labelTR: "Önyükleme yazılımı parmak izi")),
        (0xF184, Info(key: "application_fingerprint", label: "Application software fingerprint", labelTR: "Uygulama yazılımı parmak izi")),
        (0xF185, Info(key: "data_fingerprint", label: "Application data fingerprint", labelTR: "Uygulama verisi parmak izi")),
        (0xF186, Info(key: "session", label: "Active diagnostic session", labelTR: "Etkin teşhis oturumu")),
        (0xF187, Info(key: "part_number", label: "Manufacturer spare part number", labelTR: "Üretici yedek parça numarası")),
        (0xF188, Info(key: "ecu_software_number", label: "Manufacturer ECU software number", labelTR: "Üretici ECU yazılım numarası")),
        (0xF189, Info(key: "software", label: "Manufacturer ECU software version", labelTR: "Üretici ECU yazılım sürümü")),
        (0xF18A, Info(key: "supplier", label: "System supplier", labelTR: "Sistem tedarikçisi")),
        (0xF18B, Info(key: "manufactured", label: "ECU manufacturing date", labelTR: "ECU üretim tarihi")),
        (0xF18C, Info(key: "serial", label: "ECU serial number", labelTR: "ECU seri numarası")),
        (0xF18D, Info(key: "functional_units", label: "Supported functional units", labelTR: "Desteklenen işlev birimleri")),
        (0xF18E, Info(key: "kit_part_number", label: "Manufacturer kit assembly part number", labelTR: "Üretici kit montaj parça numarası")),
        (0xF190, Info(key: "vin", label: "VIN", labelTR: "Şasi numarası (VIN)")),
        (0xF191, Info(key: "hardware", label: "Manufacturer ECU hardware number", labelTR: "Üretici ECU donanım numarası")),
        (0xF192, Info(key: "supplier_hardware", label: "Supplier ECU hardware number", labelTR: "Tedarikçi ECU donanım numarası")),
        (0xF193, Info(key: "supplier_hardware_version", label: "Supplier ECU hardware version", labelTR: "Tedarikçi ECU donanım sürümü")),
        (0xF194, Info(key: "supplier_software", label: "Supplier ECU software number", labelTR: "Tedarikçi ECU yazılım numarası")),
        (0xF195, Info(key: "supplier_software_version", label: "Supplier ECU software version", labelTR: "Tedarikçi ECU yazılım sürümü")),
        (0xF196, Info(key: "type_approval", label: "Exhaust regulation / type approval number", labelTR: "Emisyon / tip onay numarası")),
        (0xF197, Info(key: "system_name", label: "System name or engine type", labelTR: "Sistem adı veya motor tipi")),
        (0xF198, Info(key: "repair_shop_code", label: "Repair shop code / tester serial", labelTR: "Servis kodu / test cihazı seri no")),
        (0xF199, Info(key: "programming_date", label: "Programming date", labelTR: "Programlama tarihi")),
        (0xF19A, Info(key: "calibration_shop_code", label: "Calibration shop code / equipment serial", labelTR: "Kalibrasyon servis kodu")),
        (0xF19B, Info(key: "calibration_date", label: "Calibration date", labelTR: "Kalibrasyon tarihi")),
        (0xF19C, Info(key: "calibration_software", label: "Calibration equipment software", labelTR: "Kalibrasyon cihazı yazılımı")),
        (0xF19D, Info(key: "installation_date", label: "ECU installation date", labelTR: "ECU takılma tarihi")),
        (0xF19E, Info(key: "odx_file", label: "ODX file", labelTR: "ODX dosyası")),
        (0xF19F, Info(key: "entity", label: "Entity", labelTR: "Varlık")),
    ]
    static let dateDIDs: Set<UInt16> = [0xF18B, 0xF199, 0xF19B, 0xF19D]
    static let binaryDIDs: Set<UInt16> = [0xF183, 0xF184, 0xF185, 0xF18D]

    static func info(_ did: UInt16) -> Info? { dids.first { $0.0 == did }?.1 }

    static func request(_ did: UInt16) -> [UInt8] { [0x22, UInt8(did >> 8), UInt8(did & 0xFF)] }

    private static func bcd(_ b: UInt8) -> Int? {
        let hi = Int(b >> 4), lo = Int(b & 0x0F)
        return hi < 10 && lo < 10 ? hi * 10 + lo : nil
    }

    /// BCD `YY MM DD` or `YYYY MM DD` → ISO date; nil when it is not a valid BCD date.
    static func decodeDate(_ data: [UInt8]) -> String? {
        let digits = data.map(bcd)
        guard !digits.contains(where: { $0 == nil }) else { return nil }
        let d = digits.compactMap { $0 }
        let year: Int, month: Int, day: Int
        switch d.count {
        case 3: (year, month, day) = (2000 + d[0], d[1], d[2])
        case 4: (year, month, day) = (d[0] * 100 + d[1], d[2], d[3])
        default: return nil
        }
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func printable(_ data: [UInt8]) -> String? {
        var bytes = data
        while let last = bytes.last, last == 0 || last == 0x20 { bytes.removeLast() }
        guard !bytes.isEmpty, bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return nil }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    static func hex(_ data: [UInt8], separator: String = "") -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: separator)
    }

    /// Readable value of one identification DID; nil for an empty answer or an all-zero VIN.
    static func decode(_ did: UInt16, _ data: [UInt8]) -> String? {
        guard !data.isEmpty else { return nil }
        if did == 0xF186 { return String(data[0]) }
        if dateDIDs.contains(did), let date = decodeDate(data) { return date }
        if did == 0xF190 {
            guard let text = printable(data), !Set(text).isSubset(of: ["0", " "]) else { return nil }
            return text
        }
        if !binaryDIDs.contains(did), let text = printable(data) { return text }
        return hex(data)
    }

    struct Entry: Identifiable, Equatable {
        let did: UInt16
        let value: String?
        let hex: String
        var id: UInt16 { did }
        var didText: String { String(format: "%04X", did) }

        func label(turkish: Bool) -> String {
            guard let info = UDSIdent.info(did) else { return "DID \(didText)" }
            return turkish ? info.labelTR : info.label
        }
    }

    /// The positive answer `62 <did> <data>` among a module's replies → its data; nil otherwise.
    static func data(_ responses: [EcuResponse], did: UInt16) -> [UInt8]? {
        for r in responses {
            let p = r.payload
            if p.count > 3, p[0] == 0x62, p[1] == UInt8(did >> 8), p[2] == UInt8(did & 0xFF) {
                return Array(p.dropFirst(3))
            }
        }
        return nil
    }

    static func entry(_ did: UInt16, _ data: [UInt8]) -> Entry {
        Entry(did: did, value: decode(did, data), hex: hex(data, separator: " "))
    }
}

// MARK: - DTC snapshot (19 04)

/// What a module froze with one fault (ISO 14229 `19 04 <dtc> FF`, any make): `59 04 <dtc> <status>` then
/// records of `<number> <identifier count> <DID> <data>…`. A DID's data length is the manufacturer's, so only
/// the first record's header and first DID are certain; when it holds one DID, `data` is everything after it
/// (it may run on into a later record). The whole reply stays in `raw`. Same fields as the desktop.
struct FaultSnapshot: Equatable {
    var records: Int = 0
    var record: Int?
    var identifiers: Int?
    var firstDID: String?
    var data: [UInt8]?
    var raw: [UInt8]

    static func request(dtc: [UInt8]) -> [UInt8] { [0x19, 0x04] + dtc + [0xFF] }

    static func parse(_ payload: [UInt8], dtc: [UInt8]) -> FaultSnapshot? {
        guard payload.count >= 6, payload[0] == 0x59, payload[1] == 0x04, Array(payload[2..<5]) == dtc else {
            return nil
        }
        let body = Array(payload.dropFirst(6))
        var s = FaultSnapshot(raw: body)
        guard body.count >= 2 else { return s }  // the module keeps no snapshot for this fault
        s.records = 1
        s.record = Int(body[0])
        s.identifiers = Int(body[1])
        if body.count >= 4 {
            s.firstDID = UDSIdent.hex(Array(body[2..<4]))
            if body[1] == 1 { s.data = Array(body.dropFirst(4)) }
        }
        return s
    }

    /// From the module's answers to `19 04 <dtc> FF`; nil when it did not offer it.
    static func from(_ responses: [EcuResponse], dtc: [UInt8]) -> FaultSnapshot? {
        for r in responses { if let s = parse(r.payload, dtc: dtc) { return s } }
        return nil
    }

    /// "DID DD01 = 00 2A" — the first identifier and what followed it.
    var summary: String {
        guard let firstDID else { return "" }
        guard let data else { return "DID \(firstDID)" }
        let text = UDSIdent.hex(data, separator: " ")
        return "DID \(firstDID) = " + (text.count > 40 ? String(text.prefix(40)) + "…" : text)
    }
}
