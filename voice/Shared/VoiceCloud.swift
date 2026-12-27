import Foundation

struct CloudFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct CloudMessage: Codable {
    let role: String
    let content: String
}

private final class NoCloudRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Remote text-only backends for Anees Voice.
/// OpenAI and Paired Mac use a user-operated HTTPS gateway token; Gemini uses a
/// runtime API key sent via the x-goog-api-key header. All credentials and
/// remote messages live strictly in memory until leaving remote mode or ending.
struct VoiceCloud {
    enum Route: String, CaseIterable, Identifiable {
        case openAI = "OpenAI"
        case gemini = "Gemini"
        case pairedMac = "Paired Mac"
        var id: String { rawValue }
    }

    static let geminiEndpoint = URL(string: "https://generativelanguage.googleapis.com")!
    static let defaultGeminiModel = "gemini-2.5-flash"
    static let geminiModels = [
        "gemini-2.5-flash",
        "gemini-2.5-pro",
        "gemini-2.5-flash-lite",
        "gemini-2.0-flash"
    ]
    private static let systemInstruction =
        "You are Anees Voice. Answer concisely in the user's language. " +
        "Do not claim to operate the device. No tools are available."

    let route: Route
    let endpoint: URL
    let geminiModel: String?
    private let token: String

    init(address: String, token: String, route: Route = .openAI) throws {
        guard route != .gemini else {
            throw CloudFailure(message: "Enter your Gemini API key and model in Gemini mode.")
        }
        guard let components = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme == "https", components.host != nil,
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, components.path.isEmpty || components.path == "/",
              let url = components.url, token.utf8.count >= 32, token.utf8.count <= 256,
              !token.contains(where: { $0.isWhitespace }) else {
            throw CloudFailure(message: "Enter a trusted HTTPS gateway address and its application token.")
        }
        endpoint = url
        self.token = token
        self.route = route
        self.geminiModel = nil
    }

