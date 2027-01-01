import Combine
import Foundation

/// AI Mekanik: chat about the car with the AutoMulti server (`POST /v1/ai/chat`, contract in automulti.com
/// `docs/ai-mechanic.md`). The server's topic gate ("jev") answers off-topic questions itself; the model sees the
/// make/model/year, the codes read, recent live values and the car's last recorded drives. The VIN is never sent.
enum AIMechanic {
    static let endpoint = URL(string: "https://api.automulti.com/v1/ai/chat")!

    struct Message: Codable, Equatable, Identifiable {
        enum Role: String, Codable { case user, assistant }
        let role: Role
        let content: String
        var id = UUID()
        enum CodingKeys: String, CodingKey { case role, content }
    }

    struct Vehicle: Codable, Equatable {
        var make: String?
        var model: String?
        var year: Int?
        var fuel: String?
    }
    struct Code: Codable, Equatable {
        let code: String
        var title: String?
        var status: String?
        var module: String?
    }
    /// A code from storage, with the day it was read in its status (`stored 2026-12-22`; the server keeps 20
    /// characters), so an old read is not taken for today's.
    static func storedCode(_ f: ReportInput.Fault, title: String?, timeZone: TimeZone = .current) -> Code {
        Code(code: f.code, title: title, status: "\(f.kind) \(Drive.stamp(f.readAt, timeZone: timeZone).prefix(10))", module: f.ecu)
    }
    struct Value: Codable, Equatable {
        let name: String
        let value: Double
        var unit: String?
    }
    /// One recorded drive, thinned out: averages per time slice and min / average / max per signal. Only this
    /// leaves the phone; the analysis (warm-up, particulate filter, comparison) runs on the server.
    struct Drive: Codable, Equatable {
        /// Local time, `yyyy-MM-dd'T'HH:mm`.
        var started: String
        var stepS: Int
        /// Every series has the same length; nil where nothing was measured in that slice.
        var series: [String: [Double?]]
        var stats: [String: [Double]]
        enum CodingKeys: String, CodingKey { case started, series, stats, stepS = "step_s" }

        static let maxDrives = 4
        static let maxPoints = 240
        static let maxStats = 80
        /// Shorter recordings are a connection test or a fault read, not a drive.
        static let minSeconds = 120.0
        static let seriesKeys = [
            "rpm", "vehicle_speed", "engine_load", "coolant_temp", "oil_temp", "maf", "map", "pf_delta_pressure",
            "pf_inlet_temp", "catalyst_t_b1s2", "module_voltage", "ltft_b1", "stft_b1", "ambient_temp",
        ]

        static func step(seconds: Double) -> Int { max(5, Int((seconds / Double(maxPoints)).rounded(.up))) }

