import Foundation

/// Every Pro-mode write the app made, with the value it replaced, kept on the phone so a write can be undone.
/// An entry is stored *before* the write is sent (the backup), then completed with the outcome. Same role as the
/// desktop's `write_journal`. A JSON file in Application Support. The entries of a session go with it when sharing is on.
struct WriteJournal {
    struct Entry: Codable, Equatable, Identifiable {
        var id = UUID()
        var date = Date()
        var vin: String?
        var req: String
        var resp: String
        var module: String
        var did: String
        var oldHex: String
        var newHex: String
        /// nil until the write finished: true = read back as written, false = sent but not verified.
        var verified: Bool?
        /// What is known about a finished write. Nil in entries stored before this field existed.
        var outcome: Outcome?
        var undoOf: UUID?
        var undone = false
        /// Writes confirmed together (one feature, one restore). Nil in entries stored before 2026-12-11.
        var batchID: String?
        /// What the write was for, in plain words.
        var label: String?
        /// The backup that holds the old value.
        var backupID: String?
        /// What was read back after the write, when anything was.
        var readbackHex: String?
        var vagAddress: String?
        /// The module's negative response code (e.g. "33") when the write was refused with one. Nil in
        /// entries stored before this field existed, and whenever no NRC was seen.
        var nrc: String?

        /// Still open: the write was begun and never recorded how it ended.
        var isPending: Bool { verified == nil }
        /// A verified or possibly-landed write that has not been reversed and is not itself an undo.
        var canUndo: Bool { !undone && undoOf == nil && outcome != .refused && !oldHex.isEmpty }
    }

    enum Outcome: String, Codable, Equatable {
        /// Read back exactly as written.
        case verified
        /// The module accepted the write; what was read back differs or could not be read.
        case unverified
        /// The module answered with a negative response: nothing changed.
        case refused
        /// No final answer (silence, or "response pending" and then nothing) and the read-back does not
        /// settle it. The module may hold either value.
        case unknown
    }

    private(set) var entries: [Entry] = []
    private let url: URL?

    /// Entries this process began: one of them that is still open is a write in progress, not an interrupted one.
    private var own: Set<UUID> = []

    init(url: URL? = WriteJournal.defaultURL) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = list
        }
    }

    /// Entries still open that this run of the app did not begin: an earlier run started the write and never
    /// recorded how it ended (the app was closed, the phone died, the adapter was pulled). The old bytes are
    /// in the entry; what the module holds is not known until it is read. `vin`: only this car's, and those
    /// of a car that had no VIN.
    func interrupted(vin: String?) -> [Entry] {
        entries.filter { $0.isPending && !own.contains($0.id) && ($0.vin == nil || $0.vin?.uppercased() == vin?.uppercased()) }
    }

    func batch(_ id: String) -> [Entry] { entries.filter { $0.batchID == id } }

    static var defaultURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("write-journal.json")
    }

    /// Stores the backup; throws if it cannot be saved, so the write is not sent without one.
    mutating func begin(_ entry: Entry) throws {
        entries.insert(entry, at: 0)
        own.insert(entry.id)
        do { try save() } catch {
            entries.removeAll { $0.id == entry.id }
            throw error
        }
    }

    mutating func finish(_ id: UUID, verified: Bool, outcome: Outcome? = nil, readback: [UInt8]? = nil) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].verified = verified
        if let readback { entries[i].readbackHex = readback.map { String(format: "%02X", $0) }.joined(separator: " ") }
        entries[i].outcome = outcome ?? (verified ? .verified : .unverified)
        if verified, let of = entries[i].undoOf, let j = entries.firstIndex(where: { $0.id == of }) {
            entries[j].undone = true
        }
        try? save()
    }

    func forModule(_ req: String) -> [Entry] { entries.filter { $0.req == req } }

    private func save() throws {
        guard let url else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }
}
