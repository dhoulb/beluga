import Foundation

// MARK: - Runner Errors

/// Errors from a model runner (llama.cpp or Ollama) or its HTTP API.
public enum RunnerError: LocalizedError, Equatable {
    /// The runner's server could not be reached.
    case unreachable(runner: String)
    /// The server returned a non-2xx HTTP status.
    case httpStatus(code: Int, message: String)
    /// The body could not be read.
    case malformedResponse(String)
    /// The runner app is not installed.
    case notInstalled(runner: String)
    /// The runner was found but its server did not start.
    case failedToStart(runner: String, detail: String)
    /// No brain model is selected or installed.
    case noBrainModel
    /// A download or install failed.
    case downloadFailed(String)
    /// A model could not be deleted.
    case deleteFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unreachable(let runner):
            return "Cannot reach \(runner). Open Models to check it is installed and running."
        case .httpStatus(let code, let message):
            return "The model server returned an error (\(code)): \(message)"
        case .malformedResponse(let detail):
            return "The model server sent a reply Beluga cannot read. \(detail)"
        case .notInstalled(let runner):
            return "\(runner) is not installed. Open Models to install it."
        case .failedToStart(let runner, let detail):
            return "\(runner) did not start. \(detail)"
        case .noBrainModel:
            return "No brain model is installed. Open Models to download one."
        case .downloadFailed(let detail):
            return "The download failed. \(detail)"
        case .deleteFailed(let detail):
            return "The model was not deleted. \(detail)"
        }
    }
}

// MARK: - OpenAI-compatible client

/// Client for the OpenAI-compatible API that llama.cpp (`llama-server`),
/// Ollama and Beluga's LiteRT server have under `/v1`: chat (plain, streamed,
/// JSON schema), speech to text and text to speech. Chat with Ollama goes
/// through its own API (`ollamaBody`).
public final class OpenAICompatibleClient {
    /// Server root, e.g. `http://127.0.0.1:11434` (no `/v1`).
    public let baseURL: URL
    /// Shown in errors ("llama.cpp", "Ollama").
    public let runnerName: String
    private let session: URLSession
    /// llama.cpp and Beluga's LiteRT server hold a reply to a grammar. Ollama does not.
    var takesGrammar: Bool { !isOllama }
    private var isOllama: Bool { runnerName == RunnerKind.ollama.displayName }
    private var chatPath: String { isOllama ? "api/chat" : "v1/chat/completions" }

    public init(baseURL: URL, runnerName: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.runnerName = runnerName
        self.session = session
    }

    // MARK: Chat

    /// Sends a chat request and returns the reply text. With `jsonSchema`
    /// the server constrains the reply to that schema.
    public func chat(
        model: String,
        messages: [[String: String]],
        system: String? = nil,
        jsonSchema: [String: Any]? = nil,
        temperature: Double? = nil,
        maxTokens: Int? = nil
    ) async throws -> String {
        let body = requestBody(Self.chatBody(
            model: model, messages: messages, system: system, stream: false,
            jsonSchema: jsonSchema, temperature: temperature, maxTokens: maxTokens
        ))
        let request = try makeJSONRequest(path: chatPath, body: body, timeout: 120)
        let data = try await send(request)
        return try Self.parseChatContent(from: data)
    }

    /// Sends a 1-token chat so the runner reads and caches the prompt.
    /// Returns llama.cpp's prompt timing (nil from Ollama).
    @discardableResult
    public func warm(model: String, messages: [[String: String]], system: String?) async throws -> PromptTiming? {
        let body = requestBody(Self.chatBody(
            model: model, messages: messages, system: system, stream: false,
            jsonSchema: nil, temperature: nil, maxTokens: 1
        ))
        let request = try makeJSONRequest(path: chatPath, body: body, timeout: 120)
        return Self.parsePromptTiming(from: try await send(request))
    }

