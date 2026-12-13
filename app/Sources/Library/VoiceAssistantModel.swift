import Foundation
import SwiftUI

// MARK: - Voice Assistant Model

/// Main model for the voice assistant application
public class VoiceAssistantModel: ObservableObject {
    @Published public var isListening = false
    @Published public var currentSTTEngine = "mac_builtin"
    @Published public var currentLLMEngine = EngineFactory.automaticEngineID
    @Published public var currentTTSEngine = "mac_builtin"
    @Published public var hotkey = "Command+Shift+V"
    @Published public var pauseDetection = "medium"
    @Published public var listeningMode = "manual"

    // MARK: - Voice pipeline

    /// The record → transcribe (STT) → reason (LLM) → speak (TTS) pipeline.
    public let voiceEngine = VoiceAssistantEngine()

    /// Client used to populate the LLM engine list from the Ollama server.
    private let ollamaClient = OllamaClient()

    /// Current pipeline state (idle / recording / transcribing / thinking / speaking / error).
    @Published public var pipelineStatus: PipelineStatus = .idle

    /// The most recent pipeline error, if any (surfaced in the menu).
    @Published public var lastErrorMessage: String?

    /// The LLM's current non-verbal reaction emoji (e.g., 🧠). This is *not* spoken.
    @Published public var currentStatusEmoji: String?

    /// True when the system is processing internally (e.g., long pauses detected).
    @Published public var isThinking: Bool = false

    public init() {
        // Mirror pipeline status onto the published state (dispatched to the
        // main thread so the SwiftUI menu updates cleanly).
        voiceEngine.onStatusChange = { [weak self] status in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.pipelineStatus = status
                self.isListening = (status == .recording)
                if status == .error {
                    self.lastErrorMessage = self.voiceEngine.lastError?.localizedDescription
                        ?? "Something went wrong."
                } else {
                    self.lastErrorMessage = nil
                }
            }
        }

        // Best-effort: populate the LLM engine list from the Ollama server
        // at launch. If Ollama is down (or not installed), the request
        // fails quietly and the list simply stays ["Automatic"] — the
        // app must never block or fail to launch because of this.
        Task { [weak self] in
            await self?.refreshLLMEngines()
        }
    }

    // Available engines
    public let availableSTTEngines = [
        "mac_builtin",
        "whisper_cpp",
        "lfm3-audio"
    ]

    /// LLM engines: always starts with "Automatic", then the models
    /// installed on the Ollama server (populated by `refreshLLMEngines()`).
    @Published public var availableLLMEngines = [EngineFactory.automaticEngineID]

    /// Fetches the models installed on the Ollama server and updates
    /// `availableLLMEngines` ("Automatic" first, then the installed model
    /// names).
    ///
    /// Best-effort: if Ollama is unreachable or the request fails, the
    /// current list is left untouched (at worst `["Automatic"]`, which is
    /// all the Automatic selection needs).
    public func refreshLLMEngines() async {
        let names: [String]
        do {
            names = try await ollamaClient.listModels()
        } catch {
            // Ollama may simply not be running; that is not an error worth
            // surfacing at launch — keep the current list.
            return
        }
        let engines = [EngineFactory.automaticEngineID] + names
        await setAvailableLLMEngines(engines)
    }

    @MainActor
    private func setAvailableLLMEngines(_ engines: [String]) {
        availableLLMEngines = engines
    }

    public let availableTTSEngines = [
        "mac_builtin",
        "phonon",
        "lfm3-omni"
    ]

    // Engine capabilities
    public let sttCapabilities = [
        "mac_builtin": "Built-in macOS speech recognition",
        "whisper_cpp": "Local Whisper implementation",
        "lfm3-audio": "Ollama LFM3 audio model"
    ]

    public let llmCapabilities = [
        "ollama_llama3": "Llama3 via Ollama",
        "ollama_mistral": "Mistral via Ollama",
        "qwen3-coder:30b": "Qwen3 Coder 30B model"
    ]

    public let ttsCapabilities = [
        "mac_builtin": "Built-in macOS text-to-speech",
        "phonon": "Ollama Phonon model",
        "lfm3-omni": "Ollama LFM3 Omni model"
    ]

    /// Toggle the listening state (simple state flip; the real pipeline is
    /// driven by `startListening()` / `stopListeningAndRespond()`).
    public func toggleListening() {
        isListening.toggle()
    }

    /// Start a real interaction: request microphone access and record.
    public func startListening() {
        Task {
            // Failures (denied microphone access, recording problems) are
            // surfaced through the engine's onStatusChange callback, which
            // mirrors `pipelineStatus` / `lastErrorMessage` above.
            try? await voiceEngine.startListening()
        }
    }

    /// Stop recording and run STT → LLM → TTS, speaking the response.
    public func stopListeningAndRespond() {
        Task {
            await voiceEngine.stopListeningAndRespond()
        }
    }

    /// True while the pipeline is mid-interaction (past recording).
    public var isPipelineBusy: Bool {
        pipelineStatus == .transcribing || pipelineStatus == .thinking || pipelineStatus == .speaking
    }

    /// Human-readable status line for the menu UI.
    public var statusText: String {
        if pipelineStatus != .idle {
            return pipelineStatus.displayLabel
        }
        return isListening ? "Listening" : "Not Listening"
    }

    /// Set STT engine
    public func setSTTEngine(_ engine: String) {
        currentSTTEngine = engine
        voiceEngine.sttEngineID = engine
    }

    /// Set LLM engine. Accepts the "Automatic" sentinel as well as any
    /// Ollama model name from `availableLLMEngines`.
    public func setLLMEngine(_ engine: String) {
        currentLLMEngine = engine
        voiceEngine.llmEngineID = engine
    }

    /// Set TTS engine
    public func setTTSEngine(_ engine: String) {
        currentTTSEngine = engine
        voiceEngine.ttsEngineID = engine
    }

    /// Set hotkey
    public func setHotkey(_ key: String) {
        hotkey = key
    }

    /// Set pause detection sensitivity
    public func setPauseDetection(_ level: String) {
        pauseDetection = level
    }

    /// Set listening mode
    public func setListeningMode(_ mode: String) {
        listeningMode = mode
    }
}