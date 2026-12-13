import Foundation

// MARK: - Conversation Configuration

/// Settings the conversation reads at the start of each turn.
public struct ConversationConfig {
    /// Main model setting ("Automatic" or an Ollama model name).
    public var mainModelID: String
    /// Emotion model setting ("Automatic", "Off" or an Ollama model name).
    public var emotionModelID: String
    public var mainPrompt: String
    public var emotionPrompt: String
    public var timings: PauseTimings

    public init(mainModelID: String, emotionModelID: String, mainPrompt: String, emotionPrompt: String, timings: PauseTimings) {
        self.mainModelID = mainModelID
        self.emotionModelID = emotionModelID
        self.mainPrompt = mainPrompt
        self.emotionPrompt = emotionPrompt
        self.timings = timings
    }
}

// MARK: - Conversation Engine

/// Runs the live conversation (spec §3): live STT and pause detection, the
/// emotion model on each short pause, the main model at the end of a turn
/// (streamed and spoken sentence by sentence), and barge-in.
///
/// Use from the main queue. All callbacks fire on the main queue.
public final class ConversationEngine {
    public enum Phase: Equatable {
        case idle
        case listening
        case thinking
        case speaking
    }

    /// The phase changed.
    public var onPhaseChange: ((Phase) -> Void)?
    /// A new emoji to show, with how it should move.
    public var onEmoji: ((String, OverlayMotion) -> Void)?
    /// Something went wrong; the conversation has stopped.
    public var onError: ((Error) -> Void)?

    /// Called at the start of each turn to read current settings.
    public var configProvider: () -> ConversationConfig

    public private(set) var phase: Phase = .idle {
        didSet {
            if phase != oldValue { onPhaseChange?(phase) }
        }
    }

    /// Transcript of the current turn so far.
    public private(set) var transcript = ""

    /// A turn with no speech for this long ends the conversation.
    public var idleTimeout: TimeInterval = 10
    /// Level needed to interrupt Beluga while it thinks or speaks.
    public var bargeInThreshold: Float = 0.05
    /// How long the user must speak over Beluga to interrupt it.
    public var bargeInDuration: TimeInterval = 0.3

    private let ollama: OllamaClient
    private let transcriber = LiveTranscriber()
    private let speaker = SentenceSpeaker()
    private let detector = PauseDetector()

    private var config: ConversationConfig
    private var mainModel: String?
    private var emotionModel: String?
    private var lastUser: String?
    private var lastAssistant: String?

    private var turnStartTime: TimeInterval = 0
    private var loudSince: TimeInterval?
    /// Increases whenever a pending emotion or answer result must be ignored.
    private var generation = 0
    private var emotionTask: Task<Void, Never>?
    private var answerTask: Task<Void, Never>?

    public init(ollama: OllamaClient = OllamaClient(), configProvider: @escaping () -> ConversationConfig) {
        self.ollama = ollama
        self.configProvider = configProvider
        self.config = configProvider()
        transcriber.onPartial = { [weak self] text in
            self?.handlePartial(text)
        }
        transcriber.onLevel = { [weak self] level in
            self?.handleLevel(level)
        }
    }

    // MARK: - Control

    /// Asks for permissions, finds the models, starts the microphone and the
    /// first turn.
    public func start() async {
        guard phase == .idle else { return }
        do {
            try await LiveTranscriber.requestPermissions()

            let current = configProvider()
            let installed = try await ollama.listModelInfos()
            let names = installed.map(\.name)

            let resolvedMain: String?
            if current.mainModelID == EngineFactory.automaticEngineID {
                resolvedMain = EngineFactory.resolveAutomaticMainModel(from: installed)
            } else {
                resolvedMain = OllamaClient.ollamaModelName(for: current.mainModelID)
            }
            guard let resolvedMain else {
                throw VoiceEngineError.noModelsInstalled
            }

            await MainActor.run {
                self.mainModel = resolvedMain
                self.emotionModel = EmotionModel.resolve(setting: current.emotionModelID, installed: names)
                self.lastUser = nil
                self.lastAssistant = nil
            }
            try await MainActor.run {
                try self.transcriber.start()
                self.beginTurn()
            }
        } catch {
            await MainActor.run {
                self.fail(error)
            }
        }
    }

