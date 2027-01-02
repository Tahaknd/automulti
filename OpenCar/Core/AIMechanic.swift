import Foundation

/// AI Mekanik: chat about the car with the AutoMulti server (`POST /v1/ai/chat`, contract in automulti.com
/// `docs/ai-mechanic.md`). The server's topic gate ("jev") answers off-topic questions itself; the model sees the
/// make/model/year, the codes on screen and recent live values. The VIN is never sent.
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
    struct Value: Codable, Equatable {
        let name: String
        let value: Double
        var unit: String?
    }
    struct Context: Codable, Equatable {
        var vehicle: Vehicle?
        var dtcs: [Code] = []
        var readings: [Value] = []
        var adapter: String?
        var app = "ios"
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

    static func decode(status: Int, data: Data) -> Result<String, Failure> {
        guard let r = try? JSONDecoder().decode(Reply.self, from: data) else {
            return .failure(status == 200 ? .badAnswer : .http(status, nil))
        }
        if status == 200, r.ok, let text = r.reply { return .success(text) }
        return .failure(.http(status, r.error))
    }

    static func ask(_ req: Request, session: URLSession = .shared) async -> Result<String, Failure> {
        guard LiveServer.isReachable else { return .failure(.unreachable) }
        var http = URLRequest(url: endpoint, timeoutInterval: 60)
        http.httpMethod = "POST"
        http.setValue("application/json", forHTTPHeaderField: "content-type")
        http.httpBody = try? JSONEncoder().encode(req)
        do {
            let (data, resp) = try await session.data(for: http)
            return decode(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(.unreachable)
        }
    }
}
