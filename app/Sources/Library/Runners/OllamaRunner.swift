import AppKit
import Foundation

// MARK: - Ollama runner

/// Uses the Ollama app's server at `127.0.0.1:11434`. Beluga never starts a
/// second Ollama: if it is installed but not running, Beluga opens the app.
public final class OllamaRunner: ModelRunner {
    public let kind = RunnerKind.ollama
    public let ollama: OllamaClient
    public let client: OpenAICompatibleClient
    private let fileManager: FileManager

    /// Voices of TTS models, filled by `listModels()`.
    public private(set) var voices: [String: [String]] = [:]

    public init(baseURL: URL = OllamaClient.defaultBaseURL, fileManager: FileManager = .default) {
        ollama = OllamaClient(baseURL: baseURL)
        client = OpenAICompatibleClient(baseURL: baseURL, runnerName: "Ollama")
        self.fileManager = fileManager
    }

    /// Where the Ollama app or CLI may live.
    public static let appPaths = ["/Applications/Ollama.app", NSHomeDirectory() + "/Applications/Ollama.app"]
    public static let binaryPaths = ["/usr/local/bin/ollama", "/opt/homebrew/bin/ollama"]

    public func isInstalled() -> Bool {
        (Self.appPaths + Self.binaryPaths).contains { fileManager.fileExists(atPath: $0) }
    }

    public func ensureRunning() async throws {
        if await ollama.isReachable() { return }
        guard isInstalled() else { throw RunnerError.notInstalled(runner: "Ollama") }
        if let app = Self.appPaths.first(where: { fileManager.fileExists(atPath: $0) }) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            _ = try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: configuration)
        } else if let binary = Self.binaryPaths.first(where: { fileManager.fileExists(atPath: $0) }) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = ["serve"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
        }
        for _ in 0..<20 {
            try await Task.sleep(nanoseconds: 500_000_000)
            if await ollama.isReachable() { return }
        }
        throw RunnerError.failedToStart(runner: "Ollama", detail: "Open the Ollama app and try again.")
    }

    public func listModels() async throws -> [RunnerModel] {
        let infos = try await ollama.listModelInfos()
        var models: [RunnerModel] = []
        var foundVoices: [String: [String]] = [:]
        for info in infos {
            let details = try? await ollama.show(model: info.name)
            let capabilities = ModelClassifier.ollamaCapabilities(details?.capabilities ?? ["completion"])
            if let voices = details?.voices, !voices.isEmpty {
                foundVoices[info.name] = voices
            }
            models.append(RunnerModel(id: info.name, size: info.size, capabilities: capabilities))
        }
        voices = foundVoices
        return models
    }

    public func download(_ model: CatalogModel, progress: @escaping (TransferProgress) -> Void) async throws {
        try await ensureRunning()
        try await ollama.pull(model: model.id, progress: progress)
    }

    public func canDelete(modelID: String) -> Bool { true }

    public func delete(modelID: String) async throws {
        try await ensureRunning()
        try await ollama.delete(model: modelID)
    }

    public func shutdown() {}

    /// Ollama's download page (Beluga does not install Ollama itself).
    public static let downloadPage = URL(string: "https://ollama.com/download")!
}
