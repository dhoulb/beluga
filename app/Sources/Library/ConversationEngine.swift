import Foundation
import os

/// Timings for each turn, so the reply delay can be measured on a real Mac:
/// log stream --predicate 'subsystem == "ai.beluga.app" AND category == "latency"'
let latencyLog = Logger(subsystem: "ai.beluga.app", category: "latency")

// MARK: - Listening mode

/// How the hotkey (and the menu button) controls listening.
public enum ListeningMode: String, CaseIterable, Identifiable {
    /// Press to start listening, press again to send.
    case toggle
    /// Hold to listen, release to send.
    case pushToTalk

    public var id: String { rawValue }
}

// MARK: - Conversation Configuration

/// Settings the conversation reads at the start of each turn.
public struct ConversationConfig {
    public var mode: ListeningMode
    /// "Respond automatically": on each short pause the emotion model reacts
    /// and can end the turn when it hears a question or request. Off: the
    /// emotion model is not used at all.
    public var detectEndOfTurn: Bool
    public var mainPrompt: String
    public var emotionPrompt: String
    public var timings: PauseTimings
    /// "Keep listening": after an answer, listen for the next question.
    public var keepListening: Bool
    /// The conversation began with the wake word (set by the engine).
    public var startedByWakeWord = false
    /// The wake word, skipped at the start of a turn by the turn rules.
    public var wakeWord = WakeWord.defaultWord

    /// With the wake word and "Respond after pauses" Off, this much silence
    /// ends a turn, so a wake word conversation always ends turns by itself:
    /// 2 s alone, 4 s as a backup to the emotion model.
    public static let wakeWordSilence: TimeInterval = 2
    public static let wakeWordBackupSilence: TimeInterval = 4

    public init(mode: ListeningMode, detectEndOfTurn: Bool, mainPrompt: String, emotionPrompt: String,
                timings: PauseTimings, keepListening: Bool = true, wakeWord: String = WakeWord.defaultWord) {
        self.mode = mode
        self.detectEndOfTurn = detectEndOfTurn
        self.mainPrompt = mainPrompt
        self.emotionPrompt = emotionPrompt
        self.timings = timings
        self.keepListening = keepListening
        self.wakeWord = wakeWord
    }

    /// The pause timings in use: a wake word conversation with "Respond
    /// after pauses" Off and no emotion model ends turns after
    /// `wakeWordSilence`.
    public var effectiveTimings: PauseTimings {
        if startedByWakeWord, timings.longSilence == nil {
            return PauseTimings(shortPause: timings.shortPause,
                                longSilence: detectEndOfTurn ? Self.wakeWordBackupSilence : Self.wakeWordSilence)
        }
        return timings
    }

    /// True when something other than the hotkey can end a turn: the
    /// emotion model or a long pause.
    public var endsTurnsAutomatically: Bool {
        detectEndOfTurn || effectiveTimings.longSilence != nil
    }

    /// True if Beluga listens again after an answer ("Keep listening"), in
    /// Toggle or after the wake word. Push to talk stops after each answer;
    /// so does "Stop listening".
    public var continuesAfterAnswer: Bool {
        keepListening && (mode == .toggle || startedByWakeWord)
    }
}

// MARK: - Conversation Engine

/// Runs a conversation: live speech to text and pause detection, the
/// emotion model on each short pause (when detection is on), the Brain at
/// the end of a turn (streamed and spoken sentence by sentence), and
/// barge-in.
///
/// Use from the main queue. All callbacks fire on the main queue.
public final class ConversationEngine {
    public enum Phase: Equatable {
        case idle
        case starting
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
    /// The final words of a turn, before the Brain answers (for History).
    public var onHeard: ((String) -> Void)?
    /// The Brain's full answer to the last heard turn (for History).
    public var onAnswer: ((String) -> Void)?

    /// Called at the start of each turn to read current settings.
    public var configProvider: () -> ConversationConfig
    /// Resolves the runner and models when a conversation starts.
    public var stackProvider: () async throws -> ModelStack

    public private(set) var phase: Phase = .idle {
        didSet {
            if phase != oldValue { onPhaseChange?(phase) }
        }
    }

    /// Transcript of the current turn so far.
    public private(set) var transcript = ""

