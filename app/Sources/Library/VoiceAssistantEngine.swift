import Foundation
import AVFoundation

// MARK: - Pipeline Status

/// High-level state of one voice interaction.
public enum PipelineStatus: String {
    case idle
    case recording
    case transcribing
    case thinking
    case speaking
    case error

    /// Short human-readable label for the menu UI.
    public var displayLabel: String {
        switch self {
        case .idle:
            return "Idle"
        case .recording:
            return "Recording…"
        case .transcribing:
            return "Transcribing…"
        case .thinking:
            return "Thinking…"
        case .speaking:
            return "Speaking…"
        case .error:
            return "Error"
        }
    }
}

// MARK: - Voice Assistant Engine

/// Coordinates one full interaction: record → transcribe (STT) → reason
/// (LLM) → speak (TTS), using the engines selected on the model.
///
/// The UI drives it through `startListening()` / `stopListeningAndRespond()`
/// and observes progress via `onStatusChange` (or by polling `status`).
public final class VoiceAssistantEngine {
    /// Default system prompt for the main model; tuned for short spoken answers.
    public static let defaultSystemPrompt = SystemPrompts.main

    /// System prompt used for the main model (kept in sync with Settings).
    public var systemPrompt = SystemPrompts.main

    // Engine selections (kept in sync with VoiceAssistantModel).
    public var sttEngineID = "mac_builtin"
    public var llmEngineID = EngineFactory.automaticEngineID
    public var ttsEngineID = "mac_builtin"

    public private(set) var status: PipelineStatus = .idle
    public private(set) var lastTranscript: String?
    public private(set) var lastResponse: String?
    public private(set) var lastError: Error?

    /// Called whenever `status` changes (may fire on a background thread).
    public var onStatusChange: ((PipelineStatus) -> Void)?

    private let audioManager = AudioManager()
    private let ollamaClient: OllamaClient

    public init(ollamaClient: OllamaClient = OllamaClient()) {
        self.ollamaClient = ollamaClient
    }

    // MARK: - Interaction

    /// Requests microphone access and starts recording.
    public func startListening() async throws {
        guard status == .idle || status == .error else {
            throw VoiceEngineError.busy
        }

        let microphoneGranted = await Self.requestMicrophoneAccess()
        guard microphoneGranted else {
            lastError = VoiceEngineError.microphoneAccessDenied
            setStatus(.error)
            throw VoiceEngineError.microphoneAccessDenied
        }

        guard audioManager.startRecording() else {
            lastError = VoiceEngineError.recordingFailed
            setStatus(.error)
            throw VoiceEngineError.recordingFailed
        }

        setStatus(.recording)
    }

    /// Stops recording and runs the rest of the pipeline (STT → LLM → TTS),
    /// speaking the response out loud.
    public func stopListeningAndRespond() async {
        guard status == .recording else { return }

        guard let fileURL = audioManager.stopRecording() else {
            lastError = VoiceEngineError.recordingFailed
            setStatus(.error)
            return
        }

        do {
            setStatus(.transcribing)
            let sttEngine = EngineFactory.makeSTTEngine(for: sttEngineID)
            let transcript = try await sttEngine.transcribe(fileURL: fileURL)
            lastTranscript = transcript

            let prompt = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prompt.isEmpty else {
                // Nothing intelligible was heard; finish quietly.
                setStatus(.idle)
                return
            }

            setStatus(.thinking)
            let llmEngine = try await makeLLMEngine()
            let response = try await llmEngine.generate(prompt: prompt, system: systemPrompt)
            lastResponse = response

            setStatus(.speaking)
            let ttsEngine = EngineFactory.makeTTSEngine(for: ttsEngineID)
            try await ttsEngine.speak(text: response)

            setStatus(.idle)
        } catch {
            lastError = error
            setStatus(.error)
        }
    }

    // MARK: - Helpers

    /// Builds the LLM engine for the current selection.
    ///
    /// The "Automatic" sentinel asks the Ollama server which models are
    /// installed and picks the best one (largest non-tiny Gemma, else
    /// gemma → llama → qwen → first);
    /// any other engine ID is mapped to an Ollama model name as usual.
    /// Ollama being unreachable (or having no models installed) throws a
    /// human-readable error rather than crashing.
    private func makeLLMEngine() async throws -> LLMEngine {
        guard llmEngineID == EngineFactory.automaticEngineID else {
            return EngineFactory.makeLLMEngine(for: llmEngineID, client: ollamaClient)
        }
        let installed = try await ollamaClient.listModelInfos()
        guard let modelName = EngineFactory.resolveAutomaticMainModel(from: installed) else {
            throw VoiceEngineError.noModelsInstalled
        }
        return OllamaLLMEngine(model: modelName, client: ollamaClient)
    }

    private func setStatus(_ newStatus: PipelineStatus) {
        status = newStatus
        onStatusChange?(newStatus)
    }

    /// Requests microphone permission (compiles on macOS 13+).
    private static func requestMicrophoneAccess() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
    }
}