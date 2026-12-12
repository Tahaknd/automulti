import Foundation

/// The approval of a write: single use, and bound to the exact list of writes the app built and showed.
///
/// A write is two steps (the desktop's `services/write_approval.py`):
///
/// 1. *prepare* — nothing is sent to change anything. The app checks the gates, reads what is in the module
///    now, builds the complete list — module, identifier, the exact new bytes and the bytes expected in the
///    module now, for every write — and issues one token for that list (`issue`).
/// 2. *run* — only the token is handed in (`consume`). It is accepted once, within 60 s, on the same
///    connection. The screen cannot add to the list or alter it; a second tap, a view that was drawn again
///    or a dialog left open finds the token spent.
///
/// Consuming a token yields a `Grant`, and every single write of the run must `take` its own slot first:
/// a slot matches one write exactly and is spent by it; slots go in the listed order, not skipped, not
/// repeated. The only other write a grant covers is the *rollback* of a slot already taken: the listed old
/// bytes back to the same identifier of the same module, expecting the listed new bytes there, once, and
/// only for a batch issued with rollback. The grant dies when the run ends, when Pro mode is switched off,
/// on disconnect, or at its deadline.
///
/// Each write still passes every gate of a single write on its own (Pro mode, a speed read made now, the
/// safety acknowledgement, the backup gate, the journal, the read-back). A batch replaces N confirmations by
/// one that lists N writes; it loosens nothing else.
final class WriteApprovals {
    static let ttl: TimeInterval = 60
    static let maxItems = 60
    /// Deadline of a started batch: this long per listed write (and its possible rollback).
    static let runSecondsPerWrite: TimeInterval = 45

    enum Kind: String, Equatable { case feature, restore, undo, raw }

    /// One listed write.
    struct Item: Equatable {
        var req: String
        var resp: String
        var did: UInt16
        var new: [UInt8]
        var expectOld: [UInt8]
        var acknowledgeSafety = false
        /// Only for a single write the user typed in with their own code; a feature, a restore of several
        /// values and a rollback never carry one.
        var loginCode: UInt32?
        var label = ""
        /// The journal entry this write reverses.
        var undoOf: UUID?
        var vagAddress: String?
        var moduleName: String?
        var moduleNameTR: String?
        var what: [String] = []
        fileprivate(set) var taken = false
        fileprivate(set) var rolledBack = false

        var didText: String { String(format: "%04X", Int(did)) }
    }

    struct Batch: Equatable {
        let token: String
        let connection: Int
        let expiresAt: Date
        let title: String
        let kind: Kind
        fileprivate(set) var items: [Item]
        /// Put the writes already made back when a later one fails.
        let rollback: Bool
        var featureID: String?
        var targetState: String?
        var backupID: String?
    }

    enum Refused: LocalizedError, Equatable {
        case missing, unknownOrUsed, expired, connectionChanged, finished, outOfTime
        case notNext, notListed, noRollback
        case badList(String)

        var errorDescription: String? {
            switch self {
            case .missing: return String(localized: "APPROVAL_MISSING")
            case .unknownOrUsed: return String(localized: "APPROVAL_USED")
            case .expired: return String(localized: "APPROVAL_EXPIRED")
            case .connectionChanged: return String(localized: "APPROVAL_CONNECTION")
            case .finished: return String(localized: "APPROVAL_FINISHED")
            case .outOfTime: return String(localized: "APPROVAL_OUT_OF_TIME")
            case .notNext: return String(localized: "APPROVAL_NOT_NEXT")
            case .notListed: return String(localized: "APPROVAL_NOT_LISTED")
            case .noRollback: return String(localized: "APPROVAL_NO_ROLLBACK")
            case .badList(let why): return why
            }
        }
    }

    /// The right to make the listed writes of one approved batch, each once, in order.
    final class Grant {
        private(set) var batch: Batch
        let deadline: Date
        private(set) var closed = false
        private let now: () -> Date

        fileprivate init(_ batch: Batch, now: @escaping () -> Date) {
            self.batch = batch
            self.now = now
            deadline = now().addingTimeInterval(WriteApprovals.runSecondsPerWrite * Double(max(1, batch.items.count)))
        }

