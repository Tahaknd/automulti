import Foundation

/// The gateway installation list: the gateway (address 19, request 710 / reply 77A) answers DID 2A26
/// (fallback 04A3) with a bitmap that is said to name the control units the car was built with.
///
/// **How to read the bitmap is not verified.** The reading here — bit n, LSB first, byte by byte, is a
/// control unit at request id 0x700 + n — comes from one source (K1ngOfPugs/Bitwerk VAGKit `VWAddressing` /
/// `VehicleScanner`, MIT, reimplemented; the desktop's `module_scan` has the same rule and test vector).
/// On the one car it could be checked against it does not hold: an Audi A3 8Y (gateway GW2020 High),
/// 2026-12-11, answered `3D 00 00 00 02 08 42 8C 80 00 80 02 C8 00 30 40 04 10 40 02 00 40 00 …` (35
/// bytes, the same for 2A26 and 04A3), which this reading turns into 26 ids. A probe of every id
/// 700–775 on that car found 21 modules; of the 20 listed ids in that band 5 are among them (731, 73B,
/// 73F, 757, 767 — a random choice of 20 would hit 3.6 on average, and 5 or more in one case out of
/// four), 15 listed ids are silent, and 16 modules that are there (ESC 713, cluster 714, airbag 715,
/// A/C 746, central electrics 70E, infotainment 773 …) are not listed. Reading the bits MSB first, or as
/// the modules' diagnostic address words (01 engine, 03 brakes, 19 gateway …), with or without an offset
/// of one, fits no better (at most 5 of the 20 address words known for that car). So no mapping can be
/// stated from this evidence, and none is: the bitmap may index a table inside the gateway.
///
/// What follows from that: the list never replaces the catalogue. `scanPlan` puts the catalogue's
/// addresses first, all of them, and the ids only the list names last, to be probed with the short
/// timeout. Each scan logs the raw bitmap and which addresses answered, so the reading can be learnt from
/// more cars. Read-only: the list is an ordinary `22` read.
enum VAGGateway {
    static let request = "710"
    static let reply = "77A"
    static let listDIDs: [VAGScan.DID] = [.installationList, .installationListFallback]
    /// Listed, but not addressable with the +0x6A rule: 700 is the functional broadcast; 776/777 + 0x6A land
    /// on the engine and gearbox request ids.
    static let unaddressable: Set<Int> = [0x700, 0x776, 0x777]
    /// Engine and gearbox sit in the OBD band and are not in the bitmap; the gateway itself is always read.
    static let alwaysScanned = [0x7E0, 0x7E1, 0x710]

    /// VAG 11-bit addressing: the OBD band 7E0–7E7 answers on +8, the VW band 700–795 on +0x6A.
    static func responseID(_ req: Int) -> Int? {
        switch req {
        case 0x7E0...0x7E7: return req + 8
        case 0x700...0x795: return req + 0x6A
        default: return nil
        }
    }

    static func decode(_ bitmap: [UInt8]) -> [Int] {
        var ids: [Int] = []
        for (index, byte) in bitmap.enumerated() where byte != 0 {
            for bit in 0..<8 where (byte >> UInt8(bit)) & 1 == 1 {
                let id = 0x700 + index * 8 + bit
                if id <= 0x7BF { ids.append(id) }
            }
        }
        return ids
    }

    static func encode(_ ids: [Int], length: Int = 24) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: length)
        for id in ids {
            let n = id - 0x700
            if n >= 0, n < length * 8 { out[n / 8] |= 1 << UInt8(n % 8) }
        }
        return out
    }

    /// Catalogue ∪ list (see the note at the top): the catalogue's modules in their own order, every one
    /// of them whatever the list says, then the listed ids the catalogue does not have. Those are
    /// restricted to the band of the full sweep (`VAGCatalog.sweepRequests`): above 0x775 the reply id
    /// `req + 0x6A` falls among the OBD ids, where the engine and gearbox answer. No list: the catalogue.
    static func scanPlan(listed: [Int]?, catalog: [VAGModule]) -> (catalogue: [VAGModule], listedOnly: [VAGModule]) {
        let known = Set(catalog.compactMap { Int($0.req, radix: 16) })
        var seen = Set<Int>()
        var extra: [VAGModule] = []
        for id in listed ?? [] where !known.contains(id) && !unaddressable.contains(id)
            && VAGCatalog.sweepRequests.contains(id) && seen.insert(id).inserted {
            guard let resp = responseID(id) else { continue }
            let hex = String(format: "%03X", id)
            extra.append(VAGModule(req: hex, resp: String(format: "%03X", resp), vagAddress: nil,
                                   name: "Address \(hex)", nameTR: "Adres \(hex)", obdRange: false))
        }
        return (catalog, extra)
    }

    /// The first non-empty bitmap among the gateway's answers to `22 2A26` and `22 04A3`, as sent.
    static func rawList(from answers: [[EcuResponse]]) -> [UInt8]? {
        for (did, responses) in zip(listDIDs, answers) {
            if case .positive(let bitmap) = VAGScan.classify(responses, did: did), bitmap.contains(where: { $0 != 0 }) {
                return bitmap
            }
        }
        return nil
    }

    /// The listed set alone, as the scan used it until 2026-12 (it then replaced the catalogue, which lost
    /// most of a real car's modules). Kept for the codec's tests; the scan uses `scanPlan`.
    ///
    /// Engine, gearbox, gateway, then every listed id — named from the
    /// catalogue where it is known, generic otherwise; ids without a reply rule are skipped.
    static func plan(listed: [Int], catalog: [VAGModule]) -> [VAGModule] {
        var known: [Int: VAGModule] = [:]
        for m in catalog { if let r = Int(m.req, radix: 16) { known[r] = m } }
        var seen = Set<Int>()
        var out: [VAGModule] = []
        for id in alwaysScanned + listed where !unaddressable.contains(id) && seen.insert(id).inserted {
            if let m = known[id] { out.append(m); continue }
            guard let resp = responseID(id) else { continue }
            let hex = String(format: "%03X", id)
            out.append(VAGModule(req: hex, resp: String(format: "%03X", resp), vagAddress: nil,
                                 name: "Address \(hex)", nameTR: "Adres \(hex)", obdRange: false))
        }
        return out
    }

    /// The listed ids from the gateway's answers to `22 2A26` and `22 04A3` (in that order); nil when neither
    /// gave a non-empty bitmap.
    static func listed(from answers: [[EcuResponse]]) -> [Int]? {
        for (did, responses) in zip(listDIDs, answers) {
            if case .positive(let bitmap) = VAGScan.classify(responses, did: did) {
                let ids = decode(bitmap)
                if !ids.isEmpty { return ids }
            }
        }
        return nil
    }
}