    /// With detection on, a turn with no speech for this long ends the conversation.
    public var idleTimeout: TimeInterval = 10
    /// Level needed to interrupt Beluga while it thinks or speaks.
    public var bargeInThreshold: Float = 0.05
    /// How long the user must speak over Beluga to interrupt it.
    public var bargeInDuration: TimeInterval = 0.3

    private let transcriber = LiveTranscriber()
    private let detector = PauseDetector()
    private var speaker: AnswerSpeaker = SentenceSpeaker()

    private var config: ConversationConfig
    /// When the last short pause and the last turn end happened (latency log).
    private var pauseAt: Date?
    /// With a listening model: `transcript` holds all the words so far
    /// (transcribed on the last pause, nothing said since).
    private var transcriptIsCurrent = false
    /// True between a short pause and the next speech.
    private var isPaused = false
    private var pauseTranscribeTask: Task<Void, Never>?
    /// A Brain answer started on the last short pause (see `startDraft`).
    private var draft: AnswerDraft?
    private var turnEndedAt: Date?
    private var stack: ModelStack?
    private var lastUser: String?
    private var lastAssistant: String?
    /// Set when the user ended the turn before the microphone was ready.
    private var pendingFinish = false
    /// The user chose "Stop listening": no more turns after this answer.
    private var stopAfterAnswer = false
    /// This conversation began with the wake word.
    private var startedByWakeWord = false
    /// True for turns after the first: they stop after `idleTimeout` with no speech.
    private var isFollowUp = false
    /// When words were last heard. Turns of room noise with no words do not
    /// count, so a noisy room cannot keep Beluga listening forever.
    private var lastWordsAt = Date()
    /// Gives the wake word audio for the first turn, right before the
    /// microphone starts (see `WakeWordListener.takeAudio`).
    private var takeWakeAudio: (() -> (samples: [Float], sampleRate: Double))?

    private var turnStartTime: TimeInterval = 0
    private var loudSince: TimeInterval?
    /// Increases whenever a pending emotion or answer result must be ignored.
    private var generation = 0
    private var emotionTask: Task<Void, Never>?
    private var answerTask: Task<Void, Never>?

    public init(configProvider: @escaping () -> ConversationConfig, stackProvider: @escaping () async throws -> ModelStack) {
        self.configProvider = configProvider
        self.stackProvider = stackProvider
        self.config = configProvider()
        transcriber.onPartial = { [weak self] text in
            self?.handlePartial(text)
        }
        transcriber.onLevel = { [weak self] level in
            self?.handleLevel(level)
        }
        transcriber.onRecognitionError = { [weak self] error in
            latencyLog.error("Speech recognition failed: \(error.localizedDescription, privacy: .public)")
            self?.recognitionError = error
        }
    }

    /// What Beluga heard in the current or last turn, for the error window.
    public private(set) var heardText = ""
    /// Speech recognition's error in the current turn, if any.
    private var recognitionError: Error?

    // MARK: - Control

    /// Asks for permissions, resolves the models, starts the microphone and
    /// the first turn.
    /// `wakeAudio`: the conversation began with the wake word; returns its
    /// audio (and stops the wake word listener) just before the microphone
    /// starts.
    public func start(wakeAudio: (() -> (samples: [Float], sampleRate: Double))? = nil) async {
        let shouldStart = await MainActor.run { () -> Bool in
            guard self.phase == .idle else { return false }
            self.pendingFinish = false
            self.stopAfterAnswer = false
            self.isFollowUp = false
            self.startedByWakeWord = wakeAudio != nil
            self.lastWordsAt = Date()
            self.takeWakeAudio = wakeAudio
            self.phase = .starting
            self.onEmoji?(OverlayEmoji.listening, .listening)
            return true
        }
        guard shouldStart else { return }
        do {
            let stack = try await stackProvider()
            // Speech recognition permission only when Apple's recogniser is used.
            try await LiveTranscriber.requestPermissions(speech: stack.listening == .mac)
            // Load the models while the user talks (cheap when already loaded).
            let prompts = await MainActor.run { () -> (String, String) in let config = self.configProvider(); return (config.mainPrompt, config.emotionPrompt) }
            Task.detached(priority: .userInitiated) {
                await stack.warmUp(mainPrompt: prompts.0, emotionPrompt: prompts.1)
            }
            try await MainActor.run {
                guard self.phase == .starting else { return }
                self.stack = stack
                self.speaker = makeSpeaker(for: stack.voice, speed: stack.speed)
                self.lastUser = nil
                self.lastAssistant = nil
                self.transcriber.usesSpeechRecognizer = stack.listening == .mac
                // Start the microphone, then take the wake word audio (which
                // stops the wake word listener) and record on from there, so
                // no words fall in between.
                try self.transcriber.start()
                let wakeAudio = self.takeWakeAudio?()
                self.takeWakeAudio = nil
                self.beginTurn(preRoll: wakeAudio)
            }
        } catch {
            await MainActor.run {
                guard self.phase == .starting else { return }
                _ = self.takeWakeAudio?()
                self.takeWakeAudio = nil
                self.fail(error)
            }
        }
    }

