/// Renault / Dacia control units the generic module scan does not reach.
///
/// The generic scan asks every 11-bit request id 700–7F7 and listens on `request + 8`. Most Renault-group
/// modules answer on another id (request 745, reply 765; request 70C, reply 700), so that scan walks past
/// them. The data package carries the id pairs (`brands/renault/can_ecus.json`, an addressing table: which
/// ECUs a given car has is not in it); on a Renault or Dacia the scan asks those pairs too and keeps what
/// answers. Same requests as for any other module, `22` and `19` only, through the same `scanModule` gate.
import Foundation

enum RenaultECUs {
    /// The package's pairs the generic scan of this bus does not already ask, as scan modules, in table
    /// order. 11-bit only: on a 29-bit bus the generic scan already asks every `18DAxxF1` address, and the
    /// table's other 29-bit pairs are addressed to another tester (F2, F3, E6), which this app is not.
    static func extra(headerLen: Int, package: DataPackage = .bundled) -> [VAGModule] {
        guard headerLen == 3, let table = package.renaultCanECUs else { return [] }
        let generic = Set(VAGCatalog.generic(headerLen: 3).map { "\($0.req)>\($0.resp)" })
        var seen = Set<String>()
        return table.ecus.items.compactMap { ecu -> VAGModule? in
            guard ecu.tx.count == 3, ecu.rx.count == 3, let tx = Int(ecu.tx, radix: 16), let rx = Int(ecu.rx, radix: 16),
                  tx <= 0x7FF, rx <= 0x7FF, tx != rx,
                  // Never a request on the functional id, an OBD response id or a reserved id.
                  !VAGCatalog.notARequestID.contains(tx),
                  !generic.contains("\(ecu.tx)>\(ecu.rx)"),
                  seen.insert("\(ecu.tx)>\(ecu.rx)").inserted else { return nil }
            return VAGModule(req: ecu.tx, resp: ecu.rx, vagAddress: nil, name: ecu.name, nameTR: ecu.name, obdRange: false)
        }
    }

    /// Whether the table applies: a VIN whose manufacturer code the package lists for it.
    static func applies(vin: String?, package: DataPackage = .bundled) -> Bool {
        guard let vin, vin.count >= 3, let table = package.renaultCanECUs else { return false }
        return table.wmi.contains(String(vin.uppercased().prefix(3)))
    }

    /// A table pair names one module's own reply id, so any answer there (a refusal included: an older
    /// KWP2000 module turns down service 22 as a whole) is that module. Silence is nothing there.
    static func isPresent(_ responses: [EcuResponse]) -> Bool {
        responses.contains { !($0.payload.count >= 3 && $0.payload[0] == 0x7F && $0.payload[2] == 0x78) }
    }
}
