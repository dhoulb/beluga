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
        let size: Int64?
    }
    let models: [Model]
}

/// One streamed `/api/chat` line (JSON Lines).
private struct OllamaStreamLine: Decodable {
    struct Message: Decodable {
        let content: String?
    }
    let message: Message?
    let done: Bool?
    let error: String?
}

/// An installed Ollama model.
public struct OllamaModelInfo: Equatable {
    public let name: String
    /// Size on disk in bytes (0 if unknown).
    public let size: Int64

    public init(name: String, size: Int64) {
        self.name = name
        self.size = size
    }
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
        try await listModelInfos().map(\.name)
    }

    /// Lists the models installed on the Ollama server, with sizes (`GET /api/tags`).
    public func listModelInfos() async throws -> [OllamaModelInfo] {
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

        return try Self.parseModelInfos(from: data)
    }

    /// Parses `models[]` (name and size) out of an Ollama `/api/tags` response body.
    public static func parseModelInfos(from data: Data) throws -> [OllamaModelInfo] {
        guard let tagList = try? JSONDecoder().decode(OllamaTagListResponse.self, from: data) else {
            let body = String(data: data, encoding: .utf8) ?? "<binary data>"
            throw OllamaError.malformedResponse("Failed to decode tags. Body started with: \(body.prefix(50)).")
        }
        return tagList.models.map { OllamaModelInfo(name: $0.name, size: $0.size ?? 0) }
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
    ///   - format: Optional JSON schema; Ollama constrains the reply to it.
    ///   - options: Optional model options (e.g. `temperature`, `num_predict`).
    ///   - keepAlive: How long Ollama keeps the model loaded (e.g. "30m").
    public func chat(
        model: String,
        messages: [[String: String]],
        system: String? = nil,
        format: [String: Any]? = nil,
        options: [String: Any]? = nil,
        keepAlive: String? = nil
    ) async throws -> String {
        let request = try makeChatRequest(
            model: model, messages: messages, system: system, stream: false,
            format: format, options: options, keepAlive: keepAlive
        )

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

    /// Streams a chat reply (`POST /api/chat` with `stream: true`). Yields
    /// text pieces as they arrive. Cancelling the consuming task cancels the
    /// request.
    public func streamChat(
        model: String,
        messages: [[String: String]],
        system: String? = nil,
        keepAlive: String? = nil
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try self.makeChatRequest(
                        model: model, messages: messages, system: system, stream: true,
                        format: nil, options: nil, keepAlive: keepAlive
                    )

                    let bytes: URLSession.AsyncBytes
                    let response: URLResponse
                    do {
                        (bytes, response) = try await self.session.bytes(for: request)
                    } catch {
                        throw OllamaError.connectionFailed(baseURL: self.baseURL.absoluteString, reason: error.localizedDescription)
                    }

                    guard let http = response as? HTTPURLResponse else {
                        throw OllamaError.invalidResponse
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        throw OllamaError.httpStatus(code: http.statusCode, message: "the chat request failed")
                    }

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        let piece = try Self.parseStreamLine(line)
                        if let text = piece.text, !text.isEmpty {
                            continuation.yield(text)
                        }
                        if piece.done { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// Parses one streamed `/api/chat` line. Empty lines give no text.
    public static func parseStreamLine(_ line: String) throws -> (text: String?, done: Bool) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, false) }
        guard let decoded = try? JSONDecoder().decode(OllamaStreamLine.self, from: Data(trimmed.utf8)) else {
            throw OllamaError.malformedResponse("Failed to decode a streamed line: \(trimmed.prefix(50)).")
        }
        if let error = decoded.error {
            throw OllamaError.httpStatus(code: 0, message: error)
        }
        return (decoded.message?.content, decoded.done ?? false)
    }

    /// Builds a `POST /api/chat` request.
    private func makeChatRequest(
        model: String,
        messages: [[String: String]],
        system: String?,
        stream: Bool,
        format: [String: Any]?,
        options: [String: Any]?,
        keepAlive: String?
    ) throws -> URLRequest {
        var allMessages = messages
        if let system, !system.isEmpty {
            allMessages.insert(["role": "system", "content": system], at: 0)
        }

        var body: [String: Any] = [
            "model": model,
            "messages": allMessages,
            "stream": stream
        ]
        if let format { body["format"] = format }
        if let options { body["options"] = options }
        if let keepAlive { body["keep_alive"] = keepAlive }
        // Qwen models "think" by default, which is slow; turn it off.
        if model.lowercased().contains("qwen") { body["think"] = false }

        var request = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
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