    /// The user ended the turn (toggle off, push-to-talk release, "Stop
    /// listening"). Skips the emotion model and sends the transcript to the
    /// Brain. `stopAfterAnswer`: no more turns after this answer.
    public func finishTurn(stopAfterAnswer: Bool = false) {
        if stopAfterAnswer { self.stopAfterAnswer = true }
        switch phase {
        case .starting:
            pendingFinish = true
        case .listening:
            endTurn()
        case .idle, .thinking, .speaking:
            return
        }
    }

    /// The user wants to talk while Beluga thinks or speaks: stop the
    /// answer and listen.
    public func interrupt() {
        guard phase == .thinking || phase == .speaking else { return }
        bargeIn()
    }

    /// Stops everything and hides the overlay.
    public func stop() {
        generation += 1
        emotionTask?.cancel()
        answerTask?.cancel()
        emotionTask = nil
        answerTask = nil
        dropDraft()
        speaker.stopNow()
        transcriber.stop()
        transcript = ""
        pendingFinish = false
        phase = .idle
    }

    // MARK: - Turns

    private func beginTurn(preRoll: (samples: [Float], sampleRate: Double)? = nil) {
        generation += 1
        config = configProvider()
        config.startedByWakeWord = startedByWakeWord
        detector.timings = config.effectiveTimings
        detector.reset()
        dropDraft()
        recognitionError = nil
        isPaused = false
        transcriptIsCurrent = false
        pauseTranscribeTask?.cancel()
        transcript = ""
        loudSince = nil
        turnStartTime = ProcessInfo.processInfo.systemUptime
        if let preRoll, !preRoll.samples.isEmpty {
            // The wake word burst is speech already heard: if the user has
            // finished, the short pause comes 0.4 s from now.
            _ = detector.process(level: 1, at: turnStartTime)
        }
        transcriber.beginRecognition()
        if let listening = stack?.listening, listening != .mac {
            transcriber.beginTurnRecording(preRoll: preRoll)
        }
        phase = .listening
        onEmoji?(OverlayEmoji.listening, .listening)
        if pendingFinish {
            // The hotkey was released before the microphone was ready.
            pendingFinish = false
            endTurn()
        }
    }