        private func alive(_ connection: Int) throws {
            if closed { throw Refused.finished }
            if connection != batch.connection { throw Refused.connectionChanged }
            if now() > deadline { throw Refused.outOfTime }
        }

        /// Spends slot `index` for exactly this write, or throws. Slots go in order.
        @discardableResult
        func take(_ index: Int, req: String, resp: String, did: UInt16, new: [UInt8], expectOld: [UInt8], connection: Int) throws -> Item {
            try alive(connection)
            guard batch.items.indices.contains(index), !batch.items[index].taken,
                  batch.items[..<index].allSatisfy(\.taken) else { throw Refused.notNext }
            let item = batch.items[index]
            guard item.req == req.uppercased(), item.resp == resp.uppercased(), item.did == did, item.new == new,
                  item.expectOld == expectOld else { throw Refused.notListed }
            batch.items[index].taken = true
            return item
        }

        /// Spends the rollback of slot `index`: its old bytes back, expecting its new bytes. Only for a slot
        /// that was taken, only when the batch was approved with rollback, once. Never carries a login.
        func takeRollback(_ index: Int, connection: Int) throws -> Item {
            try alive(connection)
            guard batch.rollback, batch.items.indices.contains(index) else { throw Refused.noRollback }
            var item = batch.items[index]
            guard item.taken, !item.rolledBack else { throw Refused.noRollback }
            batch.items[index].rolledBack = true
            swap(&item.new, &item.expectOld)
            item.loginCode = nil
            return item
        }

        func close() { closed = true }
    }

    private var batches: [String: Batch] = [:]
    private var grants: [Grant] = []
    private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) { self.now = now }

    /// One token for a complete, ordered list of writes. Every item names its module, identifier, the bytes
    /// expected in the module now and the exact new bytes; a list that does not is refused.
    func issue(_ kind: Kind, items: [Item], connection: Int, title: String, rollback: Bool, featureID: String? = nil,
               targetState: String? = nil, backupID: String? = nil) throws -> Batch {
        guard !items.isEmpty, items.count <= Self.maxItems else { throw Refused.badList("a batch lists 1 to \(Self.maxItems) writes") }
        var listed = items
        for i in listed.indices {
            listed[i].req = listed[i].req.uppercased()
            listed[i].resp = listed[i].resp.uppercased()
            listed[i].taken = false
            listed[i].rolledBack = false
            let item = listed[i]
            guard !item.req.isEmpty, !item.resp.isEmpty, !item.new.isEmpty, !item.expectOld.isEmpty else {
                throw Refused.badList("every write of a batch names its module, identifier, old and new bytes")
            }
            guard item.new.count == item.expectOld.count else { throw Refused.badList("a write never changes the length of a value") }
            guard item.new != item.expectOld else { throw Refused.badList("a batch does not list writes that change nothing") }
            guard item.loginCode == nil || (items.count == 1 && (kind == .raw || kind == .undo)) else {
                throw Refused.badList("only a single write the user entered carries a login code")
            }
        }
        let t = now()
        batches = batches.filter { $0.value.expiresAt > t }
        let batch = Batch(token: UUID().uuidString, connection: connection, expiresAt: t.addingTimeInterval(Self.ttl), title: title,
                          kind: kind, items: listed, rollback: rollback, featureID: featureID, targetState: targetState, backupID: backupID)
        batches[batch.token] = batch
        return batch
    }

    /// Takes the approval, or throws. Whatever the outcome the token is spent.
    func consume(_ token: String?, connection: Int) throws -> Grant {
        guard let token, !token.isEmpty else { throw Refused.missing }
        guard let batch = batches.removeValue(forKey: token) else { throw Refused.unknownOrUsed }
        if now() > batch.expiresAt { throw Refused.expired }
        if batch.connection != connection { throw Refused.connectionChanged }
        let grant = Grant(batch, now: now)
        grants = grants.filter { !$0.closed } + [grant]
        return grant
    }

    /// Pro mode off, a disconnect: nothing that was approved survives it.
    func revokeAll() {
        batches.removeAll()
        grants.forEach { $0.close() }
        grants = []
    }

    var pending: Int { batches.count }
}

