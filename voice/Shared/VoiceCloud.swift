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

/// The token is for the user's gateway. The long-lived OpenAI key stays
/// on that server. Configuration and cloud messages live only in memory.
struct VoiceCloud {
    enum Route: String, CaseIterable, Identifiable {
        case openAI = "OpenAI"
        case pairedMac = "Paired Mac"
        var id: String { rawValue }
    }
    let route: Route
    let endpoint: URL
    private let token: String

    init(address: String, token: String, route: Route = .openAI) throws {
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
    }

    var host: String { endpoint.host() ?? "gateway" }

    func ask(_ messages: [CloudMessage], model: String) async throws -> String {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = route == .pairedMac ? 225 : 50
        configuration.timeoutIntervalForResource = route == .pairedMac ? 235 : 60
        let session = URLSession(configuration: configuration, delegate: NoCloudRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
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
}
