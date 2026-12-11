import Foundation

/// Manufacturer modules from the data package (`brands/<brand>/*.json`): which control units a make has,
/// and what can be read from them.
///
/// A brand file is data, and data must not be able to make this app write to a car. Three things hold that:
/// the package's schema can only express services 01, 21, 22 and 1A; `BrandRead.requestBytes` checks every
/// request against exactly that list again before it is handed to the adapter, whatever the file says; and
/// the adapter's own policy check sits behind both. A file edited to carry `2E…` produces a skipped row and
/// a reason, never a frame.
struct BrandECU: Decodable, Equatable {
    let key: String
    let name: String
    let nameTR: String?
    /// CAN request id (3 or 8 hex digits). Nil when the source does not give one.
    let tx: String?
    /// CAN response id. Nil when the source does not state it: such an ECU is not read.
    let rx: String?
    /// ISO-TP extended address byte (BMW D-CAN) or Toyota sub-address.
    let extAddr: String?
    /// obd_can, ms_can, kline or enet.
    let bus: String?
    let notes: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        key = try c.string("key")
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
        tx = c.optionalString("tx")?.uppercased()
        rx = c.optionalString("rx")?.uppercased()
        extAddr = c.optionalString("ext_addr")?.uppercased()
        bus = c.optionalString("bus")
        notes = c.optionalString("notes")
    }
}

struct BrandParameter: Decodable {
    let key: String
    let name: String
    let nameTR: String?
    /// Key of the ECU it is read from.
    let ecu: String
    /// The service the file declares, as hex text (`22`).
    let service: String
    /// The whole request as hex text, service byte first. Sent exactly as written or not at all.
    let request: String
    /// Response bytes before byte `A`. Nil = the length of the request (the echoed service + identifier).
    let skip: Int?
    /// The length the source expects. Informational: a shorter answer still decodes the fields it carries.
    let minBytes: Int?
    let fields: [FieldDef]
    /// `default` or `extended`.
    let session: String?
    let category: String?
    let confidence: String?
    let notes: String?
    /// The models the source found the row in (`Audi A3`). Empty = the whole make.
    let models: [String]
    /// The model years the row is for (`2019-`, `-2018`, `2015-2017`, a list of those). Nil = all.
    let years: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        key = try c.string("key")
        name = try c.string("name")
        nameTR = c.optionalString("name_tr")
        ecu = try c.string("ecu")
        models = (try? c.decodeIfPresent([String].self, forKey: AnyKey("models"))) ?? []
        years = c.optionalString("years")
        service = try c.string("service").uppercased()
        request = try c.string("request").uppercased()
        skip = c.optionalInt("skip")
        minBytes = c.optionalInt("min_bytes")
        fields = (try? c.decodeIfPresent(LossyList<FieldDef>.self, forKey: AnyKey("fields")))?.items ?? []
        session = c.optionalString("session")
        category = c.optionalString("category")
        confidence = c.optionalString("confidence")
        notes = c.optionalString("notes")
    }

    var needsExtendedSession: Bool { session == "extended" }
}

struct BrandFile: Decodable, PackageFile {
    let schema: Int
    let title: String?
    let brand: String
    let module: String?
    /// `verified` (read on one of our cars) or `community` (transcribed, not confirmed on a car). Required.
    let status: String
    let makes: [String]
    /// VIN prefixes (2 or 3 characters) that select the module automatically.
    let wmi: [String]
    let appliesTo: String?
    /// The licence of the file itself, where it is not the package's own (`CC-BY-SA-4.0` on an `obdb_*` file).
    let license: String?
    let ecus: LossyList<BrandECU>
    let parameters: LossyList<BrandParameter>
    var dropped: Int { ecus.dropped + parameters.dropped }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        schema = try c.decode(Int.self, forKey: AnyKey("schema"))
        title = c.optionalString("title")
        brand = try c.string("brand")
        module = c.optionalString("module")
        status = try c.string("status")
        makes = (try? c.decodeIfPresent([String].self, forKey: AnyKey("makes"))) ?? []
        wmi = ((try? c.decodeIfPresent([String].self, forKey: AnyKey("wmi"))) ?? []).map { $0.uppercased() }
        appliesTo = c.optionalString("applies_to")
        license = c.optionalString("license")
        ecus = try c.decode(LossyList<BrandECU>.self, forKey: AnyKey("ecus"))
        parameters = try c.decode(LossyList<BrandParameter>.self, forKey: AnyKey("parameters"))
    }
}

