import Foundation
import Speech
import AVFoundation

// MARK: - Engine Errors

/// Errors surfaced by the voice pipeline engines.
public enum VoiceEngineError: LocalizedError {
    /// The selected engine exists in the UI but is not wired up yet.
    case notImplemented(String)
    /// The user denied speech-recognition authorization.
    case speechAuthorizationDenied
    /// Speech recognition is not available on this system.
    case speechRecognitionUnavailable
    /// The user denied microphone access.
    case microphoneAccessDenied
    /// Audio recording could not be started or stopped.
    case recordingFailed
    /// The assistant is already handling an interaction.
    case busy
    /// The "Automatic" selection found no installed Ollama models to pick.
    case noModelsInstalled

    public var errorDescription: String? {
        switch self {
        case .notImplemented(let engineID):
            return "The \(engineID) engine is not implemented yet. Please pick another engine."
        case .speechAuthorizationDenied:
            return "Speech recognition permission was denied. Enable it in System Settings → Privacy & Security → Speech Recognition."
        case .speechRecognitionUnavailable:
            return "Speech recognition is not available on this system right now."
        case .microphoneAccessDenied:
            return "Microphone access was denied. Enable it in System Settings → Privacy & Security → Microphone."
        case .recordingFailed:
            return "Audio recording failed to start or stop."
        case .busy:
            return "The assistant is already handling an interaction."
        case .noModelsInstalled:
            return "No Ollama models are installed, so Automatic has nothing to pick. Install one with `ollama pull <model>` or choose a specific engine."
        }
    }
}

// MARK: - Engine Protocols

/// Converts a recorded audio file into text.
public protocol STTEngine {
    func transcribe(fileURL: URL) async throws -> String
}

/// Generates a text response from a prompt (language model).
public protocol LLMEngine {
    func generate(prompt: String, system: String?) async throws -> String
}

/// Speaks text out loud.
public protocol TTSEngine {
    func speak(text: String) async throws
}

// MARK: - Built-in macOS STT (Speech framework)

/// Transcribes a recorded audio file using Apple's Speech framework.
public final class MacBuiltinSTTEngine: STTEngine {
    public init() {}

    public func transcribe(fileURL: URL) async throws -> String {
        let authorization = await Self.requestSpeechAuthorization()
        guard authorization == .authorized else {
            throw VoiceEngineError.speechAuthorizationDenied
        }

        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            throw VoiceEngineError.speechRecognitionUnavailable
        }

        let request = SFSpeechURLRecognitionRequest(url: fileURL)

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            let box = SpeechRecognitionBox()
            let task = recognizer.recognitionTask(with: request) { result, error in
                guard !box.resumed else { return }
                if let error {
                    box.finish()
                    continuation.resume(throwing: error)
                    return
                }
                guard let result, result.isFinal else { return }
                box.finish()
                continuation.resume(returning: result.bestTranscription.formattedString)
            }
            box.task = task
        }
    }

    private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }
}

/// Keeps the recognition task (and a resume-once flag) alive for the
/// duration of one transcription.
private final class SpeechRecognitionBox {
    var task: SFSpeechRecognitionTask?
    var resumed = false

    func finish() {
        resumed = true
        task = nil
    }
}

// MARK: - Stub STT Engines

/// Placeholder for a local Whisper C++ implementation (not yet wired up).
public final class WhisperCppSTTEngine: STTEngine {
    public init() {}

    public func transcribe(fileURL: URL) async throws -> String {
        throw VoiceEngineError.notImplemented("whisper_cpp")
    }
}

/// Placeholder for the LFM3-Audio Ollama model (not yet wired up).
public final class Lfm3AudioSTTEngine: STTEngine {
    public init() {}

    public func transcribe(fileURL: URL) async throws -> String {
        throw VoiceEngineError.notImplemented("lfm3-audio")
    }
}

// MARK: - Ollama LLM Engines

/// Generates responses through a local Ollama server.
public final class OllamaLLMEngine: LLMEngine {
    /// The Ollama model name used for generation (e.g. "llama3").
    public let model: String

    private let client: OllamaClient

    public init(model: String, client: OllamaClient = OllamaClient()) {
        self.model = model
        self.client = client
    }

    public func generate(prompt: String, system: String?) async throws -> String {
        let messages: [[String: String]] = [
            ["role": "user", "content": prompt]
        ]
        return try await client.chat(model: model, messages: messages, system: system)
    }
}

// MARK: - Built-in macOS TTS (AVFoundation)

/// Speaks text using the built-in macOS speech synthesizer.
public final class MacBuiltinTTSEngine: TTSEngine {
    public init() {}

    public func speak(text: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let utterance = AVSpeechUtterance(string: text)
            let synthesizer = AVSpeechSynthesizer()
            let delegate = SynthesisDelegate(continuation: continuation)
            // Retain the session (synthesizer + delegate) until synthesis
            // finishes, so the delegate chain is never torn down mid-speech
            // (`AVSpeechSynthesizer.delegate` is weak).
            SynthesisDelegate.retain(synthesizer, delegate)
            synthesizer.delegate = delegate
            synthesizer.speak(utterance)
        }
    }
}

