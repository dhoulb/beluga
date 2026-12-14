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
        static let wakeWordEnabled = "wakeWord.enabled"
        static let wakeWord = "wakeWord.word"
        static let keepListening = "keepListening"
        static let memoryMinutes = "memoryMinutes"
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
    /// "Remember conversation": minutes the Brain keeps the conversation
    /// after listening stops (2 by default, up to 60).
    @Published public var memoryMinutes: Int {
        didSet { defaults.set(memoryMinutes, forKey: Key.memoryMinutes) }
    }
    @Published public var listeningMode: ListeningMode {
        didSet { defaults.set(listeningMode.rawValue, forKey: Key.listeningMode) }
    }
    /// "Detect when to respond" as the user set it. It only takes effect
    /// when an emotion model is selected (see `isDetectionActive`).
    @Published public var detectEndOfTurn: Bool {
        didSet { defaults.set(detectEndOfTurn, forKey: Key.detectEndOfTurn) }
    }
    /// "Listen for wake word" (off by default: the microphone stays on).
    @Published public var wakeWordEnabled: Bool {
        didSet {
            defaults.set(wakeWordEnabled, forKey: Key.wakeWordEnabled)
            updateWakeListening()
        }
    }
    /// The wake word, "Beluga" by default.
    @Published public var wakeWord: String {
        didSet {
            defaults.set(wakeWord, forKey: Key.wakeWord)
            wakeListener?.wakeWord = effectiveWakeWord
        }
    }
    /// "Keep listening": after an answer, listen for the next question (on
    /// by default). Off: Beluga stops after every answer.
    @Published public var keepListening: Bool {
        didSet { defaults.set(keepListening, forKey: Key.keepListening) }
    }
    /// Why the wake word cannot be heard right now, shown in Settings.
    @Published public private(set) var wakeWordProblem: String?
    /// The app sets this once it has launched; tests leave it false, so they
    /// never start the microphone.
    public var allowsWakeListening = false
    private var wakeListener: WakeWordListener?

    /// System instruction for the Brain (editable in Settings).
    @Published public var mainSystemPrompt: String {
        didSet { save(mainSystemPrompt, default: SystemPrompts.main, key: Key.mainPrompt) }
    }
    /// System instruction for the emotion model (editable in Settings).
    @Published public var emotionSystemPrompt: String {
        didSet { save(emotionSystemPrompt, default: SystemPrompts.emotion, key: Key.emotionPrompt) }
    }

    /// Plays the demos in the Learn tab.
    public let demo = DemoPlayer()
    /// The Learn tab's "Try it here" text box.
    public let playground = Playground()

    /// Plays one demo, or all of them with nil. Uses the user's own models
    /// and voice. Not while a conversation runs.
    public func playDemo(_ item: DemoItem?) {
        guard !isConversationActive, !demo.isPlaying else { return }
        demo.engine = conversation
        demo.timers = timers
        demo.playground = playground
        demo.onPlayingChange = { [weak self] _ in self?.updateWakeListening() }
        demo.play(item)
    }

    /// When a timer rings, the Brain says a line that fits why it was set
    /// (Dave, 2026-12-14). The app calls this at launch; tests do not.
    public func announceTimersWhenTheyRing() {
        timers.onRing = { [weak self] item in
            guard let self, !self.demo.isPlaying else { return }
            let engine = self.conversation
            Task { await engine.announceTimer(item) }
        }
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

    /// Timers, alarms and reminders. Saved locally; they ring whether or not
    /// Beluga is listening.
    public let timers: TimerStore

    public init(defaults: UserDefaults = .standard, modelSetup: ModelSetup? = nil, history: HistoryStore? = nil,
                timers: TimerStore? = nil) {
        self.defaults = defaults
        self.history = history ?? HistoryStore()
        self.timers = timers ?? TimerStore()
        self.modelSetup = modelSetup ?? ModelSetup(defaults: defaults)
        if let code = defaults.object(forKey: Key.hotkeyCode) as? Int,
           let modifiers = defaults.object(forKey: Key.hotkeyModifiers) as? Int {
            hotkey = HotKeyShortcut(keyCode: UInt32(code), modifiers: UInt32(modifiers))
        } else {
            hotkey = .standard
        }
        respondAfterPauses = defaults.integer(forKey: Key.respondAfterPauses)
        let minutes = defaults.integer(forKey: Key.memoryMinutes)
        memoryMinutes = ConversationMemory.memoryChoices.contains(minutes) ? minutes : 2
        listeningMode = defaults.string(forKey: Key.listeningMode).flatMap(ListeningMode.init(rawValue:)) ?? .toggle
        detectEndOfTurn = defaults.object(forKey: Key.detectEndOfTurn) as? Bool ?? true
        mainSystemPrompt = SystemPrompts.current(saved: defaults.string(forKey: Key.mainPrompt),
                                                 default: SystemPrompts.main, past: SystemPrompts.pastMains)
        emotionSystemPrompt = SystemPrompts.current(saved: defaults.string(forKey: Key.emotionPrompt),
                                                    default: SystemPrompts.emotion, past: [])
        wakeWordEnabled = defaults.object(forKey: Key.wakeWordEnabled) as? Bool ?? false
        wakeWord = defaults.string(forKey: Key.wakeWord) ?? WakeWord.defaultWord
        keepListening = defaults.object(forKey: Key.keepListening) as? Bool ?? true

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

    // MARK: - Wake word

    /// The wake word in use: the typed one, or "Beluga" when it is empty.
    public var effectiveWakeWord: String {
        let word = wakeWord.trimmingCharacters(in: .whitespacesAndNewlines)
        return word.isEmpty ? WakeWord.defaultWord : word
    }

    /// The model that listens for the wake word (see `WakeWord.model`).
    public var wakeWordModel: BuiltInModel? {
        let installed = Set(BuiltInModels.all.filter { $0.isInstalled() }.map(\.id))
        return WakeWord.model(selectedID: modelSetup.selection(for: .listening), installedIDs: installed,
                              whisperCppInstalled: WhisperCpp.isInstalled)
    }

    /// Starts or stops listening for the wake word: on while the setting is
    /// on and no conversation runs.
    public func updateWakeListening() {
        guard allowsWakeListening else { return }
        guard wakeWordEnabled || wakeTestMode, !isConversationActive, phase == .idle, !demo.isPlaying else {
            wakeListener?.stop()
            if !wakeWordEnabled { wakeWordProblem = nil }
            return
        }
        guard let model = wakeWordModel else {
            wakeListener?.stop()
            wakeWordProblem = "Needs Parakeet or Whisper. Download one in Models."
            return
        }
        wakeWordProblem = nil
        if wakeListener?.model.id != model.id {
            wakeListener?.stop()
            let listener = WakeWordListener(wakeWord: effectiveWakeWord, model: model)
            listener.onWake = { [weak self] in self?.wakeWordHeard() }
            wakeListener = listener
        }
        guard let listener = wakeListener, !listener.isRunning else { return }
        Task { @MainActor in
            do {
                try await listener.start()
            } catch {
                self.wakeWordProblem = error.localizedDescription
            }
        }
    }

    private func wakeWordHeard() {
        guard phase == .idle, let listener = wakeListener else { return }
        guard isReady else {
            listener.stop()
            needsSetupHandler?()
            return
        }
        lastErrorMessage = nil
        isConversationActive = true
        Task { await conversation.start(wakeAudio: { listener.takeAudio() }) }
    }

    /// `--wake-test`: listens for the wake word without changing the setting.
    public var wakeTestMode = false

    /// Opens the Models window when Beluga cannot talk yet. Set by the app.
    public var needsSetupHandler: (() -> Void)?

    // MARK: - Warm up

    /// Loads the selected models in the background so the first answer is
    /// quick. Called at launch; a conversation also warms up when it starts.
    public func warmUpModels() {
        guard isReady else { return }
        let setup = modelSetup
        let main = SystemPrompts.brain(mainSystemPrompt)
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
        // A demo plays: the hotkey stops it.
        if demo.isPlaying {
            demo.stop()
            return
        }
        // A ringing timer: the hotkey only stops it.
        if timers.isRinging {
            timers.dismissRinging()
            return
        }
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
            conversation.finishTurn(stopAfterAnswer: true)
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
        // One microphone user at a time: the conversation takes over.
        wakeListener?.stop()
        isConversationActive = true
        Task { await conversation.start() }
    }

    // MARK: - Conversation wiring

    private func makeConversation() -> ConversationEngine {
        let engine = ConversationEngine(
            configProvider: { [weak self] in
                guard let self else {
                    return ConversationConfig(mode: .toggle, detectEndOfTurn: false, mainPrompt: SystemPrompts.brain(SystemPrompts.main),
                                              emotionPrompt: SystemPrompts.emotion, timings: .afterPause(seconds: 0))
                }
                return ConversationConfig(
                    mode: self.listeningMode,
                    detectEndOfTurn: self.isDetectionActive,
                    mainPrompt: SystemPrompts.brain(self.mainSystemPrompt),
                    emotionPrompt: self.emotionSystemPrompt,
                    timings: .afterPause(seconds: self.respondAfterPauses),
                    keepListening: self.keepListening,
                    wakeWord: self.effectiveWakeWord,
                    memoryMinutes: self.memoryMinutes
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
        engine.onTrace = { [weak self] step, listening in
            self?.history.logStep(step, turnOpen: !listening)
        }
        engine.onAttachment = { [weak self] isFile, title, content in
            if isFile {
                self?.history.attach(kind: .file, title: title, path: content)
            } else {
                self?.history.attach(kind: .text, title: title, text: content)
            }
        }
        engine.onAnswer = { [weak self] answer in
            self?.history.setAnswer(answer)
        }
        engine.timers = timers
        // The Learn tab's "Try it here" box is a target like any other app.
        let clipboard = SystemClipboard()
        engine.tools = ToolRunner(clipboard: clipboard,
                                  keyboard: PlaygroundKeyboard(base: SystemKeyboard(clipboard: clipboard), playground: playground))
        engine.context = PlaygroundContextReader(base: SystemContextReader(), playground: playground)
        FrontApp.belugaIsTarget = { [weak self] in self?.playground.isFocused ?? false }
        engine.historyProvider = { [weak self] in
            self?.history.entries ?? []
        }
        engine.lastAnswerProvider = { [weak self] in
            self?.history.lastSpokenAnswer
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
            updateWakeListening()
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
    /// Saves an instruction only when the user changed it, so a new default
    /// in a later build reaches everyone who never edited it.
    private func save(_ prompt: String, default value: String, key: String) {
        if prompt == value {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(prompt, forKey: key)
        }
    }

    public func resetMainSystemPrompt() {
        mainSystemPrompt = SystemPrompts.main
    }

    /// Restore the default emotion-model system instruction.
    public func resetEmotionSystemPrompt() {
        emotionSystemPrompt = SystemPrompts.emotion
    }
}