    /// Streams a chat reply. Yields text pieces as they arrive. Cancelling
    /// the consuming task cancels the request.
    public func streamChat(
        model: String,
        messages: [[String: String]],
        system: String? = nil,
        grammar: String? = nil
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let body = self.requestBody(Self.chatBody(
                        model: model, messages: messages, system: system, stream: true,
                        jsonSchema: nil, temperature: nil, maxTokens: nil,
                        grammar: self.takesGrammar ? grammar : nil
                    ))
                    let request = try self.makeJSONRequest(path: self.chatPath, body: body, timeout: 300)
                    let bytes: URLSession.AsyncBytes
                    let response: URLResponse
                    do {
                        (bytes, response) = try await self.session.bytes(for: request)
                    } catch {
                        throw RunnerError.unreachable(runner: self.runnerName)
                    }
                    guard let http = response as? HTTPURLResponse else {
                        throw RunnerError.malformedResponse("No HTTP response.")
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        var errorBody = Data()
                        for try await byte in bytes { errorBody.append(byte) }
                        throw RunnerError.httpStatus(code: http.statusCode, message: Self.errorMessage(in: errorBody) ?? "the chat request failed")
                    }
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        let event = try Self.parseStreamLine(line)
                        if let text = event.text, !text.isEmpty {
                            continuation.yield(text)
                        }
                        if event.done { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Audio

    /// Transcribes an audio file (`POST /v1/audio/transcriptions`).
    public func transcribe(fileURL: URL, model: String) async throws -> String {
        let boundary = "Beluga-\(UUID().uuidString)"
        let audio = try Data(contentsOf: fileURL)
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        field("model", model)
        field("response_format", "json")
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(fileURL.lastPathComponent)\"\r\nContent-Type: audio/wav\r\n\r\n")
        body.append(audio)
        body.append("\r\n--\(boundary)--\r\n")

        var request = URLRequest(url: baseURL.appendingPathComponent("v1/audio/transcriptions"))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120
        request.httpBody = body
        let data = try await send(request)
        return try Self.parseTranscription(from: data)
    }

    /// Turns text into speech (`POST /v1/audio/speech`). Returns WAV data.
    public func speech(text: String, model: String, voice: String? = nil, speed: Double = 1) async throws -> Data {
        let body = Self.speechBody(text: text, model: model, voice: voice, speed: speed)
        let request = try makeJSONRequest(path: "v1/audio/speech", body: body, timeout: 120)
        return try await send(request)
    }

    // MARK: Requests

    /// The `/v1/audio/speech` body. `speed` is left out at 1 (some servers
    /// reject it).
    public static func speechBody(text: String, model: String, voice: String?, speed: Double) -> [String: Any] {
        var body: [String: Any] = ["model": model, "input": text, "response_format": "wav"]
        if let voice, !voice.isEmpty { body["voice"] = voice }
        if abs(speed - 1) > 0.001 { body["speed"] = speed }
        return body
    }

    /// Builds a chat completions body. Public for tests.
    public static func chatBody(
        model: String,
        messages: [[String: String]],
        system: String?,
        stream: Bool,
        jsonSchema: [String: Any]?,
        temperature: Double?,
        maxTokens: Int?,
        grammar: String? = nil
    ) -> [String: Any] {
        var all = messages
        if let system, !system.isEmpty {
            all.insert(["role": "system", "content": system], at: 0)
        }
        var body: [String: Any] = ["model": model, "messages": all, "stream": stream]
        if let jsonSchema {
            body["response_format"] = [
                "type": "json_schema",
                "json_schema": ["name": "reply", "strict": true, "schema": jsonSchema] as [String: Any]
            ] as [String: Any]
        }
        // A GBNF grammar (not on Ollama): the reply cannot break its syntax.
        if let grammar { body["grammar"] = Self.grammar(grammar, for: model) }
        // No randomness, as in the golden suite. With a model file's own setting
        // LiteRT got 111 of 152 golden turns right, without it 136, and on
        // llama.cpp half a question got an answer 5 times in 8 (2026-12-23).
        body["temperature"] = temperature ?? 0
        if let maxTokens { body["max_tokens"] = maxTokens }
        // Thinking models (Gemma 4, Qwen) are slow when they reason first.
        // Both runners read this to turn reasoning off.
        body["reasoning_effort"] = "none"
        return body
    }

    private func requestBody(_ body: [String: Any]) -> [String: Any] {
        isOllama ? Self.ollamaBody(body) : body
    }

    /// Room for Beluga's prompt (14,000 tokens), history (4,000), a page it
    /// reads and a reply.
    static let ollamaContext = 32_768

    /// The same chat for Ollama's own API (`POST /api/chat`). Its `/v1` cannot
    /// set the context length, and on a Mac with less than 24 GB for models
    /// that is 4,096 tokens: Ollama would cut most of Beluga's prompt and say
    /// nothing. Reading the prompt again takes seconds, so the model also stays
    /// loaded for an hour, not Ollama's 5 minutes.
    static func ollamaBody(_ body: [String: Any]) -> [String: Any] {
        var options: [String: Any] = ["num_ctx": ollamaContext]
        options["temperature"] = body["temperature"]
        options["num_predict"] = body["max_tokens"]
        var result: [String: Any] = ["options": options, "think": false, "keep_alive": "1h"]
        for key in ["model", "messages", "stream"] { result[key] = body[key] }
        if let format = body["response_format"] as? [String: Any], let schema = format["json_schema"] as? [String: Any] {
            result["format"] = schema["schema"]
        }
        return result
    }

    /// Inkling 2 opens every reply with two header tokens, which llama.cpp
    /// takes out again. A grammar that does not allow them gives an empty
    /// reply (checked 2026-12-22: 30 of 30 empty without, 30 of 30 right with).
    static func grammar(_ grammar: String, for model: String) -> String {
        let root = "root ::= "
        guard model.lowercased().contains("inkling-2"), grammar.hasPrefix(root) else { return grammar }
        let lines = grammar.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let header = #""<|message_model|><|content_text|>""#
        return (["\(root)\(header) ( \(lines[0].dropFirst(root.count)) )"] + lines.dropFirst().map(String.init)).joined(separator: "\n")
    }

    private func makeJSONRequest(path: String, body: [String: Any], timeout: TimeInterval) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = timeout
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw RunnerError.unreachable(runner: runnerName)
        }
        guard let http = response as? HTTPURLResponse else {
            throw RunnerError.malformedResponse("No HTTP response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw RunnerError.httpStatus(code: http.statusCode, message: Self.errorMessage(in: data) ?? "unknown error")
        }
        return data
    }

