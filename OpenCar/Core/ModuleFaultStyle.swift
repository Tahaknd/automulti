import Foundation

/// How the fault codes of a module scan are shown, so that one car reads the same in every module.
///
/// A module's three DTC bytes are an SAE J2012 code only when the module says so (`19 01`,
/// DTCFormatIdentifier 00 or 04). On an Audi A3 8Y the body and chassis modules state format 01 (ISO
/// 14229-1: the manufacturer's own numbers) and were shown as `0x813101`; the rear-left door module did
/// not answer `19 01`, so its bytes `03 00 39` were read as J2012 and shown as `P0300-39` with the
/// ignition/misfire wording: a random misfire reported by a door. The rules:
///
/// - The OBD powertrain ECUs (request ids 7E0–7E7) are left alone: their codes are J2012 codes by
///   regulation, with the standard titles.
/// - Any other module gets a generic J2012 title only when it stated a J2012 format itself. One that
///   stated another format, or none, never does: its row says "manufacturer-specific code".
/// - When the car is one whose modules use their manufacturer's numbers (a VW-group car on UDS, or any
///   car where a module outside the OBD range states a non-J2012 format), a module that stated no format
///   is shown like the others: the three bytes as sent (`0x030039`), the last one named as the failure
///   type (ISO 14229-1 gives it that meaning under format 01 as well).
enum ModuleFaultStyle {
    /// The format a manufacturer's own numbers are rendered under (ISO 14229-1 DTC format).
    static let manufacturerFormat: UInt8 = 0x01

    /// Request ids of the OBD powertrain ECUs on 11-bit CAN (ISO 15765-4).
    static func isOBDModule(req: String) -> Bool {
        guard req.count == 3, let id = Int(req, radix: 16) else { return false }
        return (0x7E0...0x7E7).contains(id)
    }

    static func statedJ2012(_ format: UInt8?) -> Bool { format.map(UDS.j2012Formats.contains) ?? false }

    /// Whether a generic J2012 title, and the J2012 area wording, may stand beside this module's codes.
    static func titlesApply(req: String, format: UInt8?) -> Bool {
        isOBDModule(req: req) || statedJ2012(format)
    }

    /// Whether this car's modules use their manufacturer's numbers.
    static func manufacturerStyle(_ modules: [VAGModuleResult]) -> Bool {
        modules.contains { m in
            guard m.bmw == nil, !isOBDModule(req: m.req) else { return false }
            return m.vw || (m.dtcFormat != nil && !statedJ2012(m.dtcFormat))
        }
    }

    /// The code of one fault as shown for its module.
    static func code(_ fault: UDSFault, req: String, format: UInt8?, manufacturerStyle: Bool) -> String {
        guard manufacturerStyle, format == nil, !isOBDModule(req: req),
              let bytes = VAGTools.hexBytes(fault.raw), bytes.count == 3 else { return fault.code }
        return UDS.render(bytes[0], bytes[1], bytes[2], format: manufacturerFormat)
    }

    /// The modules with their codes rendered alike; nil when nothing changes.
    static func unified(_ modules: [VAGModuleResult]) -> [VAGModuleResult]? {
        let style = manufacturerStyle(modules)
        guard style else { return nil }
        var changed = false
        var out = modules
        for i in out.indices where out[i].bmw == nil && out[i].dtcFormat == nil && !isOBDModule(req: out[i].req) {
            let faults = out[i].faults.map { f -> UDSFault in
                let shown = code(f, req: out[i].req, format: nil, manufacturerStyle: style)
                return shown == f.code ? f : UDSFault(code: shown, raw: f.raw, status: f.status, ecu: f.ecu)
            }
            if faults != out[i].faults {
                out[i].faults = faults
                changed = true
            }
        }
        return changed ? out : nil
    }
}

extension VAGModuleResult {
    /// Whether this module's codes may carry generic J2012 titles (`ModuleFaultStyle.titlesApply`).
    var faultTitlesApply: Bool { ModuleFaultStyle.titlesApply(req: req, format: dtcFormat) }
}
