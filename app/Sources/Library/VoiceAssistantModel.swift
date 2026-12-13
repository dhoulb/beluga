import Foundation
import SwiftUI
import Combine

// MARK: - Pipeline Status

/// What Beluga is doing, for the menu and its icon.
public enum PipelineStatus: String {
    case idle
    case recording
    case thinking
    case speaking
    case error

    /// Short label for the menu.
    public var displayLabel: String {
        switch self {
        case .idle: return "Idle"
        case .recording: return "Listening…"
        case .thinking: return "Thinking…"
        case .speaking: return "Speaking…"
        case .error: return "Error"
        }
    }
}

// MARK: - Voice Assistant Model

/// The app's state, shared by the menu, the windows and the notch overlay.
/// Settings persist in `UserDefaults`. Use from the main thread.
public class VoiceAssistantModel: ObservableObject {
    /// `UserDefaults` keys.
    enum Key {
        static let hotkey = "hotkey"
        static let pauseDetection = "pauseDetection"
        static let listeningMode = "listeningMode.v2"
        static let detectEndOfTurn = "detectEndOfTurn"
        static let mainPrompt = "mainSystemPrompt"
        static let emotionPrompt = "emotionSystemPrompt"
    }

    private let defaults: UserDefaults
    private var cancellables = Set<AnyCancellable>()

    /// Runner and model choices (the Models window).
    public let modelSetup: ModelSetup

    @Published public var hotkey: String {
        didSet { defaults.set(hotkey, forKey: Key.hotkey) }
    }
    @Published public var pauseDetection: String {
        didSet { defaults.set(pauseDetection, forKey: Key.pauseDetection) }
    }
    @Published public var listeningMode: ListeningMode {
        didSet { defaults.set(listeningMode.rawValue, forKey: Key.listeningMode) }
    }
    /// "Detect when to respond" as the user set it. It only takes effect
    /// when an emotion model is selected (see `isDetectionActive`).
    @Published public var detectEndOfTurn: Bool {
        didSet { defaults.set(detectEndOfTurn, forKey: Key.detectEndOfTurn) }
    }
    /// System instruction for the Brain (editable in Settings).
    @Published public var mainSystemPrompt: String {
        didSet { defaults.set(mainSystemPrompt, forKey: Key.mainPrompt) }
    }
    /// System instruction for the emotion model (editable in Settings).
    @Published public var emotionSystemPrompt: String {
        didSet { defaults.set(emotionSystemPrompt, forKey: Key.emotionPrompt) }
    }

    /// The conversation (created on first use, so tests never touch audio).
    public private(set) lazy var conversation: ConversationEngine = makeConversation()

    /// What Beluga is doing now.
    @Published public var pipelineStatus: PipelineStatus = .idle
    /// The most recent error, shown in the menu.
    @Published public var lastErrorMessage: String?
    /// The current reaction emoji (not spoken).
    @Published public var currentStatusEmoji: String?
    /// True while a conversation runs.
    @Published public private(set) var isConversationActive = false
    /// True while the microphone is live for a turn.
    @Published public private(set) var isListening = false
    /// What the notch overlay shows.
    @Published public var overlay = OverlayState.hidden

    private var phase: ConversationEngine.Phase = .idle

