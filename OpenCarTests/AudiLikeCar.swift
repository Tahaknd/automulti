import XCTest
@testable import OpenCar

/// A scripted car modelled on the Audi A3 8Y sessions of 2026-12-11: the same protocol, the same two OBD
/// ECUs with the support bitmaps they announced, the same 23 control units at the catalogue's addresses,
/// and the gateway's installation list as that gateway sent it. Every value, name and number is made up
/// here; no VIN, part number or reading of the real car is in this file.
final class AudiLikeCar {
    /// A VW-group VIN shape (WAU = Audi) that belongs to no car.
    static let vin = "WAUZZZ8Y0NA900001"

    /// The Mode 01 support bitmaps of the two ECUs, base → four bytes, as announced.
    static let engineBitmaps: [UInt8: [UInt8]] = [
        0x00: [0xBE, 0x3E, 0xA8, 0x13], 0x20: [0x80, 0x07, 0xB0, 0x11], 0x40: [0xFE, 0xD0, 0xA4, 0x05],
        0x60: [0x6B, 0x09, 0x60, 0x01], 0x80: [0x00, 0x24, 0x00, 0x0D], 0xA0: [0x14, 0x00, 0x00, 0x00],
    ]
    static let gearboxBitmaps: [UInt8: [UInt8]] = [
        0x00: [0x98, 0x18, 0x00, 0x01], 0x20: [0x00, 0x00, 0x00, 0x01], 0x40: [0xC0, 0x80, 0x00, 0x00],
    ]

    static func pids(_ bitmaps: [UInt8: [UInt8]]) -> Set<UInt8> {
        var out = Set<UInt8>()
        for (base, bytes) in bitmaps {
            for (i, byte) in bytes.enumerated() {
                for bit in 0..<8 where byte & (0x80 >> UInt8(bit)) != 0 { out.insert(base &+ UInt8(i * 8 + bit + 1)) }
            }
        }
        return out
    }

    static let enginePIDs = pids(engineBitmaps)
    static let gearboxPIDs = pids(gearboxBitmaps)

    /// The gateway's answer to `22 2A26` and `22 04A3` (35 bytes).
    static let installationList: [UInt8] = [0x3D, 0x00, 0x00, 0x00, 0x02, 0x08, 0x42, 0x8C, 0x80, 0x00, 0x80, 0x02, 0xC8, 0x00,
                                            0x30, 0x40, 0x04, 0x10, 0x40, 0x02, 0x00, 0x40, 0x00] + [UInt8](repeating: 0, count: 12)

    /// Request id → what the module calls itself. The 21 addresses that answered a probe of 700–775 on
    /// the car, plus the gearbox on 7E1. The engine (7E0) answers `7F 22 11` to F197, as it did.
    static let modules: [String: String] = [
        "7E1": "Gearbox", "70A": "Park assist", "70E": "Body control", "710": "Gateway High", "712": "Steering",
        "713": "ESC", "714": "Cluster", "715": "Airbag", "731": "Column lock", "732": "Keyless", "73B": "Brake booster",
        "73E": "Door front L", "73F": "Door rear L", "741": "DC/DC", "746": "Climate", "74A": "Door front R",
        "74B": "Door rear R", "74F": "Camera", "757": "Radar", "767": "Telematics", "769": "Rear camera", "773": "Infotainment",
    ]
    /// Modules that answer `22 F197` with "response pending" before the answer (ESC and cluster did).
    static let pendingFirst: Set<String> = ["713", "714"]

    static func replyID(_ request: String) -> String {
        let id = Int(request, radix: 16) ?? 0
        return String(format: "%03X", id >= 0x7E0 ? id + 8 : id + 0x6A)
    }

    let stream = ScriptedStream()
    /// The VIN this car reports (another one for "a different car on the same adapter").
    var vin = AudiLikeCar.vin
    /// The engine is off and the ECUs have stopped answering: every OBD request gets NO DATA.
    var silent = false
    /// The ECUs answer only the first PID of a request with several (some do).
    var firstPIDOnly = false
    /// The ECUs do not answer a request with several PIDs at all.
    var ignoresMultiPID = false
    /// Commanded lambda as the engine ECU reports it (PID 44): 0x8000 is 1.0, 0xFFFF the top of the range.
    var lambdaRaw: [UInt8] = [0x80, 0x00]
    /// Fuel type (PID 51): 01 gasoline, 04 diesel.
    var fuelType: UInt8 = 0x01
    /// The list this car's gateway sends.
    var list = AudiLikeCar.installationList
    /// The gateway refuses both installation-list identifiers.
    var noList = false
    /// Catalogue addresses with nothing behind them on this car.
    var absent: Set<String> = []
    /// Modules that answer only when the adapter waits long (`ATST` of 0.5 s or more).
    var slow: Set<String> = []

