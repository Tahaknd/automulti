import Foundation

/// What each ECU says it supports, kept per ECU.
///
/// A support bitmap is one ECU's statement about itself. On a car with an engine ECU and a transmission
/// ECU both answer `01 00`, with different bitmaps, and whichever frame arrives first is an accident of bus
/// timing. Taking only the first answer therefore let a transmission ECU hide the engine's PIDs. Here every
/// answer is kept under the ECU that gave it; the union says what can be asked, and the per-ECU sets say
/// whose answer to believe for a given identifier.
struct SupportMap: Equatable {
    /// Reply header → the identifiers that ECU announced (PIDs for Mode 01, monitor IDs for Mode 06).
    private(set) var byECU: [String: Set<UInt8>] = [:]

    /// The identifiers that only say "the next bitmap exists". They are support for a bitmap, not for data.
    static let bitmapIDs: Set<UInt8> = [0x20, 0x40, 0x60, 0x80, 0xA0, 0xC0, 0xE0]

    mutating func add(ecu: String, _ ids: Set<UInt8>) {
        byECU[ecu, default: []].formUnion(ids)
    }

    var isEmpty: Bool { byECU.values.allSatisfy(\.isEmpty) }

    /// Everything at least one ECU supports.
    var all: Set<UInt8> { byECU.values.reduce(into: Set<UInt8>()) { $0.formUnion($1) } }

    /// The ECUs that announced `id`, lowest address first.
    func ecus(supporting id: UInt8) -> [String] {
        byECU.filter { $0.value.contains(id) }.map(\.key).sorted()
    }

    /// The ECU that announced the most data identifiers; the lowest address on a tie. On nearly every car
    /// this is the engine ECU, and it is the one to summarise from when a single answer is wanted.
    var primary: String? {
        byECU.map { (ecu: $0.key, count: $0.value.subtracting(SupportMap.bitmapIDs).count) }
            .sorted { ($1.count, $0.ecu) < ($0.count, $1.ecu) }
            .first?.ecu
    }

    /// Whose answer to use for `id` when several ECUs replied: an ECU that announced it — the primary one
    /// when it did, otherwise the lowest address that did. An ECU answering for something it never announced
    /// is used only when nobody that announced it answered.
    func choose(_ responses: [EcuResponse], for id: UInt8) -> EcuResponse? {
        let announced = ecus(supporting: id)
        let candidates = responses.filter { announced.contains($0.source) }
        if let primary, let hit = candidates.first(where: { $0.source == primary }) { return hit }
        return candidates.min { $0.source < $1.source } ?? responses.first
    }
}

enum Discovery {
    /// Every bitmap identifier of a service, in walking order.
    static let bases: [UInt8] = [0x00, 0x20, 0x40, 0x60, 0x80, 0xA0, 0xC0, 0xE0]

    /// The answers to one bitmap request (`<service> <base>`), per ECU. Answers that are not that bitmap —
    /// a negative response, another identifier, a short frame — are left out.
    static func bitmaps(_ responses: [EcuResponse], service: UInt8, base: UInt8) -> [(ecu: String, ids: Set<UInt8>)] {
        responses.compactMap { r in
            let p = r.payload
            guard p.count >= 3, p[0] == service &+ 0x40, p[1] == base else { return nil }
            let ids = DataDecode.supportedBitmap(Array(p.dropFirst(2)), base: Int(base))
            return (r.source, Set(ids.compactMap { UInt8(exactly: $0) }))
        }
    }

    struct Result: Equatable {
        var support = SupportMap()
        /// Every reply header seen, including ECUs whose answer was not a bitmap.
        var responders: Set<String> = []
        /// The set the first-answer-only walk of earlier versions would have produced (bases 00-A0, the
        /// first frame of each reply, stopping at its own last bit). A vehicle without a VIN is recognised
        /// by a fingerprint of this set, so it has to keep coming out the same.
        var firstResponder: Set<UInt8> = []
    }

    /// Walks the support bitmaps of `service` (0x01 PIDs, 0x06 monitor IDs): base 00, then each next base
    /// for as long as some ECU's previous bitmap has its last bit set — the standard's own "there is more"
    /// flag — up to E0. Stopping after 20, as Mode 06 used to, never reached the misfire monitors A2-AD.
    /// `ask` sends one request and returns every ECU's answer; when it throws, the walk ends with what it has.
    static func walk(service: UInt8, ask: ([UInt8]) async throws -> [EcuResponse]) async -> Result {
        var result = Result()
        var legacyOpen = true
        for base in bases {
            guard let responses = try? await ask([service, base]) else { break }
            result.responders.formUnion(responses.map(\.source))
            let found = bitmaps(responses, service: service, base: base)
            for entry in found { result.support.add(ecu: entry.ecu, entry.ids) }

            // The old walk, replayed: the first frame only, and only if it is a full four-byte bitmap.
            if legacyOpen, base <= 0xA0, let first = responses.first, first.payload.count >= 6,
               let own = bitmaps([first], service: service, base: base).first {
                result.firstResponder.formUnion(own.ids)
                if !own.ids.contains(base &+ 0x20) { legacyOpen = false }
            } else {
                legacyOpen = false
            }

            let more = base < 0xE0 && found.contains { $0.ids.contains(base &+ 0x20) }
            if !more { break }
        }
        return result
    }
}