    // MARK: Parsing (public for tests)

    /// Reads `choices[0].message.content` from a chat completion, or
    /// `message.content` from Ollama's own API.
    public static func parseChatContent(from data: Data) throws -> String {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let message = (object["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
                ?? object["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw RunnerError.malformedResponse("No reply text in: \(preview(data))")
        }
        return content
    }

    /// llama.cpp's `timings`: how many prompt tokens it had to read (not
    /// cached) and how long that took. nil when the reply has none.
    public static func parsePromptTiming(from data: Data) -> PromptTiming? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let timings = object["timings"] as? [String: Any],
              let tokens = (timings["prompt_n"] as? NSNumber)?.intValue,
              let milliseconds = (timings["prompt_ms"] as? NSNumber)?.doubleValue else { return nil }
        return PromptTiming(tokens: tokens, milliseconds: milliseconds)
    }

    /// Reads one server-sent-events line of a streamed chat completion.
    /// Lines that are empty or not `data:` give no text. Ollama's own API
    /// sends plain JSON lines instead.
    public static func parseStreamLine(_ line: String) throws -> (text: String?, done: Bool) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") {
            let data = Data(trimmed.utf8)
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw RunnerError.malformedResponse("Bad stream line: \(trimmed.prefix(50))")
            }
            if let error = errorMessage(in: data) { throw RunnerError.httpStatus(code: 0, message: error) }
            let message = object["message"] as? [String: Any]
            return (message?["content"] as? String, object["done"] as? Bool ?? false)
        }
        guard trimmed.hasPrefix("data:") else { return (nil, false) }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return (nil, true) }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else {
            throw RunnerError.malformedResponse("Bad stream line: \(payload.prefix(50))")
        }
        if let error = object["error"] as? [String: Any] {
            throw RunnerError.httpStatus(code: 0, message: error["message"] as? String ?? "stream error")
        }
        let choice = (object["choices"] as? [[String: Any]])?.first
        let delta = choice?["delta"] as? [String: Any]
        let finished = choice?["finish_reason"] is String
        return (delta?["content"] as? String, finished)
    }

    /// Reads `text` from a transcription reply.
    public static func parseTranscription(from data: Data) throws -> String {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let text = object["text"] as? String else {
            throw RunnerError.malformedResponse("No transcript in: \(preview(data))")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reads the message from `{"error": "…"}` or `{"error": {"message": "…"}}`.
    public static func errorMessage(in data: Data) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let text = object["error"] as? String { return text }
        if let error = object["error"] as? [String: Any] { return error["message"] as? String }
        return nil
    }

    private static func preview(_ data: Data) -> String {
        String((String(data: data, encoding: .utf8) ?? "<binary>").prefix(60))
    }
}

extension Data {
    mutating func append(_ string: String) {
        append(Data(string.utf8))
    }
}

/// How long the runner took to read the uncached part of a prompt.
public struct PromptTiming: Equatable {
    public let tokens: Int
    public let milliseconds: Double

    public init(tokens: Int, milliseconds: Double) {
        self.tokens = tokens
        self.milliseconds = milliseconds
    }
}
