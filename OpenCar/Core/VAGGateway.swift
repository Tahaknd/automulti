import Foundation

/// The gateway installation list: the gateway (address 19, request 710 / reply 77A) answers DID 2A26
/// (fallback 04A3) with a bitmap that names control units the car was built with.
///
/// **The reading is supported by one car and not verified beyond it.** Bit n (LSB first, byte by byte)
/// is taken as the control unit at request id 0x710 + n; the two ids this gives that cannot be request
/// ids, 776 and 777, are the engine and the gearbox (776 / 777 + 0x6A are 7E0 / 7E1).
///
/// The evidence: an Audi A3 8Y (gateway GW2020 High), 2026-12-11, answered
/// `3D 00 00 00 02 08 42 8C 80 00 80 02 C8 00 30 40 04 10 40 02 00 40 00 …` (35 bytes, the same for 2A26
/// and 04A3): 26 set bits. A probe of every id 700–775 on that car found 21 modules, and engine and
/// gearbox answer on 7E0 / 7E1. Under this reading 16 of the 21 are listed (710 712 713 714 715 731 73B
/// 741 746 74A 74B 74F 757 767 769 773), 776 / 777 stand for the engine and gearbox, and no listed id
/// up to 777 is silent: 18 of 18. Not listed although they answer: 70A and 70E (below 710, so the bitmap
/// cannot name them), 732, 73E and 73F. Eight more bits (784 785 78E 792 79C 7A6 7A9 7BE under this
/// reading) are not explained; nothing is asked of them. The reading used until then, 0x700 + n
/// (K1ngOfPugs/Bitwerk VAGKit `VWAddressing`, MIT, reimplemented), names 5 of the 21 on that car and 15
/// silent ids, which is what a random choice would do.
///
/// What follows: the list never replaces the catalogue, because it misses modules that are there.
/// `scanPlan` puts the catalogue's addresses first, all of them, and the ids only the list names last,
/// to be probed with the short timeout. Each scan logs the raw bitmap and which addresses answered, so
/// the reading can be checked against more cars. Read-only: the list is an ordinary `22` read.
enum VAGGateway {
    static let request = "710"
    static let reply = "77A"
    static let listDIDs: [VAGScan.DID] = [.installationList, .installationListFallback]
    /// Not addressable with the +0x6A rule: 700 is the functional broadcast; 776/777 + 0x6A land on the
    /// engine and gearbox request ids (`decode` gives those two as 7E0 / 7E1).
    static let unaddressable: Set<Int> = [0x700, 0x776, 0x777]
    /// Engine, gearbox and the gateway itself are always read, whatever the list says.
    static let alwaysScanned = [0x7E0, 0x7E1, 0x710]
    /// The request id of bit 0.
    static let base = 0x710
    /// Bits that stand for the OBD-band ECUs.
    static let obdBits: [Int: Int] = [0x776: 0x7E0, 0x777: 0x7E1]

    /// VAG 11-bit addressing: the OBD band 7E0–7E7 answers on +8, the VW band 700–795 on +0x6A.
    static func responseID(_ req: Int) -> Int? {
        switch req {
        case 0x7E0...0x7E7: return req + 8
        case 0x700...0x795: return req + 0x6A
        default: return nil
        }
    }

    /// The listed request ids, in bitmap order (see the note at the top for the reading).
    static func decode(_ bitmap: [UInt8]) -> [Int] {
        var ids: [Int] = []
        for (index, byte) in bitmap.enumerated() where byte != 0 {
            for bit in 0..<8 where (byte >> UInt8(bit)) & 1 == 1 {
                let id = base + index * 8 + bit
                if id <= 0x7CF { ids.append(obdBits[id] ?? id) }
            }
        }
        return ids
    }

    static func encode(_ ids: [Int], length: Int = 24) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: length)
        let bits = Dictionary(uniqueKeysWithValues: obdBits.map { ($0.value, $0.key) })
        for id in ids {
            let n = (bits[id] ?? id) - base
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
