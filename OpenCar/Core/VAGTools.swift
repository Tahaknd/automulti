import Foundation

/// Offline VAG coding tools: pure functions over bytes and text. Nothing here talks to a vehicle.
///
/// A port of the desktop engine's `opencar/services/vag_tools.py`, with the same rules and the same test
/// vectors, so a result here and a result there are the same bytes. Facts come from the shared knowledge
/// base (automulti.com `docs/vag-coding-knowledge.json`) and its named sources:
/// - SVM key — obd-tools / Bitwerk VAGKit.
/// - Dataset / CarMenu checksum (CRC-16/CCITT-FALSE) — mrfixpl RMC datasets, verified on real blocks.
/// - MK60EC1 VIN bytes and bit-mirror checksums — Leproide/Bosch-MK60EC1-long-coding-builder, verified on
///   one car (A3 8P MY2009, 1K0907379AE).
/// - OBDeleven text backup layout — obd-tools / Bitwerk VAGKit.
enum VAGTools {
    enum ToolError: Error, Equatable, LocalizedError {
        case invalid(String)
        var errorDescription: String? { if case .invalid(let m) = self { return m } else { return nil } }
    }

    static func hexBytes(_ s: String) -> [UInt8]? {
        let digits = s.filter { $0.isHexDigit }
        guard !digits.isEmpty, digits.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        var i = digits.startIndex
        while i < digits.endIndex {
            let j = digits.index(i, offsetBy: 2)
            guard let b = UInt8(digits[i..<j], radix: 16) else { return nil }
            out.append(b)
            i = j
        }
        return out
    }

    static func spaced(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }

    // MARK: - SVM

    struct SVMKey: Equatable { let input: String; let isHex: Bool; let key: String }

    /// "Software version management" (1555 / B201A): the code from the "Confirmation of installation
    /// change" channel XOR 0xC9D2. Four characters are hex (answer in hex), five digits decimal.
    static func svmKey(_ code: String) throws -> SVMKey {
        let c = code.trimmingCharacters(in: .whitespaces)
        if c.count == 4, let v = UInt16(c, radix: 16) {
            return SVMKey(input: c, isHex: true, key: String(format: "%04x", v ^ 0xC9D2))
        }
        if c.count == 5, c.allSatisfy(\.isNumber), let v = Int(c) {
            return SVMKey(input: c, isHex: false, key: String(v ^ 0xC9D2))
        }
        throw ToolError.invalid(String(localized: "TOOLS_SVM_INVALID"))
    }

    // MARK: - Dataset / CarMenu

    struct DatasetCheck: Equatable { let ok: Bool; let expected: UInt16; let found: UInt16; let fixed: [UInt8] }

    /// `value + CRC16-CCITT-FALSE(value)`, big-endian: the form RMC/MMI dataset blocks are written in.
    static func datasetBlock(_ value: [UInt8]) -> [UInt8] { value + CRC16.ccittFalseBytes(value) }

    static func datasetVerify(_ block: [UInt8]) throws -> DatasetCheck {
        guard block.count >= 3 else { throw ToolError.invalid(String(localized: "TOOLS_DATASET_SHORT")) }
        let payload = Array(block.dropLast(2))
        let found = UInt16(block[block.count - 2]) << 8 | UInt16(block[block.count - 1])
        let expected = CRC16.ccittFalse(payload)
        return DatasetCheck(ok: found == expected, expected: expected, found: found, fixed: datasetBlock(payload))
    }

    // MARK: - MK60EC1 (ABS/ESP, address 03)

    static func mirror8(_ value: UInt8) -> UInt8 {
        var v = value, r: UInt8 = 0
        for _ in 0..<8 { r = (r << 1) | (v & 1); v >>= 1 }
        return r
    }

    /// (coding byte, VIN position 1-based, offset added to the character's ASCII value, mod 256)
    static let mk60VinBytes: [(byte: Int, position: Int, offset: Int)] = [
        (1, 7, 0x0A), (3, 8, 0xC2), (5, 13, 0x22 - 0x30), (7, 14, 0xFA - 0x30),
        (9, 15, 0x0B - 0x30), (11, 16, 0xE4 - 0x30), (13, 17, 0x19 - 0x30),
    ]
    /// (checksum byte, the configuration byte it mirrors)
    static let mk60Mirrors: [(byte: Int, source: Int)] = [(8, 0), (10, 2), (12, 4), (14, 6)]
    static let mk60Lengths: Set<Int> = [18, 19, 20]  // 36 / 38 / 40 hex digits