/// What a negative response to a write chain means, and whether the module is to be treated as locked for the
/// rest of the connection (no further write is sent to it on the app's own initiative). The desktop's
/// `classify_refusal`.
struct WriteRefusal: Equatable {
    enum Class: String { case security, outOfRange = "out_of_range", session, conditions, securityKey = "security_key", unsupported, format, storage, other }

    /// The service that was refused (10, 27, 22, 2E).
    let service: UInt8
    let nrc: UInt8
    let cls: Class
    let locks: Bool
    /// The identifier the chain was about.
    var did: String?

    static func classify(service: UInt8, nrc: UInt8, did: String? = nil) -> WriteRefusal {
        let table: [UInt8: (Class, Bool)] = [
            0x33: (.security, true), 0x31: (.outOfRange, true), 0x7F: (.session, false), 0x7E: (.session, false),
            0x22: (.conditions, false), 0x35: (.securityKey, true), 0x36: (.securityKey, true), 0x37: (.securityKey, true),
            0x11: (.unsupported, false), 0x12: (.unsupported, false), 0x13: (.format, false), 0x72: (.storage, false),
        ]
        let (cls, locks) = table[nrc] ?? (.other, false)
        return WriteRefusal(service: service, nrc: nrc, cls: cls, locks: locks, did: did?.uppercased())
    }

    /// Plain words, with the NRC at the end for whoever wants it.
    var message: String {
        let key: String
        switch nrc {
        case 0x33: key = "REFUSAL_SECURITY"
        case 0x31: key = "REFUSAL_OUT_OF_RANGE"
        case 0x7F, 0x7E: key = "REFUSAL_SESSION"
        case 0x22: key = "REFUSAL_CONDITIONS"
        case 0x35: key = "REFUSAL_KEY"
        case 0x36: key = "REFUSAL_ATTEMPTS"
        case 0x37: key = "REFUSAL_DELAY"
        case 0x11, 0x12: key = "REFUSAL_UNSUPPORTED"
        case 0x13: key = "REFUSAL_FORMAT"
        case 0x72: key = "REFUSAL_STORAGE"
        default: key = "REFUSAL_OTHER"
        }
        let text = String(localized: String.LocalizationValue(key))
        let note = locks && cls != .securityKey ? " " + String(localized: "REFUSAL_LOCK_NOTE") : ""
        return text + note + String(format: " (NRC %02X)", Int(nrc))
    }
}

/// The modules that refused a write on this connection. A module in here gets no further write — with two
/// exceptions: a login code the user now supplies (never after a login that was itself rejected), and a
/// batch putting back a value it wrote and verified on this module moments ago when the refusal was about
/// *another* identifier: the module took this one, and leaving the car half changed is the worse outcome.
/// The refused identifier itself is never asked again.
struct LockedModules: Equatable {
    private(set) var refusals: [String: WriteRefusal] = [:]

    var ids: Set<String> { Set(refusals.keys) }
    subscript(req: String) -> WriteRefusal? { refusals[req.uppercased()] }

    @discardableResult
    mutating func note(_ req: String, service: UInt8, nrc: UInt8, did: String?) -> WriteRefusal {
        let info = WriteRefusal.classify(service: service, nrc: nrc, did: did)
        if info.locks { refusals[req.uppercased()] = info }
        return info
    }

    /// The refusal that stops a write to `req`, or nil when the write may be tried.
    func blocks(_ req: String, loginCodeGiven: Bool, rollbackOf: String? = nil) -> WriteRefusal? {
        guard let info = refusals[req.uppercased()] else { return nil }
        if loginCodeGiven, info.cls != .securityKey { return nil }
        if let rollbackOf, info.cls != .securityKey, let refused = info.did, refused != rollbackOf.uppercased() { return nil }
        return info
    }

    mutating func reset() { refusals = [:] }
}
