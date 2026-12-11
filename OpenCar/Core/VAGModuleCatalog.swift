/// The VAG (VW / Audi / Seat / Škoda / Cupra) module catalogue: the known request/response CAN IDs and a
/// friendly label for each, loaded from the bundled `vag-module-catalog.json`.
///
/// The catalogue is community knowledge, read offline and shipped in the bundle — the request ID and the
/// friendly name are a best-effort hint, not a guarantee. The one authoritative field is read live from the
/// module itself (DID F197), so a module whose friendly name here is wrong still shows what it actually
/// calls itself. Addressing rule, from the spec: `resp = req + 0x6A` in the VAG range (0x700–0x7DF), and
/// `resp = req + 0x08` in the OBD-legal range (0x7E0–0x7E7). See the JSON's own `note` and
/// `automulti.com/docs/manufacturer-diagnostics.md`.
import Foundation

/// One addressable control module. `req`/`resp` are 11-bit CAN IDs as uppercase hex, e.g. "710"/"77A".
struct VAGModule: Decodable, Identifiable, Equatable {
    let req: String
    let resp: String
    /// The VAG "address word" (01 = engine, 03 = ABS/ESP, …). Best-effort; nil when uncertain.
    let vagAddress: String?
    /// English friendly label. The module's own declaration (F197) is authoritative and read live.
    let name: String
    /// Turkish friendly label.
    let nameTR: String
    /// True for the two ISO 15765-4 OBD-legal addresses (7E0/7E1), where `resp = req + 0x08`.
    let obdRange: Bool

    var id: String { req }

    enum CodingKeys: String, CodingKey {
        case req, resp, name
        case vagAddress = "vag_address"
        case nameTR = "name_tr"
        case obdRange = "obd_range"
    }

    init(req: String, resp: String, vagAddress: String?, name: String, nameTR: String, obdRange: Bool) {
        self.req = req
        self.resp = resp
        self.vagAddress = vagAddress
        self.name = name
        self.nameTR = nameTR
        self.obdRange = obdRange
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        req = try c.decode(String.self, forKey: .req).uppercased()
        resp = try c.decode(String.self, forKey: .resp).uppercased()
        vagAddress = try c.decodeIfPresent(String.self, forKey: .vagAddress)
        name = try c.decode(String.self, forKey: .name)
        nameTR = try c.decodeIfPresent(String.self, forKey: .nameTR) ?? name
        obdRange = try c.decodeIfPresent(Bool.self, forKey: .obdRange) ?? false
    }
}

struct VAGCatalog: Decodable, Equatable {
    let family: String
    let modules: [VAGModule]

    enum CodingKeys: String, CodingKey { case family, modules }

    static func decode(_ data: Data) throws -> VAGCatalog {
        try JSONDecoder().decode(VAGCatalog.self, from: data)
    }

    /// The catalogue shipped in the app bundle. An empty catalogue is returned if the resource is missing
    /// or malformed rather than crashing: a scan with no catalogue simply finds nothing, which is harmless,
    /// whereas a crash on first use is not. In a debug build the failure is still made loud with
    /// `assertionFailure`, so a packaging mistake is caught before release.
    static func bundled(_ bundle: Bundle = .main) -> VAGCatalog {
        guard let url = bundle.url(forResource: "vag-module-catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            assertionFailure("vag-module-catalog.json is not in the app bundle")
            return VAGCatalog(family: "vag", modules: [])
        }
        do {
            return try decode(data)
        } catch {
            assertionFailure("vag-module-catalog.json did not decode: \(error)")
            return VAGCatalog(family: "vag", modules: [])
        }
    }

    init(family: String, modules: [VAGModule]) {
        self.family = family
        self.modules = modules
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        family = try c.decodeIfPresent(String.self, forKey: .family) ?? "vag"
        modules = try c.decode([VAGModule].self, forKey: .modules)
    }