    /// Data bytes of a PID from an ECU. The trims are one byte here, as on the car (the data package allows two).
    func data(_ pid: UInt8, ecu: String) -> [UInt8] {
        switch pid {
        case 0x0C: return [0x0E, 0x7E]          // 927.5 rpm
        case 0x0D: return [0x2A]                // 42 km/h
        case 0x05: return [0x7F]                // 87 °C
        case 0x06, 0x07, 0x08, 0x09: return [0x81]
        case 0x11: return [0x22]
        case 0x44: return lambdaRaw
        case 0x51: return [fuelType]
        case 0x1C: return [0x06]
        case 0x13: return [0x03]
        case 0x01, 0x41: return [0x00, 0x07, 0xE5, 0x00]
        case 0x42: return [0x36, 0xB0]          // 14.0 V
        case 0xA6: return [0x00, 0x01, 0x86, 0xA0]  // 10,000.0 km
        case 0x8B: return [0x7F, 0, 0, 0, 0, 0, 0]  // diesel aftertreatment: every value announced, all zero (as on the car)
        default:
            let n = TestData.package.pid(pid)?.bytes ?? 1
            return [UInt8](repeating: 0, count: n)
        }
    }

    private func functional(_ bytes: [UInt8]) -> String? {
        guard !silent, let service = bytes.first else { return nil }
        switch service {
        case 0x01:
            let asked = Array(bytes.dropFirst())
            guard !asked.isEmpty else { return nil }
            if asked.count > 1, ignoresMultiPID { return nil }
            var lines: [String] = []
            for (ecu, supported, bitmaps) in [("7E8", Self.enginePIDs, Self.engineBitmaps), ("7E9", Self.gearboxPIDs, Self.gearboxBitmaps)] {
                var answer: [UInt8] = [0x41]
                for pid in firstPIDOnly ? Array(asked.prefix(1)) : asked {
                    if pid % 0x20 == 0 {
                        if let bitmap = bitmaps[pid] { answer += [pid] + bitmap }
                    } else if supported.contains(pid) {
                        answer += [pid] + data(pid, ecu: ecu)
                    }
                }
                if answer.count > 1 { lines.append(SessionTests.isotp(ecu, answer)) }
            }
            return lines.isEmpty ? nil : lines.joined(separator: "\r")
        case 0x06:
            guard bytes.count == 2 else { return nil }
            let mid = bytes[1]
            if mid == 0xA0 { return "7E8 06 46 A0 78 00 00 00" }           // A2–A5: the misfire counters
            if mid % 0x20 == 0 { return "7E8 06 46 \(String(format: "%02X", mid)) 00 00 00 01" }
            guard (0xA2...0xA5).contains(mid) else { return nil }
            // Two tests per cylinder (0B average, 0C this cycle), counts, zero.
            return SessionTests.isotp("7E8", [0x46, mid, 0x0B, 0x24, 0, 0, 0, 0, 0xFF, 0xFF, mid, 0x0C, 0x24, 0, 0, 0, 0, 0xFF, 0xFF])
        case 0x09:
            guard bytes.count == 2 else { return nil }
            switch bytes[1] {
            case 0x00: return "7E8 06 49 00 54 40 00 00"
            case 0x02: return SessionTests.isotp("7E8", [0x49, 0x02, 0x01] + Array(vin.utf8))
            case 0x04: return SessionTests.isotp("7E8", [0x49, 0x04, 0x01] + Array("TESTCAL000000001".utf8))
            case 0x06: return "7E8 07 49 06 01 01 02 03 04"
            case 0x0A: return SessionTests.isotp("7E8", [0x49, 0x0A, 0x01] + Array("ECM-EngineControl".utf8) + [0, 0, 0])
            default: return nil
            }
        default:
            return nil
        }
    }

