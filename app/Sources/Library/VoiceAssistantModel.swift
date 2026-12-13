import Foundation
import SwiftUI

// MARK: - Voice Assistant Model

/// Main model for the voice assistant application. Settings persist in
/// `UserDefaults`.
public class VoiceAssistantModel: ObservableObject {
    /// `UserDefaults` keys.
    enum Key {
        static let sttEngine = "sttEngine"
        static let llmEngine = "llmEngine"
        static let ttsEngine = "ttsEngine"
        static let emotionModel = "emotionModel"
        static let hotkey = "hotkey"
        static let pauseDetection = "pauseDetection"
        static let listeningMode = "listeningMode"
        static let mainPrompt = "mainSystemPrompt"
        static let emotionPrompt = "emotionSystemPrompt"
    }

    /// Listening mode values.
    public enum ListeningMode {
        /// Live conversation: emotion model, pause detection, barge-in.
        public static let interactive = "interactive"
        /// Push to talk: record, then press Stop to get an answer.
        public static let manual = "manual"
    }

    private let defaults: UserDefaults

    @Published public var isListening = false

    @Published public var currentSTTEngine: String {
        didSet { defaults.set(currentSTTEngine, forKey: Key.sttEngine) }
    }
    @Published public var currentLLMEngine: String {
        didSet { defaults.set(currentLLMEngine, forKey: Key.llmEngine) }
    }
    @Published public var currentTTSEngine: String {
        didSet { defaults.set(currentTTSEngine, forKey: Key.ttsEngine) }
    }
    /// Emotion model setting: "Automatic", "Off" or an Ollama model name.
    @Published public var currentEmotionModel: String {
        didSet { defaults.set(currentEmotionModel, forKey: Key.emotionModel) }
    }
    @Published public var hotkey: String {
        didSet { defaults.set(hotkey, forKey: Key.hotkey) }
    }
    @Published public var pauseDetection: String {
        didSet { defaults.set(pauseDetection, forKey: Key.pauseDetection) }
    }
    @Published public var listeningMode: String {
        didSet { defaults.set(listeningMode, forKey: Key.listeningMode) }
    }
    /// System instruction for the main model (editable in Settings).
    @Published public var mainSystemPrompt: String {
        didSet {
            defaults.set(mainSystemPrompt, forKey: Key.mainPrompt)
            voiceEngine.systemPrompt = mainSystemPrompt
        }
    }
    /// System instruction for the emotion model (editable in Settings).
    @Published public var emotionSystemPrompt: String {
        didSet { defaults.set(emotionSystemPrompt, forKey: Key.emotionPrompt) }
    }

    // MARK: - Voice pipeline

    /// Push-to-talk pipeline: record → transcribe (STT) → reason (LLM) → speak (TTS).
    public let voiceEngine = VoiceAssistantEngine()

    /// Live conversation (created on first use, so tests never touch audio).
    public private(set) lazy var conversation: ConversationEngine = makeConversation()

    /// Client used to populate the LLM engine list from the Ollama server.
    private let ollamaClient = OllamaClient()

    /// Current pipeline state (idle / recording / transcribing / thinking / speaking / error).
    @Published public var pipelineStatus: PipelineStatus = .idle

    /// The most recent pipeline error, if any (surfaced in the menu).
    @Published public var lastErrorMessage: String?

    /// The current reaction emoji (not spoken).
    @Published public var currentStatusEmoji: String?

    /// True while the main model is working on an answer.
    @Published public var isThinking: Bool = false

    /// True while a live conversation runs.
    @Published public private(set) var isConversationActive = false

    /// What the notch overlay shows.
    @Published public var overlay = OverlayState.hidden

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        currentSTTEngine = defaults.string(forKey: Key.sttEngine) ?? "mac_builtin"
        currentLLMEngine = defaults.string(forKey: Key.llmEngine) ?? EngineFactory.automaticEngineID
        currentTTSEngine = defaults.string(forKey: Key.ttsEngine) ?? "mac_builtin"
        currentEmotionModel = defaults.string(forKey: Key.emotionModel) ?? EmotionModel.automaticID
        hotkey = defaults.string(forKey: Key.hotkey) ?? "Command+Shift+V"
        pauseDetection = defaults.string(forKey: Key.pauseDetection) ?? "medium"
        listeningMode = defaults.string(forKey: Key.listeningMode) ?? ListeningMode.interactive
        mainSystemPrompt = defaults.string(forKey: Key.mainPrompt) ?? SystemPrompts.main
        emotionSystemPrompt = defaults.string(forKey: Key.emotionPrompt) ?? SystemPrompts.emotion

        voiceEngine.sttEngineID = currentSTTEngine
        voiceEngine.llmEngineID = currentLLMEngine
        voiceEngine.ttsEngineID = currentTTSEngine
        voiceEngine.systemPrompt = mainSystemPrompt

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

    /// Emotion model choices: "Automatic", "Off", then installed models.
    public var availableEmotionModels: [String] {
        [EmotionModel.automaticID, EmotionModel.offID] + availableLLMEngines.dropFirst()
    }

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

    // MARK: - Listening