struct BrandModule: Identifiable {
    static let statuses: Set<String> = ["verified", "community"]

    /// Path inside the package, e.g. `brands/vag/meb_id.json`.
    let path: String
    let file: BrandFile
    /// Parameter key → position. A share-alike pack has a thousand rows, and they are looked up by key.
    private let positions: [String: Int]

    init(path: String, file: BrandFile) {
        self.path = path
        self.file = file
        var positions: [String: Int] = [:]
        for (n, parameter) in file.parameters.items.enumerated() where positions[parameter.key] == nil { positions[parameter.key] = n }
        self.positions = positions
    }

    /// `vag/meb_id`: stable, and what a manual choice is stored under.
    var id: String { BrandModule.id(path: path) }
    static func id(path: String) -> String { String(path.dropFirst("brands/".count).dropLast(".json".count)) }
    var brand: String { file.brand }
    var title: String { file.title ?? id }
    var ecus: [BrandECU] { file.ecus.items }
    var parameters: [BrandParameter] { file.parameters.items }
    /// Transcribed from an open-source project and not confirmed on a car. The UI must say so.
    var isCommunity: Bool { file.status != "verified" }
    /// A file with control units and no parameters (`renault/can_ecus`): an address table for a module
    /// scan. There is nothing in it to read, so it is not offered as a module.
    var isAddressingTable: Bool { parameters.isEmpty }

    func ecu(_ key: String) -> BrandECU? { ecus.first { $0.key == key } }
    func parameter(_ key: String) -> BrandParameter? { positions[key].map { file.parameters.items[$0] } }

    /// The VIN starts with one of the module's prefixes.
    func matches(vin: String?) -> Bool { BrandSelection.matches(vin: vin, wmi: file.wmi) }
}

/// What selection needs of a module: the whole file, or its entry in the index.
protocol BrandSelectable {
    var id: String { get }
    func matches(vin: String?) -> Bool
}

extension BrandModule: BrandSelectable {}

enum BrandSelection {
    /// The modules for one vehicle: those its VIN selects, then those chosen by hand (`chosen` holds module
    /// ids), each once, in package order. A hand choice always works — most EV modules have no VIN prefix
    /// on purpose, because a platform shares its prefixes with other cars.
    static func modules<M: BrandSelectable>(vin: String?, chosen: Set<String>, in all: [M]) -> [M] {
        all.filter { $0.matches(vin: vin) || chosen.contains($0.id) }
    }

    /// Whether the VIN (and not a hand choice) selected the module.
    static func isAutomatic<M: BrandSelectable>(_ module: M, vin: String?) -> Bool { module.matches(vin: vin) }

    static func matches(vin: String?, wmi: [String]) -> Bool {
        guard let vin = vin?.uppercased(), vin.count >= 3 else { return false }
        return wmi.contains { !$0.isEmpty && vin.hasPrefix($0) }
    }
}

enum BrandRead {
    /// The only services a brand file may cause to be sent: OBD current data, KWP2000
    /// ReadDataByLocalIdentifier, UDS ReadDataByIdentifier, KWP2000 ReadEcuIdentification.
    static let allowedServices: Set<UInt8> = [0x01, 0x21, 0x22, 0x1A]

    /// The extended diagnostic session a `session: extended` row asks for, and the default one it is left in.
    static let extendedSession: [UInt8] = [0x10, 0x03]
    static let defaultSession: [UInt8] = [0x10, 0x01]

    enum Skip: Equatable {
        /// The source does not give the response id, so an answer could not be attributed.
        case noResponseID
        case noRequestID
        /// Not on the OBD connector's CAN bus (`ms_can`, `kline`, `enet`).
        case bus(String)
        /// The ECU's ids are 29-bit and the connection is 11-bit, or the reverse.
        case idWidth(needs: Int)
        /// Extended (sub-)addressing is not read from brand files.
        case extendedAddressing
        /// The row needs `10 03` and the policy does not permit a read session.
        case sessionNotPermitted
        /// The request in the file is not one this app sends. The text says why.
        case invalidRequest(String)
        case unknownECU(String)
        /// The row needs `10 03` in the airbag / restraint control unit, which is only sent in Pro mode.
        case restraintECU
        /// The row needs `10 03` and the vehicle was moving when it was to be sent.
        case vehicleMoving
        /// The row needs `10 03` and the vehicle did not give its speed.
        case speedUnknown
        /// The control unit answered none of the rows it was asked on this connection, so it is not asked again.
        case ecuSilent
        /// This vehicle already said, on this connection, that it does not have the row (`7F .. 31`, or no data).
        case notOnThisVehicle