    private func physical(_ bytes: [UInt8], to request: String) -> String? {
        let reply = Self.replyID(request)
        if request == "7E0" { return bytes.first == 0x22 ? "7E8 03 7F 22 11" : "7E8 03 7F 19 11" }
        guard let name = Self.modules[request], !absent.contains(request) else { return nil }
        if slow.contains(request) {
            let wait = stream.sent.last { $0.hasPrefix("ATST") }.flatMap { Int($0.dropFirst(4), radix: 16) } ?? 0x32
            if wait < 0x7D { return nil }
        }
        func positive(_ payload: [UInt8]) -> String { SessionTests.isotp(reply, payload) }
        func text(_ s: String, _ n: Int) -> [UInt8] { Array(s.utf8.prefix(n)) + [UInt8](repeating: 0x20, count: max(0, n - s.utf8.count)) }
        switch bytes {
        case [0x22, 0xF1, 0x97]:
            let answer = positive([0x62, 0xF1, 0x97] + text(name, 13))
            return Self.pendingFirst.contains(request) ? "\(reply) 03 7F 22 78\r" + answer : answer
        case [0x22, 0xF1, 0x87]: return positive([0x62, 0xF1, 0x87] + text("0T0000\(request)A", 11))
        case [0x22, 0xF1, 0x89]: return positive([0x62, 0xF1, 0x89] + text("0001", 4))
        case [0x22, 0xF1, 0x91]: return positive([0x62, 0xF1, 0x91] + text("0T0000\(request)H", 11))
        case [0x22, 0xF1, 0x90]: return positive([0x62, 0xF1, 0x90] + [UInt8](repeating: 0x30, count: 17))   // not stored
        case [0x22, 0x06, 0x00]: return request == "713" ? "\(reply) 03 7F 22 31" : positive([0x62, 0x06, 0x00, 0x01, 0x02, 0x03])
        case [0x22, 0x2A, 0x26] where noList, [0x22, 0x04, 0xA3] where noList: return "\(reply) 03 7F 22 31"
        case [0x22, 0x2A, 0x26] where request == "710": return positive([0x62, 0x2A, 0x26] + list)
        case [0x22, 0x04, 0xA3] where request == "710": return positive([0x62, 0x04, 0xA3] + list)
        case [0x19, 0x01, 0xFF]:
            // The rear-left door did not state a format (sub-function not supported); the others said 01.
            // (The gearbox is made to keep quiet about it too, to have an OBD ECU without a stated format.)
            return ["73F", "7E1"].contains(request) ? "\(reply) 03 7F 19 12" : positive([0x59, 0x01, 0xFF, 0x01, 0x00, 0x00])
        case [0x19, 0x02, 0x2D]:
            switch request {
            case "73F": return positive([0x59, 0x02, 0x19, 0x03, 0x00, 0x39, 0x08])
            case "757": return positive([0x59, 0x02, 0xFF, 0x00, 0x05, 0x74, 0x28])
            case "73B": return positive([0x59, 0x02, 0xFF, 0x01, 0xA2, 0x00, 0x20])
            case "715": return positive([0x59, 0x02, 0x99, 0x81, 0x31, 0x01, 0x09])
            case "7E1": return "\(reply) 03 7F 19 78\r" + positive([0x59, 0x02, 0xFF, 0x07, 0x00, 0x00, 0x08])
            default: return positive([0x59, 0x02, 0xFF])
            }
        default:
            if bytes.first == 0x19 { return "\(reply) 03 7F 19 31" }
            if bytes.first == 0x22 { return "\(reply) 03 7F 22 31" }
            return nil
        }
    }

    init(search: Bool = true) {
        stream.script["ATZ"] = [.text("ELM327 v2.3\r\r>")]
        stream.script["STI"] = [.text("?\r\r>")]
        stream.script["ATDPN"] = [.text("A6\r\r>")]
        stream.responder = { [unowned self] command in
            let header = self.stream.sent.last { $0.hasPrefix("ATSH") }.map { String($0.dropFirst(4)) } ?? "7DF"
            let bytes = TestData.bytes(command)
            return header == "7DF" ? self.functional(bytes) : self.physical(bytes, to: header)
        }
        if search {
            // The adapter's own search: the first `01 00` is answered behind SEARCHING...
            let first = functional([0x01, 0x00]) ?? ""
            stream.script["0100"] = [.text("SEARCHING...\r" + first + "\r\r>"), .text(first + "\r\r>")]
        }
    }

    /// The catalogue as shipped, read from the source tree (a test has no app bundle).
    static func catalogue() throws -> VAGCatalog {
        try VAGCatalog.decode(Data(contentsOf: TestData.sourceRoot.appendingPathComponent("OpenCar/Resources/vag-module-catalog.json")))
    }

    // MARK: - The clone's clock

    /// What a sequence of commands costs on the adapter of those sessions (a Bluetooth ELM327 v2.3 clone):
    /// 33 ms per adapter command (the median of 359); a request nobody answers costs the adapter's own
    /// wait plus the link; an answered request costs `answered` — 0.1 s as measured while the adapter's
    /// adaptive timing was short, or the whole wait as the worst case (`nil`).
    static func seconds(_ sent: [String], silent: (String, String) -> Bool, answered: TimeInterval?) -> TimeInterval {
        var total = 0.0
        var wait = 0.2
        var header = "7DF"
        for command in sent {
            if command.hasPrefix("AT") || command.hasPrefix("ST") {
                total += 0.033
                if command.hasPrefix("ATSH") { header = String(command.dropFirst(4)) }
                if command.hasPrefix("ATST"), let n = Int(command.dropFirst(4), radix: 16) { wait = Double(n) * 0.004 }
            } else if silent(header, command) {
                total += wait + 0.06
            } else {
                total += answered ?? (wait + 0.06)
            }
        }
        return total
    }
}