    /// Starts listening: a live conversation in interactive mode, or a
    /// push-to-talk recording in manual mode.
    public func startListening() {
        lastErrorMessage = nil
        if listeningMode == ListeningMode.interactive {
            isConversationActive = true
            Task {
                await conversation.start()
            }
            return
        }
        Task {
            // Failures (denied microphone access, recording problems) are
            // surfaced through the engine's onStatusChange callback, which
            // mirrors `pipelineStatus` / `lastErrorMessage` above.
            try? await voiceEngine.startListening()
        }
    }

    /// Interactive: end the current turn now. Manual: stop recording and run
    /// STT → LLM → TTS.
    public func stopListeningAndRespond() {
        if isConversationActive {
            conversation.finishTurn()
            return
        }
        Task {
            await voiceEngine.stopListeningAndRespond()
        }
    }

    /// Stops a live conversation completely.
    public func endConversation() {
        guard isConversationActive else { return }
        conversation.stop()
    }

    /// Title of the main menu button for the current state.
    public var primaryActionTitle: String {
        if isConversationActive {
            switch pipelineStatus {
            case .recording:
                return "Done Talking"
            case .thinking, .speaking, .transcribing:
                return "Stop"
            case .idle, .error:
                return "Start Listening"
            }
        }
        return isListening ? "Stop Listening" : "Start Listening"
    }

    /// Runs the main menu button's action for the current state.
    public func performPrimaryAction() {
        if isConversationActive {
            switch pipelineStatus {
            case .recording:
                stopListeningAndRespond()
            case .thinking, .speaking, .transcribing:
                endConversation()
            case .idle, .error:
                startListening()
            }
            return
        }
        if isListening {
            stopListeningAndRespond()
        } else {
            startListening()
        }
    }

    /// True while the push-to-talk pipeline is mid-interaction (past recording).
    public var isPipelineBusy: Bool {
        guard !isConversationActive else { return false }
        return pipelineStatus == .transcribing || pipelineStatus == .thinking || pipelineStatus == .speaking
    }

    /// Human-readable status line for the menu UI.
    public var statusText: String {
        if pipelineStatus != .idle {
            return pipelineStatus.displayLabel
        }
        return isListening ? "Listening" : "Not Listening"
    }

    // MARK: - Conversation wiring

    private func makeConversation() -> ConversationEngine {
        let engine = ConversationEngine(ollama: ollamaClient) { [weak self] in
            guard let self else {
                return ConversationConfig(
                    mainModelID: EngineFactory.automaticEngineID,
                    emotionModelID: EmotionModel.automaticID,
                    mainPrompt: SystemPrompts.main,
                    emotionPrompt: SystemPrompts.emotion,
                    timings: .forSensitivity("medium")
                )
            }
            return ConversationConfig(
                mainModelID: self.currentLLMEngine,
                emotionModelID: self.currentEmotionModel,
                mainPrompt: self.mainSystemPrompt,
                emotionPrompt: self.emotionSystemPrompt,
                timings: .forSensitivity(self.pauseDetection)
            )
        }
        engine.onPhaseChange = { [weak self] phase in
            self?.conversationPhaseChanged(phase)
        }
        engine.onEmoji = { [weak self] emoji, motion in
            self?.showEmoji(emoji, motion: motion)
        }
        engine.onError = { [weak self] error in
            self?.conversationFailed(error)
        }
        return engine
    }

    private func conversationPhaseChanged(_ phase: ConversationEngine.Phase) {
        switch phase {
        case .idle:
            isConversationActive = false
            pipelineStatus = .idle
            isListening = false
            isThinking = false
            currentStatusEmoji = nil
            if overlay.motion != .error {
                overlay.isVisible = false
            }
        case .listening:
            isConversationActive = true
            pipelineStatus = .recording
            isListening = true
            isThinking = false
        case .thinking:
            pipelineStatus = .thinking
            isListening = false
            isThinking = true
        case .speaking:
            pipelineStatus = .speaking
            isListening = false
            isThinking = false
        }
    }

    private func showEmoji(_ emoji: String, motion: OverlayMotion) {
        currentStatusEmoji = emoji
        var next = overlay
        next.isVisible = true
        next.emoji = emoji
        next.motion = motion
        if motion == .reaction {
            next.popCount += 1
        }
        overlay = next
    }

    private func conversationFailed(_ error: Error) {
        isConversationActive = false
        pipelineStatus = .error
        isListening = false
        isThinking = false
        lastErrorMessage = error.localizedDescription
        showEmoji(OverlayEmoji.error, motion: .error)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.overlay.motion == .error else { return }
            self.overlay.isVisible = false
        }
    }

    // MARK: - Settings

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

    /// Set the emotion model ("Automatic", "Off" or an Ollama model name).
    public func setEmotionModel(_ model: String) {
        currentEmotionModel = model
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

    /// Restore the default main-model system instruction.
    public func resetMainSystemPrompt() {
        mainSystemPrompt = SystemPrompts.main
    }

    /// Restore the default emotion-model system instruction.
    public func resetEmotionSystemPrompt() {
        emotionSystemPrompt = SystemPrompts.emotion
    }
}
