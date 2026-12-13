import Foundation

// MARK: - Ollama native API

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

/// What `/api/show` tells us about a model.
public struct OllamaModelDetails: Equatable {
    /// e.g. `completion`, `audio`, `speech`, `vision`, `tools`.
    public let capabilities: [String]
    /// Voices of a text-to-speech model (empty for others).
    public let voices: [String]
}

/// Client for Ollama's own API (`/api/tags`, `/api/show`, `/api/pull`).
/// Chat and audio go through `OpenAICompatibleClient` instead.
public final class OllamaClient {
    public static let defaultBaseURL = URL(string: "http://127.0.0.1:11434")!

    public let baseURL: URL
    private let session: URLSession

    public init(baseURL: URL = OllamaClient.defaultBaseURL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    /// True if the server answers within a second.
    public func isReachable() async -> Bool {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/version"))
        request.timeoutInterval = 1
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return http.statusCode == 200
    }

    /// Lists installed models (`GET /api/tags`).
    public func listModelInfos() async throws -> [OllamaModelInfo] {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        request.timeoutInterval = 10
        return try Self.parseModelInfos(from: try await send(request))
    }

    /// Capabilities and voices of one model (`POST /api/show`).
    public func show(model: String) async throws -> OllamaModelDetails {
        let request = try jsonRequest(path: "api/show", body: ["model": model], timeout: 10)
        return try Self.parseDetails(from: try await send(request))
    }

    /// Downloads a model (`POST /api/pull`, streamed progress).
    public func pull(model: String, progress: @escaping (TransferProgress) -> Void) async throws {
        let request = try jsonRequest(path: "api/pull", body: ["model": model, "stream": true], timeout: 3600)
        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw RunnerError.unreachable(runner: "Ollama")
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw RunnerError.downloadFailed("Ollama refused to download \(model).")
        }
        for try await line in bytes.lines {
            if Task.isCancelled { return }
            if let update = try Self.parsePullLine(line) {
                progress(update)
            }
        }
    }

    /// Deletes a model (`DELETE /api/delete`).
    public func delete(model: String) async throws {
        var request = try jsonRequest(path: "api/delete", body: ["model": model], timeout: 30)
        request.httpMethod = "DELETE"
        _ = try await send(request)
    }

    // MARK: Parsing (public for tests)

    public static func parseModelInfos(from data: Data) throws -> [OllamaModelInfo] {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let models = object["models"] as? [[String: Any]] else {
            throw RunnerError.malformedResponse("Bad model list from Ollama.")
        }
        return models.compactMap { model in
            guard let name = model["name"] as? String else { return nil }
            let size = (model["size"] as? NSNumber)?.int64Value ?? 0
            return OllamaModelInfo(name: name, size: size)
        }
    }

    public static func parseModelNames(from data: Data) throws -> [String] {
        try parseModelInfos(from: data).map(\.name)
    }

    public static func parseDetails(from data: Data) throws -> OllamaModelDetails {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw RunnerError.malformedResponse("Bad model details from Ollama.")
        }
        return OllamaModelDetails(
            capabilities: object["capabilities"] as? [String] ?? [],
            voices: object["voices"] as? [String] ?? []
        )
    }

    /// One line of `/api/pull` progress. Throws on `{"error": …}`.
    public static func parsePullLine(_ line: String) throws -> TransferProgress? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let object = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
            return nil
        }
        if let error = object["error"] as? String {
            throw RunnerError.downloadFailed(error)
        }
        let status = object["status"] as? String ?? ""
        let total = (object["total"] as? NSNumber)?.doubleValue ?? 0
        let completed = (object["completed"] as? NSNumber)?.doubleValue ?? 0
        let fraction = total > 0 ? min(completed / total, 1) : (status == "success" ? 1 : nil)
        return TransferProgress(fraction: fraction, status: status)
    }

    // MARK: Helpers

    private func jsonRequest(path: String, body: [String: Any], timeout: TimeInterval) throws -> URLRequest {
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
            throw RunnerError.unreachable(runner: "Ollama")
        }
        guard let http = response as? HTTPURLResponse else {
            throw RunnerError.malformedResponse("No HTTP response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw RunnerError.httpStatus(code: http.statusCode, message: OpenAICompatibleClient.errorMessage(in: data) ?? "unknown error")
        }
        return data
    }
}