    /// Ends the turn and sends it to the Brain. `byUser`: the hotkey or the
    /// menu ended it, so the conversation stops after this answer.
    private func endTurn(byUser: Bool = true) {
        guard phase == .listening, let stack else { return }
        let keepGoing = config.continuesAfterAnswer && !stopAfterAnswer
        let endedAt = Date()
        turnEndedAt = endedAt
        if byUser {
            latencyLog.log("Turn ended by the user")
        } else if let pauseAt {
            latencyLog.log("Turn ended automatically, \(endedAt.timeIntervalSince(pauseAt), format: .fixed(precision: 2)) s after the pause")
        }
        generation += 1
        emotionTask?.cancel()
        emotionTask = nil

        let liveText = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        // Use the answer started on the pause if it was for these same words.
        var early: AnswerDraft?
        let wordsAreFinal = stack.listening == .mac || transcriptIsCurrent
        pauseTranscribeTask?.cancel()
        if let draft, wordsAreFinal, AnswerDraft.sameWords(draft.question, liveText) {
            early = draft
            self.draft = nil
            latencyLog.log("Using the answer started on the pause")
        } else {
            dropDraft()
        }
        transcriber.endRecognition()
        let recording = transcriber.endTurnRecording()
        guard !liveText.isEmpty || recording != nil else {
            latencyLog.log("Turn ended with nothing heard")
            if let recognitionError {
                fail(recognitionError)
            } else if byUser {
                sayNothingHeard()
            } else {
                finishedTurnWithoutQuestion(keepGoing: keepGoing)
            }
            return
        }

        phase = .thinking
        onEmoji?(OverlayEmoji.thinking, .thinking)

        let turnGeneration = generation
        let system = config.mainPrompt
        let history = (lastUser, lastAssistant)

        answerTask = Task { [weak self] in
            guard let self else { return }
            // A listening model gives a better transcript of the saved turn.
            // If it fails, the live transcript is used.
            var question = liveText
            if let recording, wordsAreFinal, !liveText.isEmpty, stack.listening != .mac {
                // Transcribed on the pause and nothing said since: reuse it.
                try? FileManager.default.removeItem(at: recording)
            } else if let recording {
                var better: String?
                switch stack.listening {
                case .mac:
                    break
                case .runner(let model):
                    better = try? await stack.client.transcribe(fileURL: recording, model: model)
                case .builtIn(let model):
                    better = try? await WhisperCpp.transcribe(recording, with: model)
                }
                if let better, !better.isEmpty {
                    question = better
                }
                try? FileManager.default.removeItem(at: recording)
            }
            if Task.isCancelled { return }
            latencyLog.log("Question ready after \(Date().timeIntervalSince(endedAt), format: .fixed(precision: 2)) s")
            let finalQuestion = question
            if !finalQuestion.isEmpty { await MainActor.run { self.lastWordsAt = Date() } }
            await MainActor.run { self.heardText = finalQuestion }
            guard !finalQuestion.isEmpty else {
                await MainActor.run {
                    guard self.generation == turnGeneration else { return }
                    self.finishedTurnWithoutQuestion(keepGoing: keepGoing)
                }
                return
            }

            await MainActor.run {
                guard self.generation == turnGeneration else { return }
                self.onHeard?(finalQuestion)
            }

            let messages = Self.brainMessages(question: finalQuestion, lastUser: history.0, lastAssistant: history.1)
            let pieces = early?.stream ?? stack.client.streamChat(model: stack.brain, messages: messages, system: system)

            var splitter = SentenceSplitter()
            var answer = ""
            do {
                for try await piece in pieces {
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
                let fullAnswer = answer
                await MainActor.run { self.onAnswer?(fullAnswer) }
                let currentSpeaker = await MainActor.run { self.speaker }
                await currentSpeaker.waitUntilDone()
                if Task.isCancelled { return }
                let finalAnswer = answer
                await MainActor.run {
                    guard self.generation == turnGeneration else { return }
                    self.lastUser = finalQuestion
                    self.lastAssistant = finalAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
                    if keepGoing && !self.stopAfterAnswer {
                        self.isFollowUp = true
                        self.beginTurn()
                    } else {
                        self.stop()
                    }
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

    /// The turn ended with nothing said: listen again in a hands-free
    /// conversation, else stop.
    private func finishedTurnWithoutQuestion(keepGoing: Bool) {
        if keepGoing, Date().timeIntervalSince(lastWordsAt) < idleTimeout {
            isFollowUp = true
            beginTurn()
        } else {
            stop()
        }
    }

    // MARK: - Early answer

    /// The Brain's messages: the last exchange, then the question.
    static func brainMessages(question: String, lastUser: String?, lastAssistant: String?) -> [[String: String]] {
        var messages: [[String: String]] = []
        if let lastUser, let lastAssistant {
            messages.append(["role": "user", "content": lastUser])
            messages.append(["role": "assistant", "content": lastAssistant])
        }
        messages.append(["role": "user", "content": question])
        return messages
    }

    /// On a short pause, starts the Brain on the words so far while the
    /// emotion model decides whether the turn is over. If it is, the answer
    /// is already on its way (about 0.25 s sooner); if not, it is dropped.
    /// Only with Mac speech, whose live transcript is the final question.
    private func startDraft() {
        dropDraft()
        guard config.detectEndOfTurn, let stack, stack.emotion != nil,
              stack.listening == .mac || transcriptIsCurrent else { return }
        let question = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        let messages = Self.brainMessages(question: question, lastUser: lastUser, lastAssistant: lastAssistant)
        draft = AnswerDraft(
            question: question,
            source: stack.client.streamChat(model: stack.brain, messages: messages, system: config.mainPrompt)
        )
    }

    /// With a listening model (no live transcript): on a short pause,
    /// transcribe the turn so far, then ask the emotion model and start the
    /// Brain. Parakeet takes about 0.3–0.45 s for a 2–20 s turn.
    private func transcribeOnPause() {
        guard let stack, let audio = transcriber.turnAudioSoFar() else { return }
        let turnGeneration = generation
        pauseTranscribeTask?.cancel()
        pauseTranscribeTask = Task { [weak self] in
            let started = Date()
            let text = await Self.transcribe(audio, with: stack)
            try? FileManager.default.removeItem(at: audio)
            if Task.isCancelled { return }
            await MainActor.run {
                guard let self, self.generation == turnGeneration, self.phase == .listening,
                      let text, !text.isEmpty else { return }
                latencyLog.log("Pause transcribed in \(Date().timeIntervalSince(started), format: .fixed(precision: 2)) s")
                self.transcript = text
                self.heardText = text
                self.transcriptIsCurrent = true
                if self.config.detectEndOfTurn {
                    self.runEmotionModel()
                    self.startDraft()
                }
            }
        }
    }

    /// Transcribes a turn with the selected listening model. nil on failure.
    static func transcribe(_ audio: URL, with stack: ModelStack) async -> String? {
        let text: String?
        switch stack.listening {
        case .mac:
            return nil
        case .runner(let model):
            text = try? await stack.client.transcribe(fileURL: audio, model: model)
        case .builtIn(let model):
            text = try? await WhisperCpp.transcribe(audio, with: model)
        }
        return text?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func dropDraft() {
        draft?.cancel()
        draft = nil
    }

    /// The user ended the turn but no words were heard: say so instead of
    /// stopping silently, then stop.
    private func sayNothingHeard() {
        let turnGeneration = generation
        phase = .speaking
        onEmoji?(OverlayEmoji.speaking, .speaking)
        let currentSpeaker = speaker
        currentSpeaker.enqueue("I didn't catch that.")
        answerTask = Task { [weak self] in
            await currentSpeaker.waitUntilDone()
            await MainActor.run {
                guard let self, self.generation == turnGeneration else { return }
                self.stop()
            }
        }
    }

    private func speak(_ sentences: [String], generation turnGeneration: Int) {
        guard generation == turnGeneration else { return }
        if phase != .speaking {
            if let turnEndedAt {
                latencyLog.log("First words to the voice after \(Date().timeIntervalSince(turnEndedAt), format: .fixed(precision: 2)) s")
            }
            phase = .speaking
            onEmoji?(OverlayEmoji.speaking, .speaking)
        }
        sentences.forEach { speaker.enqueue($0) }
    }

    /// The user talked over Beluga: stop speaking and start a new turn.
    private func bargeIn() {
        generation += 1
        answerTask?.cancel()
        answerTask = nil
        speaker.stopNow()
        beginTurn()
    }

    // MARK: - Emotion model

    private func runEmotionModel() {
        guard config.detectEndOfTurn, let stack, let emotionModel = stack.emotion else { return }
        let snapshot = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !snapshot.isEmpty else { return }

        emotionTask?.cancel()
        let turnGeneration = generation
        let message = EmotionModel.makeUserMessage(transcript: snapshot, lastUser: lastUser, lastAssistant: lastAssistant)
        let system = config.emotionPrompt
        let names = ["beluga", config.wakeWord]
        let client = stack.client

        emotionTask = Task { [weak self] in
            let asked = Date()
            let content: String
            do {
                content = try await client.chat(
                    model: emotionModel,
                    messages: [["role": "user", "content": message]],
                    system: system,
                    jsonSchema: EmotionModel.schema,
                    temperature: 0,
                    maxTokens: 32
                )
            } catch {
                // A failure only means no reaction this time. The long
                // silence still ends the turn.
                if Task.isCancelled { return }
                latencyLog.error("Emotion model failed: \(error.localizedDescription, privacy: .public)")
                return
            }
            if Task.isCancelled { return }
            let parsed = EmotionModel.parse(content)
            let result = EmotionResult(turn: EmotionModel.decideTurn(transcript: snapshot, model: parsed.turn, names: names), emoji: parsed.emoji)
            latencyLog.log("Emotion model: \(String(describing: result.turn), privacy: .public) \(result.emoji, privacy: .public) in \(Date().timeIntervalSince(asked), format: .fixed(precision: 2)) s for \"\(snapshot, privacy: .public)\"")
            await MainActor.run { [weak self] in
                guard let self, self.generation == turnGeneration, self.phase == .listening else { return }
                self.onEmoji?(result.emoji, .reaction)
                if result.turn == .respond {
                    self.endTurn(byUser: false)
                } else {
                    self.dropDraft()
                }
            }
        }
    }

    // MARK: - Audio input

    private func handlePartial(_ text: String) {
        guard phase == .listening else { return }
        let changed = text != transcript
        transcript = text
        heardText = text
        // Apple's live text often arrives just after the pause was detected
        // ("…on the" at the pause, "…on the outside" a moment later). Ask
        // again with the new words, or the pause is judged on stale text.
        if changed, isPaused, stack?.listening == .mac, config.detectEndOfTurn {
            runEmotionModel()
            startDraft()
        }
    }

    private func handleLevel(_ level: Float) {
        let now = ProcessInfo.processInfo.systemUptime
        switch phase {
        case .idle, .starting:
            return
        case .listening:
            let event = detector.process(level: level, at: now)
            // A follow-up or wake word turn with no speech ends the conversation.
            let mayTimeOut = config.endsTurnsAutomatically || isFollowUp || startedByWakeWord
            if mayTimeOut, !detector.heardSpeech, now - turnStartTime > idleTimeout {
                stop()
                return
            }
            // With nothing automatic only the hotkey or the menu ends the turn.
            guard config.endsTurnsAutomatically else { return }
            if let event {
                switch event {
                case .speechStarted:
                    isPaused = false
                    dropDraft()
                    transcriptIsCurrent = false
                    pauseTranscribeTask?.cancel()
                    // The user is still going: drop any pending reaction.
                    generation += 1
                    emotionTask?.cancel()
                    emotionTask = nil
                case .shortPause:
                    pauseAt = Date()
                    isPaused = true
                    if stack?.listening == .mac {
                        runEmotionModel()
                        startDraft()
                    } else {
                        transcribeOnPause()
                    }
                case .longSilence:
                    endTurn(byUser: false)
                }
            }
        case .thinking, .speaking:
            // Talking over Beluga only interrupts a hands-free conversation.
            // In other cases the hotkey interrupts. Without echo cancellation
            // the microphone hears Beluga's own voice, so only the hotkey can.
            guard config.continuesAfterAnswer, transcriber.voiceProcessing else { return }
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

// MARK: - Answer draft

/// A Brain answer that started early. Its pieces are kept until the turn
/// ends and reads `stream`; `cancel()` stops the request.
final class AnswerDraft {
    let question: String
    let stream: AsyncThrowingStream<String, Error>
    private let task: Task<Void, Never>

    init(question: String, source: AsyncThrowingStream<String, Error>) {
        self.question = question
        var relay: AsyncThrowingStream<String, Error>.Continuation?
        stream = AsyncThrowingStream { relay = $0 }
        let output = relay!
        task = Task {
            do {
                for try await piece in source {
                    if Task.isCancelled { break }
                    output.yield(piece)
                }
                output.finish()
            } catch {
                output.finish(throwing: error)
            }
        }
    }

    func cancel() {
        task.cancel()
    }

    /// True if two transcripts have the same words, ignoring case and
    /// punctuation (live recognition often adds a final "?").
    static func sameWords(_ first: String, _ second: String) -> Bool {
        func words(_ text: String) -> [String] {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        return words(first) == words(second)
    }
}
