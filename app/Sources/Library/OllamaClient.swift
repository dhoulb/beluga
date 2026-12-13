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
    /// The body could not be parsed as an Ollama response chunk.
    case malformedResponse(String)
}

// MARK: - Chat Response Model (Streaming)

/// A chunk of the Ollama API response.
private struct OllamaStreamResponse: Decodable {
    let model: String
    let content: String? // Can be null if it's just control messages
    let done: Bool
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

    private var session: URLSession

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

        let (data, response) = try await session.data(for: request)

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

    /// Generates a stream of text chunks from the LLM API.
    /// This function replaces the previous non-streaming `chat` method.
    ///
    /// - Parameters:
    ///   - model: The name of the model to use.
    ///   - messages: The conversation history.
    ///   - system: The system prompt.
    /// - Returns: An AsyncStream of text chunks (String).
    public func streamChat(model: String, messages: [[String: String]], system: String? = nil) -> AsyncStream<String> {
        AsyncStream { continuation in
            var request = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            
            var requestBody: [String: Any] = [
                "model": model,
                "messages": messages,
                "stream": true // CRITICAL: Set stream to true
            ]
            if let system {
                requestBody["system"] = system
            }
            
            guard let httpBody = try? JSONSerialization.data(withJSONObject: requestBody) else {
                // Error during payload construction (shouldn't happen normally)
                continuation.finish(throwing: OllamaError.malformedResponse("Failed to serialize request body."))
                return
            }
            request.httpBody = httpBody

            let url = request.url!

            // Start the stream consumption logic
            let task = URLSession.shared.dataTask(withStreamedRequest: request) { data, response, error in
                if let error = error {
                    continuation.finish(throwing: OllamaError.connectionFailed(
                        baseURL: self.baseURL.absoluteString,
                        reason: error.localizedDescription
                    ))
                    return
                }

                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    // Handle HTTP status errors if they occur before streaming starts/during
                    let message = self.serverErrorMessage(in: Data()) ?? "unknown HTTP error" // Cannot read body reliably at this point
                    continuation.finish(throwing: OllamaError.httpStatus(code: (response as? HTTPURLResponse)?.statusCode ?? 0, message: message))
                    return
                }

                // Process incoming chunks
                var contentBuffer = ""
                if let dataChunk = data {
                    while !dataChunk.isEmpty {
                        if let chunkData = dataChunk.first(where: { !$0.isEmpty }) {
                            do {
                                // Ollama chunks are JSON Lines, so we process one line at a time
                                guard let jsonLine = String(data: chunkData, encoding: .utf8) else { break }
                                guard let jsonObject = try JSONSerialization.jsonObject(with: jsonLine.data(using: .utf8)!) as? [String: Any] else { continue }
                                
                                // Use a temporary decoder on the line
                                let decoder = JSONDecoder()
                                if let responseChunk = try decoder.decode(OllamaStreamResponse.self, from: jsonLine.data(using: .utf8)!) {
                                    // Yield the content chunk (non-null content is what we care about)
                                    if let content = responseChunk.content, !content.isEmpty {
                                        continuation.yield(content)
                                        contentBuffer += content
                                    }
                                    
                                    // Check if the stream is done
                                    if responseChunk.done {
                                        continuation.finish()
                                        break
                                    }
                                } else {
                                    throw OllamaError.malformedResponse("JSON chunk malformed.")
                                }
                            } catch {
                                continuation.finish(throwing: OllamaError.malformedResponse("Failed to parse JSON chunk: \(error.localizedDescription)"))
                                break
                            }
                        } else {
                            // No more data in this buffer
                            break
                        }
                        // Consume the dataChunk for the next iteration
                        dataChunk.removeFirst()
                    }
                }

                // Handle end of stream or error
                if continuation.isCancelled { return }
                // If we reached here, and it wasn't explicitly marked 'done', it's an unusual state.
                // However, the check inside the loop handles the proper finish.
            }
            
            task.resume()
        }
    }

    /// Pulls the human-readable `error` field out of an Ollama error body.
    private static func serverErrorMessage(in data: Data) -> String? {
        struct ErrorEnvelope: Decodable {
            let error: String
        }
        return try? JSONDecoder().decode(ErrorEnvelope.self, from: data).error
    }
}