    /// Ends the current turn now (the "Done Talking" button).
    public func finishTurn() {
        guard phase == .listening else { return }
        if transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            stop()
        } else {
            endTurn()
        }
    }

    /// Stops everything and hides the overlay.
    public func stop() {
        generation += 1
        emotionTask?.cancel()
        answerTask?.cancel()
        emotionTask = nil
        answerTask = nil
        speaker.stopNow()
        transcriber.stop()
        transcript = ""
        phase = .idle
    }

    // MARK: - Turns

    private func beginTurn() {
        generation += 1
        config = configProvider()
        detector.timings = config.timings
        detector.reset()
        transcript = ""
        loudSince = nil
        turnStartTime = ProcessInfo.processInfo.systemUptime
        transcriber.beginRecognition()
        phase = .listening
        onEmoji?(OverlayEmoji.listening, .listening)
    }

    private func endTurn() {
        guard phase == .listening else { return }
        generation += 1
        emotionTask?.cancel()
        emotionTask = nil

        let question = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        transcriber.endRecognition()
        guard !question.isEmpty, let mainModel else {
            beginTurn()
            return
        }

        phase = .thinking
        onEmoji?(OverlayEmoji.thinking, .thinking)

        var messages: [[String: String]] = []
        if let lastUser, let lastAssistant {
            messages.append(["role": "user", "content": lastUser])
            messages.append(["role": "assistant", "content": lastAssistant])
        }
        messages.append(["role": "user", "content": question])

        let turnGeneration = generation
        let system = config.mainPrompt
        let stream = ollama.streamChat(model: mainModel, messages: messages, system: system, keepAlive: "30m")

        answerTask = Task { [weak self] in
            guard let self else { return }
            var splitter = SentenceSplitter()
            var answer = ""
            do {
                for try await piece in stream {
                    if Task.isCancelled { return }
                    answer += piece
                    let sentences = splitter.append(piece)
                    if !sentences.isEmpty {
                        await MainActor.run {
                            self.speak(sentences, generation: turnGeneration)
                        }
                    }
                }
                if let rest = splitter.flush() {
                    await MainActor.run {
                        self.speak([rest], generation: turnGeneration)
                    }
                }
                await self.speaker.waitUntilDone()
                if Task.isCancelled { return }
                let finalAnswer = answer
                await MainActor.run {
                    guard self.generation == turnGeneration else { return }
                    self.lastUser = question
                    self.lastAssistant = finalAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.beginTurn()
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    guard self.generation == turnGeneration else { return }
                    self.fail(error)
                }
            }
        }
    }

    private func speak(_ sentences: [String], generation turnGeneration: Int) {
        guard generation == turnGeneration else { return }
        if phase != .speaking {
            phase = .speaking
            onEmoji?(OverlayEmoji.speaking, .speaking)
        }
        sentences.forEach { speaker.enqueue($0) }
    }

    /// The user spoke over Beluga: stop speaking and start a new turn.
    private func bargeIn() {
        generation += 1
        answerTask?.cancel()
        answerTask = nil
        speaker.stopNow()
        beginTurn()
    }

    // MARK: - Emotion model

    private func runEmotionModel() {
        guard let emotionModel else { return }
        let snapshot = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !snapshot.isEmpty else { return }

        emotionTask?.cancel()
        let turnGeneration = generation
        let message = EmotionModel.makeUserMessage(transcript: snapshot, lastUser: lastUser, lastAssistant: lastAssistant)
        let system = config.emotionPrompt
        let client = ollama

        emotionTask = Task { [weak self] in
            let content: String
            do {
                content = try await client.chat(
                    model: emotionModel,
                    messages: [["role": "user", "content": message]],
                    system: system,
                    format: EmotionModel.schema,
                    options: ["temperature": 0, "num_predict": 32],
                    keepAlive: "30m"
                )
            } catch {
                // The emotion model is optional: a failure only means no
                // reaction this time. The long silence still ends the turn.
                return
            }
            if Task.isCancelled { return }
            let result = EmotionModel.parse(content)
            await MainActor.run { [weak self] in
                guard let self, self.generation == turnGeneration, self.phase == .listening else { return }
                self.onEmoji?(result.emoji, .reaction)
                if result.turn == .respond {
                    self.endTurn()
                }
            }
        }
    }

    // MARK: - Audio input

    private func handlePartial(_ text: String) {
        guard phase == .listening else { return }
        transcript = text
    }

    private func handleLevel(_ level: Float) {
        let now = ProcessInfo.processInfo.systemUptime
        switch phase {
        case .idle:
            return
        case .listening:
            if let event = detector.process(level: level, at: now) {
                switch event {
                case .speechStarted:
                    // The user is still going: drop any pending reaction.
                    generation += 1
                    emotionTask?.cancel()
                    emotionTask = nil
                case .shortPause:
                    runEmotionModel()
                case .longSilence:
                    endTurn()
                }
            } else if !detector.heardSpeech && now - turnStartTime > idleTimeout {
                stop()
            }
        case .thinking, .speaking:
            if level >= bargeInThreshold {
                if let loudSince {
                    if now - loudSince >= bargeInDuration {
                        bargeIn()
                    }
                } else {
                    loudSince = now
                }
            } else {
                loudSince = nil
            }
        }
    }

    private func fail(_ error: Error) {
        stop()
        onError?(error)
    }
}