        /// Stable key for the strings files.
        var stringKey: String {
            switch self {
            case .noResponseID: return "BRAND_SKIP_NO_RX"
            case .noRequestID: return "BRAND_SKIP_NO_TX"
            case .bus: return "BRAND_SKIP_BUS"
            case .idWidth: return "BRAND_SKIP_ID_WIDTH"
            case .extendedAddressing: return "BRAND_SKIP_EXT_ADDR"
            case .sessionNotPermitted: return "BRAND_SKIP_SESSION"
            case .invalidRequest: return "BRAND_SKIP_REQUEST"
            case .unknownECU: return "BRAND_SKIP_ECU"
            case .restraintECU: return "BRAND_SKIP_RESTRAINT"
            case .vehicleMoving: return "BRAND_SKIP_MOVING"
            case .speedUnknown: return "BRAND_SKIP_SPEED_UNKNOWN"
            case .ecuSilent: return "BRAND_SKIP_ECU_SILENT"
            case .notOnThisVehicle: return "BRAND_SKIP_NOT_ON_VEHICLE"
            }
        }
    }

    struct Refused: Error, Equatable {
        let reason: String
    }

    /// The request bytes of a parameter, exactly as the file gives them — or a refusal. Checked here, not
    /// trusted from the schema: the text must be whole hex bytes, at least a service and one identifier
    /// byte, at most the seven bytes a single CAN frame carries, its first byte must be the service the row
    /// declares, and that service must be 01, 21, 22 or 1A. Nothing is added, padded or rewritten.
    static func requestBytes(_ parameter: BrandParameter) throws -> [UInt8] {
        let text = parameter.request
        guard !text.isEmpty, text.count % 2 == 0, Bytes.isHex(text), let bytes = Bytes.fromHex(text) else {
            throw Refused(reason: "request '\(text)' is not hex bytes")
        }
        guard let declared = UInt8(parameter.service, radix: 16), parameter.service.count == 2 else {
            throw Refused(reason: "service '\(parameter.service)' is not a service byte")
        }
        guard allowedServices.contains(declared) else {
            throw Refused(reason: "service \(parameter.service) is not a read a brand file may ask for")
        }
        guard bytes[0] == declared else {
            throw Refused(reason: "request \(text) does not start with the declared service \(parameter.service)")
        }
        guard bytes.count >= 2 else { throw Refused(reason: "request \(text) names no identifier") }
        guard bytes.count <= 7 else { throw Refused(reason: "request \(text) does not fit one CAN frame") }
        return bytes
    }

    /// The last line of defence, used by the adapter on every payload of a brand read: true only for the
    /// four read services.
    static func isPermitted(_ payload: [UInt8]) -> Bool {
        guard let service = payload.first, payload.count >= 2, payload.count <= 7 else { return false }
        return allowedServices.contains(service)
    }

    struct Step: Equatable {
        let parameter: String
        let request: [UInt8]
    }

    /// What will be asked of one ECU.
    struct ECUPlan: Equatable {
        let ecu: String
        let tx: String
        let rx: String
        /// Read in the default session.
        var steps: [Step] = []
        /// Read inside `10 03` … `10 01`. Empty when the policy does not permit the session.
        var extendedSteps: [Step] = []
    }

    struct Plan: Equatable {
        var ecus: [ECUPlan] = []
        /// Parameter key → why it is not read.
        var skipped: [String: Skip] = [:]
    }

    /// Why an ECU cannot be read on this connection; nil when it can.
    static func skip(_ ecu: BrandECU, headerLen: Int) -> Skip? {
        if let bus = ecu.bus, bus != "obd_can" { return .bus(bus) }
        guard let tx = ecu.tx else { return .noRequestID }
        guard let rx = ecu.rx else { return .noResponseID }
        if ecu.extAddr != nil { return .extendedAddressing }
        let wanted = headerLen == 8 ? 8 : 3
        guard tx.count == wanted, rx.count == wanted, Bytes.isHex(tx), Bytes.isHex(rx) else {
            return .idWidth(needs: tx.count == 8 || rx.count == 8 ? 29 : 11)
        }
        return nil
    }

