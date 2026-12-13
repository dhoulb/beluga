import Foundation

// MARK: - Ollama Errors

/// Errors thrown by `OllamaClient`.
public enum OllamaError: LocalizedError {
    /// The server could not be reached (connection refused, timeout, …).
    case connectionFailed(baseURL: String, reason: String)
    /// The response was not a valid HTTP response.
    case invalidResponse
    /// The server returned a non-2xx HTTP status.
    case httpStatus(code: Int, message: String)
    /// The body could not be parsed as an Ollama response.
    case malformedResponse(String)

    public var errorDescription: String? {
        switch self {
        case .connectionFailed(let baseURL, _):
            return "Cannot reach Ollama at \(baseURL). Make sure Ollama is running."
        case .invalidResponse:
            return "Ollama sent a response that is not valid."
        case .httpStatus(let code, let message):
            return "Ollama returned an error (\(code)): \(message)"
        case .malformedResponse(let detail):
            return "Ollama sent a response that Beluga cannot read. \(detail)"
        }
    }
}

// MARK: - Chat Response Model

/// The parts of a non-streaming Ollama `/api/chat` response we care about.
private struct OllamaChatResponse: Decodable {
    struct Message: Decodable {
        let role: String
        let content: String
    }
    let message: Message
}

// MARK: - Tag List Response Model

/// The parts of an Ollama `/api/tags` response we care about.
private struct OllamaTagListResponse: Decodable {
    struct Model: Decodable {
        let name: String
    }
    let models: [Model]
}

// MARK: - Ollama Client

/// Minimal async/await client for a local Ollama server.
public final class OllamaClient {
    /// Default Ollama server address.
    public static let defaultBaseURL = URL(string: "http://localhost:11434")!

    /// The server address this client talks to.
    public let baseURL: URL

    private let session: URLSession

    public init(baseURL: URL = OllamaClient.defaultBaseURL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    /// Maps a Beluga engine ID to an Ollama model name.
    public static func ollamaModelName(for engineID: String) -> String {
        let prefix = "ollama_"
        guard engineID.hasPrefix(prefix) else { return engineID }
        return String(engineID.dropFirst(prefix.count))
    }

    /// Lists the names of the models installed on the Ollama server (`GET /api/tags`).
    public func listModels() async throws -> [String] {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        request.httpMethod = "GET"
        request.timeoutInterval = 10

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw OllamaError.connectionFailed(baseURL: baseURL.absoluteString, reason: error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw OllamaError.invalidResponse
        }

        guard (200..<300).contains(http.statusCode) else {
            let message = Self.serverErrorMessage(in: data) ?? "unknown error"
            throw OllamaError.httpStatus(code: http.statusCode, message: message)
        }

        return try Self.parseModelNames(from: data)
    }

    /// Parses the `models[].name` fields out of an Ollama `/api/tags` response body.
    public static func parseModelNames(from data: Data) throws -> [String] {
        guard let tagList = try? JSONDecoder().decode(OllamaTagListResponse.self, from: data) else {
            let body = String(data: data, encoding: .utf8) ?? "<binary data>"
            throw OllamaError.malformedResponse("Failed to decode tags. Body started with: \(body.prefix(50)).")
        }
        return tagList.models.map(\.name)
    }

    /// Sends a chat request (`POST /api/chat`, not streamed) and returns the
    /// assistant's reply text.
    ///
    /// - Parameters:
    ///   - model: The Ollama model name (e.g. "gemma3:4b").
    ///   - messages: The conversation, as `["role": …, "content": …]` items.
    ///   - system: Optional system instruction, sent as the first message.
    public func chat(model: String, messages: [[String: String]], system: String? = nil) async throws -> String {
        var allMessages = messages
        if let system, !system.isEmpty {
            allMessages.insert(["role": "system", "content": system], at: 0)
        }

        let body: [String: Any] = [
            "model": model,
            "messages": allMessages,
            "stream": false
        ]

        var request = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw OllamaError.connectionFailed(baseURL: baseURL.absoluteString, reason: error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw OllamaError.invalidResponse
        }

        guard (200..<300).contains(http.statusCode) else {
            let message = Self.serverErrorMessage(in: data) ?? "unknown error"
            throw OllamaError.httpStatus(code: http.statusCode, message: message)
        }

        return try Self.parseChatContent(from: data)
    }

    /// Parses the reply text (`message.content`) out of a non-streaming
    /// Ollama `/api/chat` response body.
    public static func parseChatContent(from data: Data) throws -> String {
        guard let chat = try? JSONDecoder().decode(OllamaChatResponse.self, from: data) else {
            let body = String(data: data, encoding: .utf8) ?? "<binary data>"
            throw OllamaError.malformedResponse("Failed to decode chat reply. Body started with: \(body.prefix(50)).")
        }
        return chat.message.content
    }

    /// Pulls the human-readable `error` field out of an Ollama error body.
    private static func serverErrorMessage(in data: Data) -> String? {
        struct ErrorEnvelope: Decodable {
            let error: String
        }
        return try? JSONDecoder().decode(ErrorEnvelope.self, from: data).error
    }
}