        static func stamp(_ t: Double, timeZone: TimeZone = .current) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = Calendar(identifier: .gregorian)
            f.timeZone = timeZone
            f.dateFormat = "yyyy-MM-dd'T'HH:mm"
            return f.string(from: Date(timeIntervalSince1970: t))
        }
    }
    struct Context: Codable, Equatable {
        var vehicle: Vehicle?
        var dtcs: [Code] = []
        /// Whether fault codes were asked for and answered: only then does an empty `dtcs` mean "no codes".
        var dtcsRead = false
        var readings: [Value] = []
        /// Oldest first.
        var drives: [Drive] = []
        var adapter: String?
        var app = "ios"
        enum CodingKeys: String, CodingKey { case vehicle, dtcs, readings, drives, adapter, app, dtcsRead = "dtcs_read" }
    }
    struct Request: Codable, Equatable {
        let lang: String
        let messages: [Message]
        let context: Context?
    }
    struct Reply: Codable, Equatable {
        let ok: Bool
        var verdict: String?
        var reply: String?
        var error: String?
    }

    enum Failure: Error, Equatable {
        case http(Int, String?)
        case unreachable
        case badAnswer
    }

    /// The last 20 turns, each cut to the server's 4000-character limit; the context capped to 40 codes and values.
    static func request(lang: String, messages: [Message], context: Context?) -> Request {
        let msgs = messages.suffix(20).map { Message(role: $0.role, content: String($0.content.prefix(4000))) }
        var ctx = context
        if var c = ctx {
            c.dtcs = Array(c.dtcs.prefix(40))
            c.readings = Array(c.readings.prefix(40))
            ctx = c
        }
        return Request(lang: lang == "en" ? "en" : "tr", messages: Array(msgs), context: ctx)
    }

    /// The server refuses a body over 256 KiB; kept a little under it.
    static let maxBody = 250 * 1024

    /// The request as sent. A long chat with long drives drops the oldest drives first, never the question.
    static func body(_ req: Request, limit: Int = maxBody) -> Data? {
        let encoder = JSONEncoder()
        guard var ctx = req.context else { return try? encoder.encode(req) }
        while true {
            let data = try? encoder.encode(Request(lang: req.lang, messages: req.messages, context: ctx))
            if let data, data.count <= limit { return data }
            if ctx.drives.isEmpty { return data }
            ctx.drives.removeFirst()
        }
    }

    static func decode(status: Int, data: Data) -> Result<String, Failure> {
        guard let r = try? JSONDecoder().decode(Reply.self, from: data) else {
            return .failure(status == 200 ? .badAnswer : .http(status, nil))
        }
        if status == 200, r.ok, let text = r.reply { return .success(text) }
        return .failure(.http(status, r.error))
    }

    static func ask(_ req: Request, session: URLSession = .shared) async -> Result<String, Failure> {
        var http = URLRequest(url: endpoint, timeoutInterval: 60)
        http.httpMethod = "POST"
        http.setValue("application/json", forHTTPHeaderField: "content-type")
        http.httpBody = body(req)
        do {
            let (data, resp) = try await session.data(for: http)
            return decode(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(.unreachable)
        }
    }
}

/// The AI conversations, one per car. They live here and not in the screen, because the screen goes away when the
/// person steps back to the garage or the session ends: the conversation, a half-typed question and an answer still
/// on its way survive that, and a chat begun in the car goes on from the garage. In memory only.
@MainActor
final class AIChats: ObservableObject {
    static let shared = AIChats()

    struct Chat: Equatable {
        var messages: [AIMechanic.Message] = []
        var input = ""
        var busy = false
        var failure: AIMechanic.Failure?
    }

    @Published private var chats: [String: Chat] = [:]
    @Published var withContext = true
    /// Asks the server; a test hands in its own.
    private let ask: (AIMechanic.Request) async -> Result<String, AIMechanic.Failure>

    init(ask: @escaping (AIMechanic.Request) async -> Result<String, AIMechanic.Failure> = { await AIMechanic.ask($0) }) {
        self.ask = ask
    }

    subscript(key: String) -> Chat {
        get { chats[key] ?? Chat() }
        set { chats[key] = newValue }
    }

    /// "New chat": the conversation goes, a half-typed question stays.
    func clear(_ key: String) {
        guard !self[key].busy else { return }
        self[key] = Chat(input: self[key].input)
    }

    /// With "Delete everything": an answer still on its way is dropped when it comes.
    func deleteAll() { chats = [:] }

    /// `context` and `drives` are used only while `withContext` is on.
    func send(_ text: String, key: String, lang: String, context: AIMechanic.Context,
              drives: @escaping () async -> [AIMechanic.Drive]) async {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let before = self[key].messages
        guard !q.isEmpty, !self[key].busy else { return }
        let question = AIMechanic.Message(role: .user, content: q)
        self[key] = Chat(messages: before + [question], busy: true)
        var ctx = withContext ? context : nil
        if ctx != nil { ctx?.drives = await drives() }
        let result = await ask(AIMechanic.request(lang: lang, messages: before + [question], context: ctx))
        guard self[key].messages.last?.id == question.id else { return }
        self[key].busy = false
        switch result {
        case .success(let reply):
            self[key].messages.append(.init(role: .assistant, content: reply))
        case .failure(let f):
            // The question can be sent again; something typed meanwhile is kept.
            self[key].messages = before
            if self[key].input.isEmpty { self[key].input = q }
            self[key].failure = f
        }
    }
}
