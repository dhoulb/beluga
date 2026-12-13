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
        static let hotkeyCode = "hotkey.keyCode"
        static let hotkeyModifiers = "hotkey.modifiers"
        static let respondAfterPauses = "respondAfterPauses"
        static let listeningMode = "listeningMode.v2"
        static let detectEndOfTurn = "detectEndOfTurn"
        static let mainPrompt = "mainSystemPrompt"
        static let emotionPrompt = "emotionSystemPrompt"
    }

    private let defaults: UserDefaults
    private var cancellables = Set<AnyCancellable>()

    /// Runner and model choices (the Models window).
    public let modelSetup: ModelSetup

    /// The global hotkey. Change it with `setHotkey(_:)`.
    @Published public private(set) var hotkey: HotKeyShortcut
    /// Why the last hotkey change failed, shown in Settings.
    @Published public var hotkeyError: String?
    /// Registers a hotkey system-wide; false if it cannot (already taken).
    /// Set by the app; nil in tests (every shortcut is accepted).
    public var hotkeyRegistrar: ((HotKeyShortcut) -> Bool)?
    /// Pauses the global hotkey while Settings records a new one.
    public var onRecordingHotkey: ((Bool) -> Void)?
    /// "Respond after pauses" in seconds, 0 for Off (the default).
    @Published public var respondAfterPauses: Int {
        didSet { defaults.set(respondAfterPauses, forKey: Key.respondAfterPauses) }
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
    /// Shows an error window: the message and what Beluga heard (may be
    /// empty). Set by the app.
    public var errorPresenter: ((String, String) -> Void)?
    /// The current reaction emoji (not spoken).
    @Published public var currentStatusEmoji: String?
    /// True while a conversation runs.
    @Published public private(set) var isConversationActive = false
    /// True while the microphone is live for a turn.
    @Published public private(set) var isListening = false
    /// What the notch overlay shows.
    @Published public var overlay = OverlayState.hidden

    private var phase: ConversationEngine.Phase = .idle

    /// Past turns for the History window. Local only.
    public let history: HistoryStore

    public init(defaults: UserDefaults = .standard, modelSetup: ModelSetup? = nil, history: HistoryStore? = nil) {
        self.defaults = defaults
        self.history = history ?? HistoryStore()
        self.modelSetup = modelSetup ?? ModelSetup(defaults: defaults)
        if let code = defaults.object(forKey: Key.hotkeyCode) as? Int,
           let modifiers = defaults.object(forKey: Key.hotkeyModifiers) as? Int {
            hotkey = HotKeyShortcut(keyCode: UInt32(code), modifiers: UInt32(modifiers))
        } else {
            hotkey = .standard
        }
        respondAfterPauses = defaults.integer(forKey: Key.respondAfterPauses)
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

    /// The menu's first item: "Start listening" or "Stop listening".
    public var listenMenuTitle: String {
        isConversationActive ? "Stop listening" : "Start listening"
    }

    /// True when "Start listening" should open the Models window instead.
    public var needsSetup: Bool {
        !isConversationActive && !isReady
    }

    // MARK: - Warm up

    /// Loads the selected models in the background so the first answer is
    /// quick. Called at launch; a conversation also warms up when it starts.
    public func warmUpModels() {
        guard isReady else { return }
        let setup = modelSetup
        let main = mainSystemPrompt
        let emotion = emotionSystemPrompt
        Task.detached(priority: .utility) {
            guard let stack = try? await setup.makeStack() else { return }
            await stack.warmUp(mainPrompt: main, emotionPrompt: emotion)
        }
    }

    // MARK: - Hotkey and menu

    /// Changes the hotkey. Returns false (and sets `hotkeyError`) when the
    /// shortcut has no ⌘, ⌥ or ⌃, or another app already uses it.
    @discardableResult
    public func setHotkey(_ shortcut: HotKeyShortcut) -> Bool {
        guard shortcut.isValid else {
            hotkeyError = "Use ⌘, ⌥ or ⌃ with a key."
            return false
        }
        if let hotkeyRegistrar, !hotkeyRegistrar(shortcut) {
            hotkeyError = "\(shortcut.displayString) is already in use. Try another."
            return false
        }
        hotkeyError = nil
        hotkey = shortcut
        defaults.set(Int(shortcut.keyCode), forKey: Key.hotkeyCode)
        defaults.set(Int(shortcut.modifiers), forKey: Key.hotkeyModifiers)
        return true
    }

    /// Puts the hotkey back to ⇧⌘V.
    public func resetHotkey() {
        setHotkey(.standard)
    }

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

    /// "Start listening" / "Stop listening" in the menu. Start works in both
    /// modes. Stop while listening sends the turn to the Brain (Beluga
    /// answers, then stops); stop while thinking or speaking ends everything.
    public func listenMenuSelected() {
        lastErrorMessage = nil
        switch phase {
        case .idle:
            startConversation()
        case .starting, .listening:
            conversation.finishTurn()
        case .thinking, .speaking:
            conversation.stop()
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
                                              emotionPrompt: SystemPrompts.emotion, timings: .afterPause(seconds: 0))
                }
                return ConversationConfig(
                    mode: self.listeningMode,
                    detectEndOfTurn: self.isDetectionActive,
                    mainPrompt: self.mainSystemPrompt,
                    emotionPrompt: self.emotionSystemPrompt,
                    timings: .afterPause(seconds: self.respondAfterPauses)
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
        engine.onHeard = { [weak self] heard in
            _ = self?.history.addTurn(heard: heard)
        }
        engine.onAnswer = { [weak self] answer in
            self?.history.setAnswer(answer)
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
        history.setError(error.localizedDescription, heard: conversation.heardText)
        errorPresenter?(error.localizedDescription, conversation.heardText)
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
