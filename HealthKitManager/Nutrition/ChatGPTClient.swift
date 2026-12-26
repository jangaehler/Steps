import Foundation

enum NutritionError: Error, Equatable {
    case signedOut, planNotAllowed, accountMismatch, usageLimit, offline, noFoodFound, invalidAnswer, cancelled, healthUnavailable
    case service(Int)

    init(_ error: Error) {
        switch error {
        case let known as NutritionError: self = known
        case is CancellationError: self = .cancelled
        case let url as URLError where url.code == .cancelled: self = .cancelled
        case is URLError: self = .offline
        case is DecodingError: self = .invalidAnswer
        default: self = .service(0)
        }
    }
}

extension URLSession {
    /// Ohne Cache und Cookies auf der Platte, damit Zugangsdaten nur im Schlüsselbund liegen.
    static let openAI = URLSession(configuration: .ephemeral)
}

protocol JSONModel {
    /// Antwort als JSON, das dem Schema entsprechen soll.
    func ask(instructions: String, input: String, schema: [String: Any]) async throws -> Data
}

/// Anfragen über das ChatGPT-Abo (Responses API).
final class ChatGPTClient: JSONModel {
    private static let base = URL(string: "https://api.openai.com/v1/")!
    private let session: URLSession
    private let accessToken: () async throws -> String
    private var model: String?

    init(session: URLSession = .openAI, accessToken: @escaping () async throws -> String) {
        self.session = session
        self.accessToken = accessToken
    }

    static func error(status: Int) -> NutritionError {
        switch status {
        case 401: .signedOut
        case 403: .planNotAllowed
        case 429: .usageLimit
        default: .service(status)
        }
    }

    func ask(instructions: String, input: String, schema: [String: Any]) async throws -> Data {
        do {
            var request = try await request("responses")
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": try await currentModel(), "instructions": instructions,
                "input": [["role": "user", "content": input]], "store": false, "stream": true,
                "text": ["format": ["type": "json_schema", "name": "result", "strict": true, "schema": schema]],
            ] as [String: Any])
            let (bytes, response) = try await session.bytes(for: request)
            try Self.check(response)
            var stream = ResponseStream()
            for try await line in bytes.lines where try stream.feed(line) { break }
            return Data(try stream.result().utf8)
        } catch { throw NutritionError(error) }
    }

    private func currentModel() async throws -> String {
        if let model { return model }
        struct List: Decodable {
            struct Model: Decodable { let slug: String; let visibility: String? }
            let models: [Model]
        }
        let (data, response) = try await session.data(for: try await request("models"))
        try Self.check(response)
        guard let first = try JSONDecoder().decode(List.self, from: data).models.first(where: { $0.visibility == "list" })
        else { throw NutritionError.planNotAllowed }
        model = first.slug
        return first.slug
    }

    private func request(_ path: String) async throws -> URLRequest {
        var request = URLRequest(url: Self.base.appending(path: path), timeoutInterval: 90)
        request.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
        return request
    }

    private static func check(_ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw error(status: status) }
    }
}

/// Setzt den Ereignisstrom der Responses API zu einem Text zusammen.
struct ResponseStream {
    private var text = ""
    private var completed = false

    /// Liefert `true`, sobald die Antwort vollständig ist.
    mutating func feed(_ line: String) throws -> Bool {
        guard line.hasPrefix("data:"),
              let event = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any]
        else { return false }
        switch event["type"] as? String {
        case "response.output_text.delta": text += event["delta"] as? String ?? ""
        case "response.completed": completed = true
        case "response.failed", "response.incomplete", "error": throw Self.failure(event)
        default: break
        }
        return completed
    }

    func result() throws -> String {
        guard completed else { throw NutritionError.invalidAnswer }
        return text
    }

    private static func failure(_ event: [String: Any]) -> NutritionError {
        let detail = (event["response"] as? [String: Any])?["error"] ?? event["error"]
        switch (detail as? [String: Any])?["code"] as? String ?? event["code"] as? String {
        case "subscription_sharing_usage_limit_exceeded": return .usageLimit
        case "subscription_sharing_usage_unavailable": return .service(503)
        default: return .invalidAnswer
        }
    }
}