    public init(defaults: UserDefaults = .standard, modelSetup: ModelSetup? = nil) {
        self.defaults = defaults
        self.modelSetup = modelSetup ?? ModelSetup(defaults: defaults)
        hotkey = defaults.string(forKey: Key.hotkey) ?? "Command+Shift+V"
        pauseDetection = defaults.string(forKey: Key.pauseDetection) ?? "medium"
        listeningMode = defaults.string(forKey: Key.listeningMode).flatMap(ListeningMode.init(rawValue:)) ?? .toggle
        detectEndOfTurn = defaults.object(forKey: Key.detectEndOfTurn) as? Bool ?? true
        mainSystemPrompt = defaults.string(forKey: Key.mainPrompt) ?? SystemPrompts.main
        emotionSystemPrompt = defaults.string(forKey: Key.emotionPrompt) ?? SystemPrompts.emotion

        // Re-publish Models window changes, so menus that read readiness update.
        self.modelSetup.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    // MARK: - Derived state

    /// Detection works only with an emotion model selected.
    public var isDetectionActive: Bool {
        detectEndOfTurn && modelSetup.emotionSelected
    }

    /// True when a conversation can start (runner and Brain installed).
    public var isReady: Bool { modelSetup.isReady }

    /// Title of the main menu button for the current state.
    public var primaryActionTitle: String {
        if !isConversationActive && !isReady { return "Set up models to start" }
        switch phase {
        case .idle: return "Start Listening"
        case .starting, .listening: return "Done Talking"
        case .thinking, .speaking: return "Interrupt"
        }
    }

    /// Status line for the menu.
    public var statusText: String {
        if pipelineStatus != .idle { return pipelineStatus.displayLabel }
        return isReady ? "Ready" : "Models need setting up"
    }

    // MARK: - Hotkey and menu

    /// The hotkey went down (or the menu button was pressed).
    public func hotkeyPressed() {
        lastErrorMessage = nil
        switch phase {
        case .idle:
            startConversation()
        case .starting, .listening:
            if listeningMode == .toggle {
                conversation.finishTurn()
            }
        case .thinking, .speaking:
            conversation.interrupt()
        }
    }

    /// The hotkey came up. In push to talk this sends the turn.
    public func hotkeyReleased() {
        guard listeningMode == .pushToTalk else { return }
        conversation.finishTurn()
    }

    /// The menu's main button. The menu cannot be held down, so it always
    /// behaves like toggle.
    public func performPrimaryAction() {
        switch phase {
        case .idle:
            startConversation()
        case .starting, .listening:
            conversation.finishTurn()
        case .thinking, .speaking:
            conversation.interrupt()
        }
    }

    /// Stops the conversation completely.
    public func endConversation() {
        guard isConversationActive else { return }
        conversation.stop()
    }

    private func startConversation() {
        isConversationActive = true
        Task { await conversation.start() }
    }

    // MARK: - Conversation wiring

    private func makeConversation() -> ConversationEngine {
        let engine = ConversationEngine(
            configProvider: { [weak self] in
                guard let self else {
                    return ConversationConfig(mode: .toggle, detectEndOfTurn: false, mainPrompt: SystemPrompts.main,
                                              emotionPrompt: SystemPrompts.emotion, timings: .forSensitivity("medium"))
                }
                return ConversationConfig(
                    mode: self.listeningMode,
                    detectEndOfTurn: self.isDetectionActive,
                    mainPrompt: self.mainSystemPrompt,
                    emotionPrompt: self.emotionSystemPrompt,
                    timings: .forSensitivity(self.pauseDetection)
                )
            },
            stackProvider: { [weak self] in
                guard let self else { throw RunnerError.noBrainModel }
                return try await self.modelSetup.makeStack()
            }
        )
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

    private func conversationPhaseChanged(_ newPhase: ConversationEngine.Phase) {
        phase = newPhase
        switch newPhase {
        case .idle:
            isConversationActive = false
            pipelineStatus = .idle
            isListening = false
            currentStatusEmoji = nil
            if overlay.motion != .error {
                overlay.isVisible = false
            }
        case .starting, .listening:
            isConversationActive = true
            pipelineStatus = .recording
            isListening = newPhase == .listening
        case .thinking:
            pipelineStatus = .thinking
            isListening = false
        case .speaking:
            pipelineStatus = .speaking
            isListening = false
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
        lastErrorMessage = error.localizedDescription
        showEmoji(OverlayEmoji.error, motion: .error)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.overlay.motion == .error else { return }
            self.overlay.isVisible = false
        }
    }

    // MARK: - Settings

    /// Restore the default Brain system instruction.
    public func resetMainSystemPrompt() {
        mainSystemPrompt = SystemPrompts.main
    }

    /// Restore the default emotion-model system instruction.
    public func resetEmotionSystemPrompt() {
        emotionSystemPrompt = SystemPrompts.emotion
    }
}