    /// Every standard 11-bit physical address for a car of any make: request 0x700–0x7F7 answering on
    /// `req + 8`, the common ISO 15765 pairing (7E0/7E8 is the OBD case). Each module that answers names
    /// itself via F197; what uses another pairing is not found. Never sent on: the 7DF broadcast, the OBD
    /// response ids 7E8–7EF (ISO 15765-4 Table 7) and the reserved 7F4–7F6 / 7FA–7FB (ISO 15765-2 Annex B).
    static func generic(headerLen: Int = 3) -> [VAGModule] {
        if headerLen == 8 {
            // 29-bit (ISO 15765-4 normal fixed addressing): request 18DA<target>F1, reply 18DAF1<target>.
            // ECU addresses are 00–32 and 34–EF (ISO 15765-4 Table 5): 33 is the functional target, F0–FF
            // the testers' (F1 this one).
            return (0x00...0xEF).filter { $0 != 0x33 }.map { n in
                let role = n >= 0x10 && n <= 0x17 ? obdRole(0x7E0 + n - 0x10) : nil
                return VAGModule(
                    req: String(format: "18DA%02XF1", n), resp: String(format: "18DAF1%02X", n), vagAddress: nil,
                    name: role?.0 ?? "Address \(String(format: "%02X", n))",
                    nameTR: role?.1 ?? "Adres \(String(format: "%02X", n))",
                    obdRange: role != nil)
            }
        }
        return (0x700...0x7F7).filter { !notARequestID.contains($0) }.map { req in
            let role = obdRole(req)
            return VAGModule(
                req: String(format: "%03X", req),
                resp: String(format: "%03X", req + 8),
                vagAddress: nil,
                name: role?.0 ?? "Address \(String(format: "%03X", req))",
                nameTR: role?.1 ?? "Adres \(String(format: "%03X", req))",
                obdRange: role != nil)
        }
    }

    /// 11-bit ids a tester does not send a physical request on.
    static let notARequestID: Set<Int> = Set([0x7DF] + Array(0x7E8...0x7EF) + Array(0x7F4...0x7F6) + [0x7FA, 0x7FB])

    /// The legislated OBD addresses (ISO 15765-4 / SAE J1979): 7E0 (29-bit 0x10) is the engine ECU, 7E1 (0x11)
    /// usually the transmission. Their typical role until the module names itself (F197); same as the desktop.
    static func obdRole(_ req: Int) -> (String, String)? {
        switch req {
        case 0x7E0: ("Engine (OBD address)", "Motor (OBD adresi)")
        case 0x7E1: ("Transmission (OBD address)", "Şanzıman (OBD adresi)")
        default: nil
        }
    }

    /// BMW over D-CAN (the OBD port's CAN, an ELM327 with ATCEA such as a Vgate iCar Pro): request id 6F1 with the
    /// module's address as the first data byte, reply on 600 + address starting with F1. Addresses 0x01–0xEF
    /// without the functional DF — the desktop's ENET/D-CAN set. With a chassis code (G20 -> S18A) each address is
    /// labelled from the BMW catalogue (`BMWCatalog`): one variant by name, several as candidates; else by address.
    static func bmwDCAN(chassis: String? = nil, catalog: BMWCatalog? = BMWCatalog.bundled) -> [VAGModule] {
        let series = catalog?.series(forChassis: chassis)
        return (0x01...0xEF).filter { $0 != 0xDF }.map { a in
            let addr = "BMW 0x\(String(format: "%02X", a))"
            let label = series.flatMap { catalog?.label(series: $0, address: a) }.map { "\(addr) · \($0)" } ?? addr
            return VAGModule(
                req: String(format: "6F1:%02X", a),
                resp: String(format: "6%02X:F1", a),
                vagAddress: nil,
                name: label,
                nameTR: label,
                obdRange: false)
        }
    }

    /// Every request id 0x700–0x775, each paired with its `req + 0x6A` reply (0x76A–0x7DF), for the
    /// optional full sweep, including addresses the catalogue does not list. Not higher: above 0x775 the
    /// reply would fall into the OBD band (0x7E0+), where the engine and gearbox answer
    /// (`docs/manufacturer-diagnostics.md`, the desktop's band; AUD-29).
    static let sweepRequests = 0x700...0x775

    static func sweep() -> [VAGModule] {
        sweepRequests.map { req in
            VAGModule(
                req: String(format: "%03X", req),
                resp: String(format: "%03X", req + 0x6A),
                vagAddress: nil,
                name: "Address \(String(format: "%03X", req))",
                nameTR: "Adres \(String(format: "%03X", req))",
                obdRange: false)
        }
    }
}