/// Bridge between `AVSpeechSynthesizer`'s delegate callbacks and the async
/// continuation.
private final class SynthesisDelegate: NSObject, AVSpeechSynthesizerDelegate {
    private let continuation: CheckedContinuation<Void, Error>
    private var finished = false

    private static let lock = NSLock()
    /// In-flight sessions, keyed by delegate identity. Keeping the synthesizer
    /// here guarantees it outlives the `speak()` call frame.
    private static var activeSessions: [ObjectIdentifier: (synthesizer: AVSpeechSynthesizer, delegate: SynthesisDelegate)] = [:]

    init(continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    static func retain(_ synthesizer: AVSpeechSynthesizer, _ delegate: SynthesisDelegate) {
        lock.lock()
        activeSessions[ObjectIdentifier(delegate)] = (synthesizer, delegate)
        lock.unlock()
    }

    static func release(_ delegate: SynthesisDelegate) {
        lock.lock()
        activeSessions[ObjectIdentifier(delegate)] = nil
        lock.unlock()
    }

    private func completeOnce() {
        guard !finished else { return }
        finished = true
        SynthesisDelegate.release(self)
        continuation.resume()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        completeOnce()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        completeOnce()
    }
}

// MARK: - Stub TTS Engines

/// Placeholder for the Phonon Ollama model (not yet wired up).
public final class PhononTTSEngine: TTSEngine {
    public init() {}

    public func speak(text: String) async throws {
        throw VoiceEngineError.notImplemented("phonon")
    }
}

/// Placeholder for the LFM3-Omni Ollama model (not yet wired up).
public final class Lfm3OmniTTSEngine: TTSEngine {
    public init() {}

    public func speak(text: String) async throws {
        throw VoiceEngineError.notImplemented("lfm3-omni")
    }
}

// MARK: - Engine Factory

/// Creates concrete engine instances from engine IDs (the ones shown in the
/// settings UI, e.g. "mac_builtin", "ollama_llama3").
public enum EngineFactory {
    /// Sentinel engine ID meaning "pick the best installed Ollama model
    /// automatically". Requires no configuration and is the default LLM
    /// selection.
    public static let automaticEngineID = "Automatic"

    /// Picks a model name for the Automatic selection from the list of
    /// installed Ollama models.
    ///
    /// Priority: the first name whose lowercased form contains "gemma",
    /// else the first containing "llama", else the first containing "qwen",
    /// else the first name in the list. Returns `nil` for an empty list.
    public static func resolveAutomaticModel(from names: [String]) -> String? {
        func firstContaining(_ needle: String) -> String? {
            names.first { $0.lowercased().contains(needle) }
        }
        return firstContaining("gemma")
            ?? firstContaining("llama")
            ?? firstContaining("qwen")
            ?? names.first
    }

    /// Picks the main model for the Automatic selection.
    ///
    /// Prefers the largest installed Gemma that is not a tiny model (270m,
    /// 1b, e2b) and not larger than `maxSize` bytes. Embedding, guard and
    /// function-calling models are never picked. Falls back to
    /// `resolveAutomaticModel(from:)` over the remaining names.
    public static func resolveAutomaticMainModel(from models: [OllamaModelInfo], maxSize: Int64 = 20_000_000_000) -> String? {
        let excluded = ["embed", "shield", "guard", "functiongemma"]
        let usable = models.filter { model in
            let name = model.name.lowercased()
            return !excluded.contains { name.contains($0) }
        }
        let tinyMarkers = [":270m", ":1b", "e2b"]
        let gemmas = usable.filter { model in
            let name = model.name.lowercased()
            return name.contains("gemma")
                && !tinyMarkers.contains { name.contains($0) }
                && (model.size == 0 || model.size <= maxSize)
        }
        if let best = gemmas.max(by: { $0.size < $1.size }) {
            return best.name
        }
        return resolveAutomaticModel(from: usable.map(\.name))
    }

    public static func makeSTTEngine(for id: String) -> STTEngine {
        switch id {
        case "mac_builtin":
            return MacBuiltinSTTEngine()
        case "whisper_cpp":
            return WhisperCppSTTEngine()
        case "lfm3-audio":
            return Lfm3AudioSTTEngine()
        default:
            // Unknown IDs fall back to the built-in engine so the pipeline
            // keeps working.
            return MacBuiltinSTTEngine()
        }
    }

    public static func makeLLMEngine(for id: String, client: OllamaClient = OllamaClient()) -> LLMEngine {
        // All LLM engines go through Ollama; map the engine ID to an Ollama
        // model name (e.g. "ollama_llama3" -> "llama3").
        return OllamaLLMEngine(model: OllamaClient.ollamaModelName(for: id), client: client)
    }

    public static func makeTTSEngine(for id: String) -> TTSEngine {
        switch id {
        case "mac_builtin":
            return MacBuiltinTTSEngine()
        case "phonon":
            return PhononTTSEngine()
        case "lfm3-omni":
            return Lfm3OmniTTSEngine()
        default:
            // Unknown IDs fall back to the built-in engine so the pipeline
            // keeps working.
            return MacBuiltinTTSEngine()
        }
    }
}