    init(geminiAPIKey: String, model: String = VoiceCloud.defaultGeminiModel) throws {
        let cleanKey = geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanKey.utf8.count >= 16, cleanKey.utf8.count <= 256,
              cleanKey.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E }) else {
            throw CloudFailure(message: "Enter a valid Gemini API key.")
        }
        guard let cleanModel = Self.validatedGeminiModel(model) else {
            throw CloudFailure(message: "Enter a valid Gemini model ID (for example, gemini-2.5-flash).")
        }
        route = .gemini
        endpoint = Self.geminiEndpoint
        geminiModel = cleanModel
        token = cleanKey
    }

    static func validatedGeminiModel(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("models/") {
            name.removeFirst("models/".count)
        }
        guard !name.isEmpty, name.count <= 64,
              name.unicodeScalars.allSatisfy({ scalar in
                  (scalar.value >= 0x30 && scalar.value <= 0x39) ||
                  (scalar.value >= 0x41 && scalar.value <= 0x5A) ||
                  (scalar.value >= 0x61 && scalar.value <= 0x7A) ||
                  scalar == "." || scalar == "_" || scalar == "-"
              }) else {
            return nil
        }
        return name
    }

    func withGeminiModel(_ model: String) throws -> VoiceCloud {
        guard route == .gemini else {
            throw CloudFailure(message: "Gemini model selection is only available in Gemini mode.")
        }
        return try VoiceCloud(geminiAPIKey: token, model: model)
    }

    var host: String { endpoint.host() ?? "gateway" }

    var displayModel: String {
        switch route {
        case .openAI: return "GPT-6.1 Terra"
        case .gemini: return geminiModel ?? Self.defaultGeminiModel
        case .pairedMac: return "Hybrid · Mac inference"
        }
    }

    static func geminiRequest(messages: [CloudMessage], model: String, apiKey: String,
                              endpoint: URL = geminiEndpoint) throws -> URLRequest {
        guard let cleanModel = validatedGeminiModel(model) else {
            throw CloudFailure(message: "Enter a valid Gemini model ID.")
        }
        let url = endpoint
            .appendingPathComponent("v1beta")
            .appendingPathComponent("models")
            .appendingPathComponent("\(cleanModel):generateContent")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        struct Part: Encodable { let text: String }
        struct Content: Encodable { let role: String?; let parts: [Part] }
        struct GenerationConfig: Encodable { let maxOutputTokens: Int }
        struct Body: Encodable {
            let system_instruction: Content
            let contents: [Content]
            let generationConfig: GenerationConfig
        }
        let payload = Body(
            system_instruction: Content(role: nil, parts: [Part(text: systemInstruction)]),
            contents: messages.map {
                Content(role: $0.role == "assistant" ? "model" : "user",
                        parts: [Part(text: $0.content)])
            },
            generationConfig: GenerationConfig(maxOutputTokens: 2048)
        )
        request.httpBody = try JSONEncoder().encode(payload)
        return request
    }

    static func parseGeminiReply(_ data: Data) throws -> String {
        struct Reply: Decodable {
            struct Candidate: Decodable {
                struct Content: Decodable {
                    struct Part: Decodable {
                        let text: String?
                        let thought: Bool?
                    }
                    let parts: [Part]?
                }
                let content: Content?
                let finishReason: String?
            }
            struct PromptFeedback: Decodable {
                let blockReason: String?
            }
            let candidates: [Candidate]?
            let promptFeedback: PromptFeedback?
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        if let block = reply.promptFeedback?.blockReason, !block.isEmpty {
            throw CloudFailure(message: "Gemini blocked this request (\(block)).")
        }
        let parts = reply.candidates?.first?.content?.parts ?? []
        let text = parts
            .filter { $0.thought != true }
            .compactMap(\.text)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            if reply.candidates?.first?.finishReason == "SAFETY" {
                throw CloudFailure(message: "Gemini declined to answer this request.")
            }
            throw CloudFailure(message: "Gemini returned no answer.")
        }
        guard text.utf8.count <= 16_384 else {
            throw CloudFailure(message: "Gemini response exceeds limit.")
        }
        return text
    }

    static func parseGeminiErrorMessage(_ data: Data, redacting secret: String) -> String? {
        struct ErrorEnvelope: Decodable {
            struct Detail: Decodable { let message: String? }
            let error: Detail?
        }
        guard let raw = try? JSONDecoder().decode(ErrorEnvelope.self, from: data).error?.message else {
            return nil
        }
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty {
            cleaned = cleaned.replacingOccurrences(of: secret, with: "[redacted]")
        }
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(200))
    }

    func ask(_ messages: [CloudMessage], model: String) async throws -> String {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = route == .pairedMac ? 225 : 50
        configuration.timeoutIntervalForResource = route == .pairedMac ? 235 : 60
        let session = URLSession(configuration: configuration, delegate: NoCloudRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        if route == .gemini {
            return try await askGemini(messages, session: session)
        }
        var request = URLRequest(url: endpoint.appendingPathComponent("voice/v1/turns"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        struct Request: Encodable { let messages: [CloudMessage]; let model: String? }
        request.httpBody = try JSONEncoder().encode(Request(messages: messages, model: route == .pairedMac ? model : nil))
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw CloudFailure(message: "Invalid gateway reply.") }
        guard http.statusCode == 200 else {
            switch http.statusCode {
            case 401, 403: throw CloudFailure(message: "Gateway authentication failed.")
            case 429: throw CloudFailure(message: "The gateway is busy or its usage budget was reached.")
            default: throw CloudFailure(message: "Gateway request failed (\(http.statusCode)).")
            }
        }
        var body = Data()
        for try await byte in bytes {
            guard body.count < 65536 else { throw CloudFailure(message: "Gateway response exceeds limit.") }
            body.append(byte)
        }
        struct Reply: Decodable { let text: String; let model: String }
        let reply = try JSONDecoder().decode(Reply.self, from: body)
        guard reply.model == (route == .pairedMac ? model : "gpt-6.1-terra"), !reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              reply.text.utf8.count <= 16384 else { throw CloudFailure(message: "Invalid model or answer.") }
        return reply.text
    }

    private func askGemini(_ messages: [CloudMessage], session: URLSession) async throws -> String {
        let activeModel = geminiModel ?? Self.defaultGeminiModel
        let request = try Self.geminiRequest(messages: messages, model: activeModel, apiKey: token, endpoint: endpoint)
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CloudFailure(message: "Invalid Gemini reply.")
        }
        var body = Data()
        let limit = http.statusCode == 200 ? 131_072 : 16_384
        for try await byte in bytes {
            if body.count >= limit {
                if http.statusCode == 200 {
                    throw CloudFailure(message: "Gemini response exceeds limit.")
                }
                break
            }
            body.append(byte)
        }
        guard http.statusCode == 200 else {
            let detail = Self.parseGeminiErrorMessage(body, redacting: token)
            switch http.statusCode {
            case 400:
                if let detail { throw CloudFailure(message: "Gemini request rejected: \(detail)") }
                throw CloudFailure(message: "Gemini request was rejected. Check the API key and model name.")
            case 401, 403:
                throw CloudFailure(message: "Gemini API key authentication failed.")
            case 404:
                throw CloudFailure(message: "Gemini model “\(activeModel)” was not found.")
            case 429:
                throw CloudFailure(message: "Gemini API rate limit or quota reached.")
            default:
                if let detail { throw CloudFailure(message: "Gemini request failed (\(http.statusCode)): \(detail)") }
                throw CloudFailure(message: "Gemini request failed (\(http.statusCode)).")
            }
        }
        return try Self.parseGeminiReply(body)
    }
}
