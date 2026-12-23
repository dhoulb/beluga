import Foundation

// MARK: - Runner kind

/// The app that runs models on the Mac.
public enum RunnerKind: String, CaseIterable, Identifiable {
    case llamaCpp = "llama.cpp"
    case ollama = "ollama"
    /// LiteRT on Apple's Neural Engine, and on the GPU. The GPU came first,
    /// so it keeps the plain name in the settings.
    case litertNeuralEngine = "litert-neural-engine"
    case litert = "litert"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .llamaCpp: return "llama.cpp"
        case .ollama: return "Ollama"
        case .litertNeuralEngine: return "LiteRT Neural Engine"
        case .litert: return "LiteRT GPU"
        }
    }

    /// The macOS version it needs, if newer than Beluga's own: LiteRT reaches
    /// the Neural Engine through Core AI, which came with macOS 27.
    public var minimumMacOS: Int { self == .litertNeuralEngine ? 27 : 0 }

    /// Why this Mac cannot run it, or nil.
    public func macProblem(macOS: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> String? {
        guard macOS < minimumMacOS else { return nil }
        return "\(displayName) needs macOS \(minimumMacOS) or later. This Mac has macOS \(macOS)."
    }

    /// The default when nothing is chosen yet: llama.cpp, unless only
    /// Ollama is installed.
    public static func defaultKind(llamaCppFound: Bool, ollamaFound: Bool) -> RunnerKind {
        if !llamaCppFound && ollamaFound { return .ollama }
        return .llamaCpp
    }

    /// "Pick the runner that's ready": before the user picks a runner,
    /// llama.cpp is the default, but Ollama wins when it already has a
    /// Brain model and llama.cpp has none.
    public static func readyKind(llamaCppFound: Bool, ollamaFound: Bool, llamaCppHasBrain: Bool, ollamaHasBrain: Bool) -> RunnerKind {
        if ollamaFound && ollamaHasBrain && !llamaCppHasBrain { return .ollama }
        if llamaCppFound && llamaCppHasBrain { return .llamaCpp }
        return defaultKind(llamaCppFound: llamaCppFound, ollamaFound: ollamaFound)
    }
}

// MARK: - Models

/// What a model can do.
public enum ModelCapability: String, Hashable {
    /// Text chat (the Brain).
    case chat
    /// Takes audio and gives text (listening).
    case transcription
    /// Takes text and gives audio (voice).
    case speech
}

/// A model installed in a runner.
public struct RunnerModel: Equatable, Identifiable {
    public let id: String
    /// Size on disk in bytes (0 if unknown).
    public let size: Int64
    public let capabilities: Set<ModelCapability>

    public init(id: String, size: Int64 = 0, capabilities: Set<ModelCapability>) {
        self.id = id
        self.size = size
        self.capabilities = capabilities
    }
}

/// Progress of a download or install.
public struct TransferProgress: Equatable {
    /// 0…1, or nil while the size is unknown.
    public var fraction: Double?
    public var status: String

    public init(fraction: Double?, status: String) {
        self.fraction = fraction
        self.status = status
    }
}

// MARK: - Runner protocol

/// A local model runner: llama.cpp, Ollama or LiteRT.
public protocol ModelRunner: AnyObject {
    var kind: RunnerKind { get }
    /// True if the runner app or binary is on this Mac.
    func isInstalled() -> Bool
    /// Starts the runner's server if needed. Throws if it cannot.
    func ensureRunning() async throws
    /// Client for the runner's OpenAI-compatible API. Valid after `ensureRunning()`.
    var client: OpenAICompatibleClient { get }
    /// Lists installed models with what they can do.
    func listModels() async throws -> [RunnerModel]
    /// Downloads a catalog model into the runner.
    func download(_ model: CatalogModel, progress: @escaping (TransferProgress) -> Void) async throws
    /// True if Beluga can delete this installed model.
    func canDelete(modelID: String) -> Bool
    /// Deletes an installed model from the runner.
    func delete(modelID: String) async throws
    /// Stops anything Beluga started (llama.cpp server). Called at quit.
    func shutdown()
}

// MARK: - Capability rules

public enum ModelClassifier {
    /// Ollama reports capabilities from `/api/show`: `completion`, `audio`
    /// (takes audio in) and `speech` (text to speech).
    public static func ollamaCapabilities(_ reported: [String]) -> Set<ModelCapability> {
        var result = Set<ModelCapability>()
        if reported.contains("completion") { result.insert(.chat) }
        if reported.contains("audio") { result.insert(.transcription) }
        if reported.contains("speech") { result.insert(.speech) }
        return result
    }

    /// llama.cpp only knows a model's abilities once it loads, so this
    /// decides by name. Returns nil for models llama.cpp cannot run
    /// (Parakeet is in the shared Hugging Face cache but fails to load).
    public static func llamaCppCapabilities(id: String) -> Set<ModelCapability>? {
        let name = id.lowercased()
        let unsupported = ["parakeet", "embed", "rerank", "mmproj"]
        if unsupported.contains(where: name.contains) { return nil }
        if ["tts", "outetts", "kokoro", "orpheus"].contains(where: name.contains) {
            return [.speech]
        }
        if ["whisper", "voxtral", "ultravox", "qwen2-audio", "asr"].contains(where: name.contains) {
            return [.transcription]
        }
        // Gemma 3n and the small Gemma 4 models take audio as well as text.
        if name.contains("gemma-3n") || name.contains("gemma-4-e2b") || name.contains("gemma-4-e4b") {
            return [.chat, .transcription]
        }
        return [.chat]
    }
}