    struct MK60Row: Equatable { let byte: Int; let expected: UInt8; let found: UInt8; let rule: String
        var ok: Bool { expected == found } }

    static func isVIN(_ v: String) -> Bool {
        v.count == 17 && v.allSatisfy { ($0.isASCII && ($0.isNumber || $0.isUppercase)) && !"IOQ".contains($0) }
    }

    private static func mk60Inputs(_ codingHex: String, _ vin: String?) throws -> ([UInt8], [UInt8]?) {
        guard let coding = hexBytes(codingHex), mk60Lengths.contains(coding.count) else {
            throw ToolError.invalid(String(localized: "TOOLS_MK60_LENGTH"))
        }
        let v = vin?.trimmingCharacters(in: .whitespaces).uppercased() ?? ""
        if v.isEmpty { return (coding, nil) }
        guard isVIN(v) else { throw ToolError.invalid(String(localized: "TOOLS_VIN_INVALID")) }
        return (coding, Array(v.utf8))
    }

    private static func mk60Expected(_ coding: [UInt8], _ vin: [UInt8]?) -> [MK60Row] {
        var rows: [MK60Row] = []
        if let vin {
            for r in mk60VinBytes {
                let ch = vin[r.position - 1]
                let want = UInt8((Int(ch) + r.offset) & 0xFF)
                rows.append(MK60Row(byte: r.byte, expected: want, found: coding[r.byte],
                                    rule: "VIN \(r.position) ('\(Character(UnicodeScalar(ch)))')"))
            }
        }
        for m in mk60Mirrors {
            rows.append(MK60Row(byte: m.byte, expected: mirror8(coding[m.source]), found: coding[m.byte],
                                rule: "mirror(byte \(m.source))"))
        }
        return rows.sorted { $0.byte < $1.byte }
    }

    /// Which VIN-derived and checksum bytes match. Without a VIN only the checksums are checked.
    static func mk60Check(_ codingHex: String, vin: String?) throws -> [MK60Row] {
        let (coding, v) = try mk60Inputs(codingHex, vin)
        return mk60Expected(coding, v)
    }

    /// Puts this car's VIN bytes into a coding and recomputes the checksums; configuration bytes are kept.
    /// A proposal to review — ABS/ESP is a safety system and writing happens elsewhere, backed up.
    static func mk60Build(_ codingHex: String, vin: String) throws -> [UInt8] {
        let (coding, v) = try mk60Inputs(codingHex, vin)
        guard let v else { throw ToolError.invalid(String(localized: "TOOLS_VIN_INVALID")) }
        var out = coding
        for r in mk60Expected(out, v) where mk60VinBytes.contains(where: { $0.byte == r.byte }) {
            out[r.byte] = r.expected
        }
        for m in mk60Mirrors { out[m.byte] = mirror8(out[m.source]) }
        return out
    }

    // MARK: - VIN CRC (Renault)

    /// The "CRC VIN" value Renault ECUs store beside the VIN (ddt4all, spec §18.4): CRC-16/X-25 over the 17
    /// ASCII characters, as 4 hex digits with the two bytes swapped. A calculator; it writes nothing.
    static func vinCRC(_ vin: String) throws -> String {
        let v = vin.trimmingCharacters(in: .whitespaces).uppercased()
        guard isVIN(v) else { throw ToolError.invalid(String(localized: "TOOLS_VIN_INVALID")) }
        let h = String(format: "%04X", CRC16.x25(Array(v.utf8)))
        return String(h.suffix(2)) + String(h.prefix(2))
    }

    // MARK: - Write guards

    /// Control units where a wrong coding changes how the car brakes, steers, protects or starts (request CAN
    /// ids). A write there needs an explicit safety acknowledgement on top of Pro mode and per-action approval.
    /// Same list as the desktop's `vag_tools.SAFETY_CRITICAL_MODULES`. These are VW-group addresses: whether a
    /// scanned module of any make needs the acknowledgement is `ModuleSafety.critical`, which uses this list
    /// for a VW-group unit only.
    static let safetyCriticalModules: [String: String] = [
        "7E0": "engine", "7E1": "transmission", "712": "steering assist", "713": "ABS / ESP",
        "715": "airbag", "731": "steering column lock", "732": "keyless entry / start",
        "73B": "brake booster", "74F": "front camera", "757": "adaptive cruise radar",
    ]

    static func safetyCritical(_ moduleReq: String) -> String? { safetyCriticalModules[moduleReq.uppercased()] }