    /// Whether a control unit is the airbag / restraint system, going by the key and names the file gives
    /// it (`srs`, `airbag`, `restraint`, BMW's `acsm`, Turkish "hava yastığı"). Whole words only: `srs_784`
    /// is one, a key that merely contains the letters is not.
    static func isRestraint(_ ecu: BrandECU) -> Bool {
        let text = ([ecu.key, ecu.name, ecu.nameTR ?? ""]).joined(separator: " ").lowercased()
        if text.contains("hava yast") { return true }
        let words = Set(text.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init))
        return !words.isDisjoint(with: ["srs", "airbag", "airbags", "restraint", "restraints", "acsm"])
    }

    /// Turns a module into requests, ECU by ECU in file order, and a reason for every row left out.
    /// `headerLen` is the connection's CAN id width in hex digits (3 or 8); `extendedSessionPermitted` is
    /// the policy's answer for `10 03` (`WritePolicy.isAllowedWithoutApproval`), asked by the caller so this stays pure.
    /// `pro` is the Pro-mode switch: without it no session change is sent to the airbag control unit, so
    /// its extended-session rows are left out with that reason (its default-session rows are still read).
    /// `only`, when given, limits the plan to those parameter keys: the others are neither asked nor
    /// listed as skipped. A module of a thousand rows is never read whole (`BrandRun`).
    static func plan(_ module: BrandModule, headerLen: Int, extendedSessionPermitted: Bool, pro: Bool = false,
                     only: Set<String>? = nil) -> Plan {
        var plan = Plan()
        var index: [String: Int] = [:]
        let ecus = Dictionary(module.ecus.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        for parameter in module.parameters {
            if let only, !only.contains(parameter.key) { continue }
            guard let ecu = ecus[parameter.ecu] else {
                plan.skipped[parameter.key] = .unknownECU(parameter.ecu)
                continue
            }
            if let reason = skip(ecu, headerLen: headerLen) {
                plan.skipped[parameter.key] = reason
                continue
            }
            let request: [UInt8]
            do {
                request = try requestBytes(parameter)
            } catch let refused as Refused {
                plan.skipped[parameter.key] = .invalidRequest(refused.reason)
                continue
            } catch {
                plan.skipped[parameter.key] = .invalidRequest("\(error)")
                continue
            }
            if parameter.needsExtendedSession && !extendedSessionPermitted {
                plan.skipped[parameter.key] = .sessionNotPermitted
                continue
            }
            if parameter.needsExtendedSession && !pro && isRestraint(ecu) {
                plan.skipped[parameter.key] = .restraintECU
                continue
            }
            guard let tx = ecu.tx, let rx = ecu.rx else { continue }
            let at: Int
            if let known = index[ecu.key] {
                at = known
            } else {
                at = plan.ecus.count
                index[ecu.key] = at
                plan.ecus.append(ECUPlan(ecu: ecu.key, tx: tx, rx: rx))
            }
            let step = Step(parameter: parameter.key, request: request)
            if parameter.needsExtendedSession {
                plan.ecus[at].extendedSteps.append(step)
            } else {
                plan.ecus[at].steps.append(step)
            }
        }
        return plan
    }

    enum Outcome: Equatable {
        case values([DataDecode.Value])
        /// `7F <service> <nrc>`.
        case refused(UInt8)
        /// Nothing came back.
        case silent
        /// Something came back that is not an answer to this request, or is too short to decode.
        case unreadable(String)
    }

    /// Decodes one answer. Byte `A` is the first byte after the echoed request (or after `skip` bytes); the
    /// answer must be the positive response to this very request — service + 0x40 and the same identifier —
    /// so a late frame for another request is not decoded as this one.
    static func decode(_ parameter: BrandParameter, request: [UInt8], response: [UInt8]?) -> Outcome {
        guard let response, !response.isEmpty else { return .silent }
        if response.count >= 3, response[0] == 0x7F, response[1] == request[0] { return .refused(response[2]) }
        guard response[0] == request[0] &+ 0x40, response.count >= request.count,
              Array(response[1..<request.count]) == Array(request.dropFirst())
        else { return .unreadable("not an answer to \(Bytes.hex(request))") }
        let skip = max(0, parameter.skip ?? request.count)
        guard skip <= response.count else { return .unreadable("answer shorter than its header") }
        let data = Array(response.dropFirst(skip))
        // `min_bytes` is the source's own length check and is not enforced: the reference decoder does not,
        // and a field whose bytes are missing is simply absent.
        do {
            return .values(try DataDecode.decodeFields(parameter.fields, data))
        } catch {
            return .unreadable("\(error)")
        }
    }
}
