import Foundation

/// Every Pro-mode write the app made, with the value it replaced, kept on the phone so a write can be undone.
/// An entry is stored *before* the write is sent (the backup), then completed with the outcome. Same role as the
/// desktop's `write_journal`. A JSON file in Application Support; nothing here leaves the phone.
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
        var undoOf: UUID?
        var undone = false
    }

    private(set) var entries: [Entry] = []
    private let url: URL?

    init(url: URL? = WriteJournal.defaultURL) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = list
        }
    }

    static var defaultURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("write-journal.json")
    }

    /// Stores the backup; throws if it cannot be saved, so the write is not sent without one.
    mutating func begin(_ entry: Entry) throws {
        entries.insert(entry, at: 0)
        try save()
    }

    mutating func finish(_ id: UUID, verified: Bool) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].verified = verified
        if verified, let of = entries[i].undoOf, let j = entries.firstIndex(where: { $0.id == of }) {
            entries[j].undone = true
        }
        try? save()
    }

    /// A begun entry whose write was not sent after all (refused, or the value was already there).
    mutating func discard(_ id: UUID) {
        entries.removeAll { $0.id == id }
        try? save()
    }

    func forModule(_ req: String) -> [Entry] { entries.filter { $0.req == req } }

    private func save() throws {
        guard let url else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }
}