    /// Module rules a new coding must keep (empty = nothing to object to). Rules apply only where the module's
    /// *current* coding demonstrably follows them, so an ABS on 03 that is not an MK60EC1 is never blocked:
    /// if the current coding passes the MK60EC1 mirror checksums the new one must too, and if it also carries
    /// this car's VIN bytes the new one must keep them. Same rules as the desktop's `coding_write_guard`.
    static func codingWriteGuard(vagAddress: String?, oldHex: String, newHex: String, vin: String?) -> [String] {
        guard vagAddress?.uppercased() == "03",
              let oldRows = try? mk60Check(oldHex, vin: nil),
              let newRows = try? mk60Check(newHex, vin: nil) else { return [] }
        var problems: [String] = []
        if oldRows.allSatisfy(\.ok), !newRows.allSatisfy(\.ok) {
            problems.append("MK60EC1 checksum bytes \(newRows.filter { !$0.ok }.map(\.byte)) no longer mirror their configuration bytes")
        }
        if let vin, let oldV = try? mk60Check(oldHex, vin: vin), let newV = try? mk60Check(newHex, vin: vin),
           oldV.allSatisfy(\.ok) {
            let bad = newV.filter { !$0.ok && $0.rule.hasPrefix("VIN") }.map(\.byte)
            if !bad.isEmpty { problems.append("MK60EC1 VIN bytes \(bad) do not match this car's VIN") }
        }
        return problems
    }

    // MARK: - OBDeleven text backup

    struct BackupAdaptation: Equatable { let path: [String]; let value: String }
    struct BackupUnit: Equatable, Identifiable {
        let address: String
        var name: String?
        var partNumber: String?
        var software: String?
        var coding: String?
        var adaptations: [BackupAdaptation] = []
        var id: String { address }
    }
    struct Backup: Equatable { var vin: String?; var car: String?; var mileage: String?; var units: [BackupUnit] }

    static func parseObdElevenBackup(_ text: String) throws -> Backup {
        var backup = Backup(units: [])
        var current: Int?  // index into backup.units
        var inAdaptation = false
        var adaptIndent = 0
        var pendingCoding = false
        var stack: [(indent: Int, key: String)] = []

        func field(_ line: String, _ name: String) -> String? {
            guard line.hasPrefix(name + ":") else { return nil }
            return String(line.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces)
        }

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let indent = raw.prefix { $0 == " " || $0 == "\t" }.count
            if line.hasPrefix("---") {
                current = nil; inAdaptation = false; pendingCoding = false; stack = []
                continue
            }
            if let rest = field(line, "Control unit") {
                let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
                guard let addr = parts.first, addr.count <= 2, addr.allSatisfy(\.isHexDigit) else { continue }
                let pad = addr.count == 1 ? "0" + addr : addr
                backup.units.append(BackupUnit(address: pad.uppercased(), name: parts.count > 1 ? parts[1] : nil))
                current = backup.units.count - 1
                inAdaptation = false; pendingCoding = false; stack = []
                continue
            }
            if pendingCoding, let i = current {
                let hx = line.filter { !$0.isWhitespace }
                if !hx.isEmpty, hx.allSatisfy(\.isHexDigit) { backup.units[i].coding = hx.uppercased() }
                pendingCoding = false
                continue
            }
            if inAdaptation, let i = current, indent > adaptIndent {
                while let last = stack.last, last.indent >= indent { stack.removeLast() }
                if line.hasSuffix(":") {
                    stack.append((indent, String(line.dropLast()).trimmingCharacters(in: .whitespaces)))
                } else {
                    backup.units[i].adaptations.append(BackupAdaptation(path: stack.map(\.key), value: line))
                }
                continue
            }
            if line == "Adaptation:", current != nil {
                inAdaptation = true; adaptIndent = indent; stack = []
                continue
            }
            inAdaptation = false
            if let i = current {
                if let v = field(line, "Long coding") {
                    let hx = v.filter { !$0.isWhitespace }
                    if hx.isEmpty { pendingCoding = true } else if hx.allSatisfy(\.isHexDigit) {
                        backup.units[i].coding = hx.uppercased()
                    }
                } else if let v = field(line, "Part number") {
                    backup.units[i].partNumber = v.isEmpty ? nil : v
                } else if let v = field(line, "Software version") {
                    backup.units[i].software = v.isEmpty ? nil : v
                }
            } else if let v = field(line, "VIN") {
                backup.vin = v
            } else if let v = field(line, "Car") {
                backup.car = v
            } else if let v = field(line, "Mileage") {
                backup.mileage = v
            }
        }
        guard !backup.units.isEmpty else { throw ToolError.invalid(String(localized: "TOOLS_BACKUP_EMPTY")) }
        return backup
    }
}
