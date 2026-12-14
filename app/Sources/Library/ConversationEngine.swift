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
    /// This turn answers a question Beluga asked (set by the engine): it
    /// listens hands-free and ends by itself, like a wake word turn.
    public var answeringQuestion = false
    /// The wake word, skipped at the start of a turn by the turn rules.
    public var wakeWord = WakeWord.defaultWord
    /// "Remember conversation": minutes the history is kept after listening stops.
    public var memoryMinutes = 2

    /// With the wake word and "Respond after pauses" Off, this much silence
    /// ends a turn, so a wake word conversation always ends turns by itself:
    /// 2 s alone, 4 s as a backup to the emotion model.
    public static let wakeWordSilence: TimeInterval = 2
    public static let wakeWordBackupSilence: TimeInterval = 4

    public init(mode: ListeningMode, detectEndOfTurn: Bool, mainPrompt: String, emotionPrompt: String,
                timings: PauseTimings, keepListening: Bool = true, wakeWord: String = WakeWord.defaultWord,
                memoryMinutes: Int = 2) {
        self.mode = mode
        self.detectEndOfTurn = detectEndOfTurn
        self.mainPrompt = mainPrompt
        self.emotionPrompt = emotionPrompt
        self.timings = timings
        self.keepListening = keepListening
        self.wakeWord = wakeWord
        self.memoryMinutes = memoryMinutes
    }

    /// The pause timings in use: a wake word conversation with "Respond
    /// after pauses" Off and no emotion model ends turns after
    /// `wakeWordSilence`.
    public var effectiveTimings: PauseTimings {
        if startedByWakeWord || answeringQuestion, timings.longSilence == nil {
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
    /// A demo turn's answer (demo turns stay out of History).
    public var onScriptedAnswer: ((String) -> Void)?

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
    /// Earlier exchanges the Brain sees (see `ConversationMemory`).
    private var memory = ConversationMemory()
    private var lastUser: String? { memory.exchanges.last?.user }
    private var lastAssistant: String? { memory.exchanges.last?.assistant }
    /// Set when the user ended the turn before the microphone was ready.
    private var pendingFinish = false
    /// The user chose "Stop listening": no more turns after this answer.
    private var stopAfterAnswer = false
    /// This conversation began with the wake word.
    private var startedByWakeWord = false
    /// True for turns after the first: they stop after `idleTimeout` with no speech.
    private var isFollowUp = false
    /// The next turn answers a question Beluga asked.
    private var isAnsweringQuestion = false
    /// A demo turn runs (see `runScripted`): no microphone, no History
    /// entry, and no listening after the answer.
    private var isScripted = false
    /// When words were last heard. Turns of room noise with no words do not
    /// count, so a noisy room cannot keep Beluga listening forever.
    private var lastWordsAt = Date()
    /// When Beluga's spoken answer finished, for the echo check.
    private var answerEndedAt: Date?
    /// When speech first started in this turn.
    private var firstSpeechAt: Date?
    /// Gives the wake word audio for the first turn, right before the
    /// microphone starts (see `WakeWordListener.takeAudio`).
    private var takeWakeAudio: (() -> (samples: [Float], sampleRate: Double))?

    private var turnStartTime: TimeInterval = 0
    private var loudSince: TimeInterval?
    /// Increases whenever a pending emotion or answer result must be ignored.
    private var generation = 0
    private var emotionTask: Task<Void, Never>?
    private var answerTask: Task<Void, Never>?

    /// The current turn is a note (dictation mode), with its start command.
    private var dictation: (kind: NoteKind, command: String)?
    /// The app in front when the turn started: typing and keys go only there.
    private var frontApp: FrontApp?
    /// Runs tools: clipboard, typing, keys. Only code acts.
    public var tools: ToolRunner = .system()
    /// A step of the turn for the live log in History ("Emotion: 🔥
    /// respond, 0.41 s"). Called on the main queue.
    /// `listening`: the turn's words are not final yet.
    public var onTrace: ((_ step: String, _ listening: Bool) -> Void)?
    /// A file or long text this turn used, for History: (file?, title, text or path).
    public var onAttachment: ((_ isFile: Bool, _ title: String, _ content: String) -> Void)?
    /// Finds what "this" means (selection, box, Finder, terminal, browser).
    public var context: ContextReader = SystemContextReader()
    /// What Beluga did in the last minutes, for "a bit more" (main queue).
    public var actions = ActionLog()
    /// Beluga's last answer from History, for "copy your last answer".
    public var lastAnswerProvider: (() -> String?)?
    /// Timers, alarms and reminders (owned by the model, so they outlive a conversation).
    public var timers: TimerStore?
    /// Past turns, newest first, for history search.
    public var historyProvider: (() -> [HistoryEntry])?
    /// Long text held by code; the Brain sees only cards (see `BlobStore`).
    private var blobs = BlobStore()
    /// The most lookups (find, read) in one answer.
    static let maxLookups = 3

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
            self.isAnsweringQuestion = false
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
                // Within "Remember conversation" (2 minutes by default) of the
                // last conversation, carry on from it.
                self.memory.forgetIfStale(keepFor: TimeInterval(self.configProvider().memoryMinutes * 60))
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
        if phase != .idle { memory.stoppedListening() }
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

    // MARK: - Demo turns

    /// Runs one turn from a demo, with no microphone. With a Parakeet or
    /// Whisper listening model and `audio` (the line spoken by the demo
    /// voice), the words come from transcribing that audio, so listening is
    /// shown for real; otherwise `text` is used. Then the turn runs as usual:
    /// turn plan, tools, Brain, voice. Returns what Beluga heard.
    @discardableResult
    public func runScripted(_ text: String, audio: URL? = nil) async throws -> String {
        let ready = await MainActor.run { self.phase == .idle }
        guard ready else { return text }
        let stack = try await stackProvider()
        var heard = text
        if let audio, case .builtIn(let model) = stack.listening {
            await MainActor.run {
                self.phase = .listening
                self.onEmoji?(OverlayEmoji.listening, .listening)
            }
            if let words = try? await WhisperCpp.transcribe(audio, with: model),
               !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                heard = words.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let question = heard
        let setup = await MainActor.run { () -> (Int, String, [ConversationMemory.Exchange], TurnPlan) in
            self.stack = stack
            self.speaker = makeSpeaker(for: stack.voice, speed: stack.speed)
            self.config = self.configProvider()
            self.isScripted = true
            self.stopAfterAnswer = true
            self.dictation = nil
            self.frontApp = FrontApp.current() ?? self.frontApp
            self.generation += 1
            self.turnEndedAt = Date()
            self.heardText = question
            self.phase = .thinking
            self.onEmoji?(OverlayEmoji.thinking, .thinking)
            let plan = TurnPlan.decide(final: question, dictation: nil,
                                       lastAnswer: self.lastAssistant, names: ["beluga", self.config.wakeWord],
                                       ringing: self.timers?.isRinging ?? false,
                                       answering: Self.asksUser(self.lastAssistant ?? ""))
            return (self.generation, self.config.mainPrompt, self.memory.exchanges, plan)
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.respond(to: question, plan: setup.3, early: nil, stack: stack, system: setup.1,
                               history: setup.2, turnGeneration: setup.0, keepGoing: false)
        }
        await MainActor.run { self.answerTask = task }
        await task.value
        await MainActor.run {
            self.isScripted = false
            if self.phase != .idle { self.stop() }
        }
        return question
    }

    /// Speaks a fixed line in Beluga's voice (a demo announcement).
    /// The turn that set a timer and up to two before it (memory only holds
    /// the last few minutes), for the Brain's line when it rings.
    static func timerContext(question: String, history: [ConversationMemory.Exchange]) -> String {
        var lines = history.suffix(2).flatMap { ["User: \($0.user)", "Beluga: \($0.assistant)"] }
        lines.append("User: \(question)")
        return lines.joined(separator: "\n")
    }

    /// The question for the Brain when a timer rings.
    static func ringQuestion(_ item: TimerItem) -> String {
        let set = item.context.map { "It was set in this conversation:\n\($0)\n" } ?? ""
        return "(Beluga's \(item.kind.rawValue) \"\(item.label)\" just went off. \(set)Say one short spoken line that fits, like what to do now. No JSON line.)"
    }

    /// A timer rang: the Brain says one short line that fits the turn that
    /// set it ("Pasta's done, drain it now."), over the ringing sound. Only
    /// when no conversation runs; the ringing goes on until stopped. If the
    /// line asks something, Beluga does not listen (yet): the user answers
    /// with the hotkey or the wake word.
    public func announceTimer(_ item: TimerItem) async {
        let ready = await MainActor.run { self.phase == .idle }
        guard ready, let stack = try? await stackProvider() else { return }
        let system = await MainActor.run { self.configProvider().mainPrompt }
        let reply = try? await stack.client.chat(model: stack.brain,
                                                 messages: [["role": "user", "content": Self.ringQuestion(item)]],
                                                 system: system)
        var parser = BrainStreamParser()
        _ = parser.append(reply ?? "")
        _ = parser.finish()
        let line = parser.spokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        try? await say(line)
    }

    public func say(_ text: String) async throws {
        let ready = await MainActor.run { self.phase == .idle }
        guard ready else { return }
        let stack = try await stackProvider()
        var splitter = SentenceSplitter()
        var sentences = splitter.append(text + " ")
        if let rest = splitter.flush() { sentences.append(rest) }
        let speaker = await MainActor.run { () -> AnswerSpeaker in
            self.stack = stack
            self.speaker = makeSpeaker(for: stack.voice, speed: stack.speed)
            self.generation += 1
            self.phase = .speaking
            self.onEmoji?(OverlayEmoji.speaking, .speaking)
            sentences.forEach { self.speaker.enqueue($0) }
            return self.speaker
        }
        await speaker.waitUntilDone()
        await MainActor.run { if self.phase == .speaking { self.stop() } }
    }

    /// Shows an emoji in the notch (a demo reaction or "listening").
    public func show(_ emoji: String, motion: OverlayMotion) {
        onEmoji?(emoji, motion)
    }

    // MARK: - Turns

    private func beginTurn(preRoll: (samples: [Float], sampleRate: Double)? = nil) {
        generation += 1
        config = configProvider()
        config.startedByWakeWord = startedByWakeWord
        config.answeringQuestion = isAnsweringQuestion
        detector.timings = config.effectiveTimings
        detector.reset()
        dropDraft()
        dictation = nil
        frontApp = FrontApp.current() ?? frontApp
        recognitionError = nil
        isPaused = false
        transcriptIsCurrent = false
        pauseTranscribeTask?.cancel()
        transcript = ""
        firstSpeechAt = nil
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
            trace("⏹ Turn ended by you (hotkey or Stop)")
        } else if let pauseAt {
            trace("⏹ Turn ended automatically, \(Self.seconds(since: pauseAt)) after the pause")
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
            trace("🤷 Nothing heard")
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
        let history = memory.exchanges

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
            // Beluga's own voice heard back right after an answer ("Yeah.").
            let echo = await MainActor.run { () -> Bool in
                let gap = self.answerEndedAt.flatMap { ended in self.firstSpeechAt.map { $0.timeIntervalSince(ended) } }
                return Self.isLikelyEcho(question, speechAfterAnswer: gap, answeringQuestion: self.config.answeringQuestion)
            }
            if echo {
                latencyLog.log("Ignored a likely echo of Beluga's voice")
                trace("🔁 Ignored \"\(question)\": probably Beluga's own voice")
            }
            let heardIn = Self.seconds(since: endedAt)
            let finalQuestion = echo ? "" : question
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
                self.onTrace?("📝 Heard in \(heardIn): \"\(finalQuestion)\"", false)
            }

            let names = await MainActor.run { ["beluga", self.config.wakeWord] }
            let plan = await MainActor.run {
                TurnPlan.decide(final: finalQuestion, dictation: self.dictation,
                                lastAnswer: self.lastAnswerProvider?() ?? self.lastAssistant, names: names,
                                ringing: self.timers?.isRinging ?? false,
                                answering: Self.asksUser(self.lastAssistant ?? ""))
            }
            await self.respond(to: finalQuestion, plan: plan, early: early, stack: stack, system: system,
                               history: history, turnGeneration: turnGeneration, keepGoing: keepGoing)
        }
    }

    /// True if Beluga's spoken answer ends with a question to the user, so
    /// Beluga listens for the answer. The Brain only asks when it needs
    /// something (its prompt forbids follow-up offers), so a final "?" is
    /// the signal: no tool line or extra tokens needed.
    /// True if a turn is probably Beluga's own voice heard back: one short
    /// filler word ("Yeah.", "OK.") that started within `echoWindow` of the
    /// answer ending, when Beluga did not ask a question.
    static func isLikelyEcho(_ text: String, speechAfterAnswer: TimeInterval?, answeringQuestion: Bool) -> Bool {
        guard !answeringQuestion, let gap = speechAfterAnswer, gap < echoWindow else { return false }
        let words = spokenWords(text)
        return words.count == 1 && echoWords.contains(words[0])
    }

    static let echoWindow: TimeInterval = 1.5
    static let echoWords: Set<String> = ["yeah", "yes", "yep", "ok", "okay", "mm", "mhm", "hmm", "uh", "um", "right", "so", "oh"]

    /// Adds a step to the live log. Safe from any queue.
    func trace(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            // Demo turns stay out of History, and so do their steps.
            guard let self, !self.isScripted else { return }
            self.onTrace?(text, self.phase == .listening)
        }
    }

    static func seconds(since date: Date) -> String {
        String(format: "%.2f s", Date().timeIntervalSince(date))
    }

    static func asksUser(_ spoken: String) -> Bool {
        spoken.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'”’)"))).hasSuffix("?")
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

    // MARK: - History pre-warm

    /// After a trim the runner has not seen the new start of the history, so
    /// the next turn would read all of it (about 1 ms a token). Reading it
    /// now, while Beluga speaks and the user thinks, makes the next turn
    /// cached again. Also learns this Mac's speed from the timing.
    private func prewarmHistory() {
        guard let stack, !memory.exchanges.isEmpty else { return }
        // A placeholder question after the history: a history that ends on
        // Beluga's answer is laid out differently at the end, which left
        // about 40 tokens to read again (122 ms against 55 ms, measured).
        let messages = Self.brainMessages(question: "ok", history: memory.exchanges)
        let system = config.mainPrompt
        latencyLog.log("History trimmed to \(self.memory.tokenCount) tokens; pre-warming")
        Task.detached(priority: .utility) {
            if let timing = try? await stack.client.warm(model: stack.brain, messages: messages, system: system) {
                PromptSpeed.shared.record(timing)
            }
        }
    }

    // MARK: - Early answer

    /// The Brain's messages: the earlier exchanges, then the question.
    static func brainMessages(question: String, history: [ConversationMemory.Exchange]) -> [[String: String]] {
        var messages: [[String: String]] = []
        for exchange in history {
            messages.append(["role": "user", "content": exchange.user])
            messages.append(["role": "assistant", "content": exchange.assistant])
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
        guard !question.isEmpty, dictation == nil else { return }
        // A pause after "and", "so" or "the" never ends the turn, so its
        // answer would always be thrown away.
        if let last = spokenWords(question).last, EmotionModel.hangingWords.contains(last) { return }
        // Code runs this command itself, so a Brain answer would be thrown away.
        if CommandMatcher.match(question) != .none { return }
        let messages = Self.brainMessages(question: question, history: memory.exchanges)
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
                self.trace("⏸ Pause, heard so far in \(Self.seconds(since: started)): \"\(text)\"")
                self.transcript = text
                self.heardText = text
                self.transcriptIsCurrent = true
                if self.handleCommands() { return }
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
                trace("💬 First words to the voice \(Self.seconds(since: turnEndedAt)) after the turn ended")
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
            let overridden = result.turn != parsed.turn ? " (model said \(parsed.turn.rawValue), turn rules changed it)" : ""
            self?.trace("\(result.emoji) Emotion model: \(result.turn.rawValue) in \(Self.seconds(since: asked))\(overridden)")
            latencyLog.log("Emotion model: \(String(describing: result.turn), privacy: .public) \(result.emoji, privacy: .public) in \(Date().timeIntervalSince(asked), format: .fixed(precision: 2)) s for \(snapshot.count) characters")
            await MainActor.run { [weak self] in
                guard let self, self.generation == turnGeneration, self.phase == .listening else { return }
                self.onEmoji?(result.emoji, .reaction)
                if result.turn == .respond, self.dictation == nil {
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
        if changed, isPaused, stack?.listening == .mac, !handleCommands(), config.detectEndOfTurn {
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
                    if firstSpeechAt == nil { firstSpeechAt = Date() }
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
                        if !handleCommands() {
                            runEmotionModel()
                            startDraft()
                        }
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

// MARK: - Tools

extension ConversationEngine {
    /// On a pause, before the emotion model: plain rules for tool commands
    /// and dictation. Returns true if they decided, so the emotion model and
    /// the draft are skipped.
    fileprivate func handleCommands() -> Bool {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if dictation != nil {
            // A note: only an end phrase or a pause ends it.
            stopModelsForNote()
            if CommandMatcher.dictationEnd(in: text) != nil {
                latencyLog.log("Note ended by its end phrase")
                trace("✍️ Dictation ended by its end phrase")
                endTurn(byUser: false)
            } else {
                setNoteSilence(for: text)
            }
            return true
        }
        switch CommandMatcher.match(text, names: ["beluga", config.wakeWord]) {
        case .startDictation(let kind, let command):
            latencyLog.log("Note started")
            trace("✍️ Dictation started")
            dictation = (kind, command)
            stopModelsForNote()
            onEmoji?(OverlayEmoji.dictating, .listening)
            let note = CommandStripper.note(from: text, start: command, end: CommandMatcher.dictationEnd(in: text))
            if !note.isEmpty, CommandMatcher.dictationEnd(in: text) != nil {
                endTurn(byUser: false)
            } else {
                setNoteSilence(for: note.isEmpty ? "" : text)
            }
            return true
        case .stop(let command) where CommandMatcher.aloneStops.contains(command):
            // "Turn off…" may go on ("…the lights"): the turn ends as normal,
            // and the plan at the end checks the whole turn again.
            return false
        case .copyBack, .stop, .keys:
            // Code knows what to do: end the turn now, no model needed.
            latencyLog.log("Turn ended by a command")
            trace("⏹ Turn ended by a command in your words")
            endTurn(byUser: false)
            return true
        case .none:
            return false
        }
    }

    /// During a note, the emotion model and the Brain draft are not used:
    /// "How's the wife?" is part of the note, not a question for Beluga.
    private func stopModelsForNote() {
        generation += 1
        emotionTask?.cancel()
        emotionTask = nil
        dropDraft()
    }

    /// A note ends after a pause of its own, whatever "Respond after
    /// pauses" says: short when the words look finished, longer when not.
    private func setNoteSilence(for text: String) {
        let seconds = Self.noteLooksFinished(text) ? Self.noteSilenceFinished : Self.noteSilence
        detector.timings = PauseTimings(shortPause: config.effectiveTimings.shortPause, longSilence: seconds)
    }

    /// Silence that ends a note that looks finished ("…Have a great day.").
    static let noteSilenceFinished: TimeInterval = 2
    /// Silence that ends a note mid-sentence.
    static let noteSilence: TimeInterval = 4

    /// True if a note looks finished: it ends a sentence and not on a
    /// hanging word.
    static func noteLooksFinished(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last, ".!?".contains(last) else { return false }
        guard let word = spokenWords(trimmed).last else { return false }
        return !EmotionModel.hangingWords.contains(word)
    }

    // MARK: End of turn

    /// The end of a turn: code runs the commands it recognised, then the
    /// Brain speaks (a short line about what code did, or a normal answer
    /// that may start with a tool line).
    fileprivate func respond(to question: String, plan: TurnPlan, early: AnswerDraft?, stack: ModelStack, system: String,
                             history: [ConversationMemory.Exchange], turnGeneration: Int, keepGoing: Bool) async {
        var brainQuestion = question
        var historyNote: String?
        var draft = early
        let tools = self.tools
        let app = await MainActor.run { self.frontApp }

        // Code reads the words (`plan`), but only the Brain decides to act
        // (Dave, 2026-12-14: code fast paths guess wrong). Code's reading goes
        // to the Brain as a hint with the facts it found; the Brain writes the
        // tool line and the text, code checks it and acts. Only the hotkey
        // acts with no model.
        var expected: Set<ToolCall.Tool> = []
        var fallbackText = ""
        var sends = false
        var thisContext: ThisContext?
        var againEntry: ActionLog.Entry?
        switch plan {
        case .answer(let hint):
            // The tools are in the cached system prompt: nothing is added here,
            // except what "this" means, or a card for long clipboard text the
            // user talks about.
            _ = hint
            if let found = await findThis(in: question, app: app) {
                draft = nil
                thisContext = found.context
                brainQuestion = question + "\n" + found.hint
                if found.context.isEditable, ThisContext.asksToEdit(question) { expected = [.type] }
            } else if let entry = await followUpEntry(for: question) {
                // "A bit more formal": change the last thing Beluga did.
                draft = nil
                againEntry = entry
                expected = [entry.kind == .copied ? .copy : .type]
                brainQuestion = question + "\n" + ActionLog.hint(entry)
            } else if let card = await clipboardCard(for: question) {
                draft = nil
                brainQuestion = question + "\n(Text card: " + card + ")"
            }
        case .timer(let command):
            draft = nil
            expected = [.timer]
            brainQuestion = question + "\n" + (await timerHint(command))
        case .dismissTimers:
            draft = nil
            expected = [.timer]
            brainQuestion = question + "\n" + ToolPrompts.hint("a timer is ringing now. To stop it, use {\"t\":\"timer\",\"x\":\"dismiss\"} and say only \"Stopped.\".")
        case .recall(let query):
            // Read only: code searches, the Brain answers from the hits.
            draft = nil
            await MainActor.run { self.onEmoji?(OverlayEmoji.lookup, .thinking) }
            var find = ToolCall(tool: .find)
            find.query = query
            let found = await lookup(find)
            brainQuestion = question + "\n\n" + found
        case .note(let kind, let text):
            draft = nil
            // "Take a note" writes into the focused text field if there is one.
            let writes = kind == .write || kind == .send || (kind == .note && tools.keyboard.focusTakesText())
            sends = writes && (kind == .send || CommandMatcher.endsWithSend(question))
            expected = [writes ? .type : .copy]
            fallbackText = text
            brainQuestion = question + "\n" + ToolPrompts.noteHint(text, type: writes, send: sends, cleanUp: kind == .cleanUp)
        case .copyBack(let source, let text):
            draft = nil
            expected = [.copy]
            fallbackText = text
            brainQuestion = question + "\n" + ToolPrompts.copyBackHint(text, last: source == .last)
        case .stop:
            draft = nil
            expected = [.stop]
            brainQuestion = question + "\n" + ToolPrompts.hint("this sounds like the user wants Beluga to stop listening. If so, use {\"t\":\"stop\"} and say only \"Bye.\".")
        case .keys(let chords):
            draft = nil
            expected = [.keys]
            brainQuestion = question + "\n" + ToolPrompts.keysHint(chords.map(\.name))
        }
        if draft == nil { early?.cancel() }
        if brainQuestion != question {
            trace("🧩 Code's note to the Brain: " + brainQuestion.dropFirst(question.count).trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            trace("🧩 Code's plan: \(plan.traceName)")
        }

        // An answer to Beluga's question ("At 6 pm") is checked together with
        // the request it answers ("Remind me to call Sam").
        let checkText: String
        if let last = history.last, Self.asksUser(last.assistant) {
            checkText = last.user + " " + question
        } else {
            checkText = question
        }
        var messages = Self.brainMessages(question: brainQuestion, history: history)
        var pieces = draft?.stream ?? stack.client.streamChat(model: stack.brain, messages: messages, system: system)
        var parser = BrainStreamParser()
        var lookups = 0
        var spokenBefore = ""
        var call: ToolCall?
        var badTool = false

        func handle(_ events: [BrainEvent]) async {
            for event in events {
                switch event {
                case .speak(let sentences):
                    await MainActor.run { self.speak(sentences, generation: turnGeneration) }
                case .tool(let suggested):
                    // Only on turns that mention a tool, only once, and only
                    // if the user's words back it up.
                    // A tool code also read from the words ("copy this…") is
                    // backed by them even if worded as a question.
                    guard call == nil,
                          let checked = ToolRunner.validate(suggested, transcript: checkText, app: app)
                            ?? (expected.contains(suggested.tool) && suggested.tool != .keys ? suggested : nil) else {
                        latencyLog.log("Tool line ignored")
                        trace("🚫 Brain tool ignored (your words don't back it up): \(suggested.summary)")
                        continue
                    }
                    trace("🔧 Brain tool: \(checked.summary)")
                    if checked.tool == .emoji {
                        let emoji = EmotionModel.sanitizeEmoji(checked.emoji)
                        await MainActor.run { self.onEmoji?(emoji, .reaction) }
                    } else {
                        call = checked
                    }
                case .text:
                    break
                case .badTool:
                    badTool = true
                }
            }
        }

        do {
            while true {
                for try await piece in pieces {
                    if Task.isCancelled { return }
                    await handle(parser.append(piece))
                }
                await handle(parser.finish())
                if Task.isCancelled { return }
                // A lookup: code runs it, then the Brain carries on with the
                // results at the end of the same cached conversation.
                guard let lookupCall = call, lookupCall.tool.isLookup else { break }
                call = nil
                guard lookups < Self.maxLookups else { break }
                lookups += 1
                await MainActor.run { self.onEmoji?(OverlayEmoji.lookup, .thinking) }
                let found = await lookup(lookupCall)
                latencyLog.log("Lookup \(lookupCall.tool.rawValue, privacy: .public): \(found.count) characters")
                trace("🧠 Lookup \(lookupCall.summary): \(found.count) characters back")
                spokenBefore += parser.spokenText.isEmpty ? "" : parser.spokenText + " "
                messages.append(["role": "assistant", "content": lookupCall.lookupLine])
                messages.append(["role": "user", "content": found + "\n(Now answer: " + question + ")"])
                pieces = stack.client.streamChat(model: stack.brain, messages: messages, system: system)
                parser = BrainStreamParser()
                badTool = false
            }
            if call?.tool.isLookup == true { call = nil }

            var spoken = (spokenBefore + parser.spokenText).trimmingCharacters(in: .whitespacesAndNewlines)
            // The Brain wrote "---" and text but skipped the tool line:
            // code infers the tool from the user's words, so "Copied." is true.
            if call == nil, let inferred = ToolRunner.inferredCall(body: parser.bodyText, transcript: checkText),
               let checked = ToolRunner.validate(inferred, transcript: checkText, app: app) {
                latencyLog.log("Tool inferred from the text block")
                trace("🔧 Tool inferred from the Brain's text block: \(inferred.summary)")
                call = checked
            }
            // Code read a note or a copy ("write this…") and the Brain wrote
            // the text after "---" but left out the tool line (seen
            // 2026-12-14: "Typing note. --- See you at six."): do what code
            // read with the Brain's text, so the confirmation is true.
            if call == nil, let tool = expected.first(where: { $0 == .copy || $0 == .type }),
               !parser.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                latencyLog.log("Tool taken from code's reading; the Brain left out the tool line")
                trace("🔧 The Brain left out the tool line; using code's reading: \(tool.rawValue)")
                call = ToolCall(tool: tool, source: .none)
            }
            if let call {
                var body = parser.bodyText.isEmpty ? ToolRunner.textFromSpoken(parser.writtenAfterTool) : parser.bodyText
                // A note the Brain confirmed but did not write out: the user's
                // own words, so input is never lost.
                if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { body = fallbackText }
                let outcome = await runBrainTool(call, body: body, question: question, send: sends,
                                                 replaceBox: thisContext?.kind == .box, this: thisContext, again: againEntry, app: app, stack: stack)
                if let line = outcome.line {
                    await MainActor.run { self.speak([line], generation: turnGeneration) }
                    spoken += (spoken.isEmpty ? "" : " ") + line
                }
                historyNote = outcome.note
                trace("✅ Done: " + (outcome.note ?? outcome.line ?? call.tool.rawValue))
            } else if badTool, spoken.isEmpty {
                trace("⚠️ The Brain's tool line could not be read")
                let line = "Sorry, I couldn't do that."
                await MainActor.run { self.speak([line], generation: turnGeneration) }
                spoken = line
            }

            let historyText = [spoken, historyNote].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            await MainActor.run {
                if self.isScripted {
                    self.onScriptedAnswer?(historyText)
                } else {
                    self.onAnswer?(historyText)
                }
            }
            let currentSpeaker = await MainActor.run { self.speaker }
            await currentSpeaker.waitUntilDone()
            if Task.isCancelled { return }
            let finalSpoken = spoken
            await MainActor.run {
                guard self.generation == turnGeneration else { return }
                // History keeps only what was said, never tool lines or copied text.
                if self.memory.add(user: question, assistant: finalSpoken, msPerToken: PromptSpeed.shared.msPerToken) {
                    self.prewarmHistory()
                }
                // A question to the user always gets a chance to answer, even
                // with "Keep listening" off or after push to talk (Dave,
                // 2026-12-14). Stop listening still stops.
                let asked = Self.asksUser(finalSpoken)
                self.isAnsweringQuestion = asked
                if (keepGoing || asked) && !self.stopAfterAnswer {
                    if asked {
                    latencyLog.log("Beluga asked a question: listening for the answer")
                    self.trace("❓ Beluga asked a question: listening for the answer")
                }
                    self.isFollowUp = true
                    self.answerEndedAt = Date()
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

    // MARK: - Lookups

    /// Runs a lookup: a history search, or a slice of a text card. Returns
    /// the results for the Brain, kept short.
    private func lookup(_ call: ToolCall) async -> String {
        switch call.tool {
        case .find:
            let entries = await MainActor.run { self.historyProvider?() ?? [] }
            let found = HistorySearch.results(for: call.query, in: entries)
            return found.isEmpty ? "(Nothing in past conversations about \"\(call.query)\".)" : "Past conversations:\n" + found
        case .read:
            let blob = await MainActor.run { () -> BlobStore.Blob? in
                if let number = call.blob { return self.blobs.blob(number) }
                return self.blobs.blobs.last
            }
            guard let blob else { return "(There is no text card like that.)" }
            return "From #\(blob.number):\n" + BlobStore.slice(blob.text, query: call.query, part: call.part, count: call.count)
        default:
            return ""
        }
    }

    /// When the user talks about the clipboard and it holds long text, the
    /// text becomes a card (see `BlobStore`) and the Brain gets only the card.
    /// What "this" means, when the words point at something: the
    /// selection, the box, Finder files, the terminal, the browser tab, else
    /// Beluga's last answer. Long text becomes a card the Brain reads in slices.
    private func findThis(in question: String, app: FrontApp?) async -> (context: ThisContext, hint: String)? {
        guard ThisContext.mentioned(in: question) else { return nil }
        return await MainActor.run { () -> (context: ThisContext, hint: String)? in
            var found = self.context.read(app: app)
            if found == nil, let last = self.lastAnswerProvider?() ?? self.lastAssistant, !last.isEmpty {
                found = ThisContext(kind: .lastAnswer, app: "Beluga", text: last)
            }
            guard let found else { return nil }
            var card: String?
            if found.text.count > BlobStore.threshold {
                let number = self.blobs.add(found.text, source: found.label)
                card = self.blobs.blob(number).map(BlobStore.card)
                if found.paths.isEmpty, !self.isScripted { self.onAttachment?(false, found.label, found.text) }
            }
            if !self.isScripted {
                for path in found.paths { self.onAttachment?(true, URL(fileURLWithPath: path).lastPathComponent, path) }
            }
            latencyLog.log("\"This\" is \(found.kind.rawValue, privacy: .public)")
            self.trace("👉 \"This\" is \(found.label)\(card.map { ", card " + $0 } ?? "")")
            return (context: found, hint: found.hint(card: card))
        }
    }

    /// The last action, when the words follow up on it ("a bit more",
    /// "make it shorter"). A copy counts only while the clipboard still
    /// holds it.
    private func followUpEntry(for question: String) async -> ActionLog.Entry? {
        guard ActionLog.isFollowUp(question) else { return nil }
        let tools = self.tools
        return await MainActor.run { () -> ActionLog.Entry? in
            guard let entry = self.actions.last() else { return nil }
            if entry.kind == .copied, entry.changeCount != tools.clipboard.changeCount { return nil }
            return entry
        }
    }

    private func clipboardCard(for question: String) async -> String? {
        let words = Set(spokenWords(question))
        guard !words.isDisjoint(with: ["clipboard", "copied", "pasted"]) else { return nil }
        let tools = self.tools
        guard case .text(let text) = await MainActor.run(body: { tools.clipboard.readText() }),
              text.count > BlobStore.threshold else { return nil }
        return await MainActor.run { () -> String? in
            let number = self.blobs.add(text, source: "clipboard")
            if !self.isScripted { self.onAttachment?(false, "clipboard", text) }
            return self.blobs.blob(number).map(BlobStore.card)
        }
    }

    /// Code's reading of a timer command, for the Brain: the exact time it
    /// read and the timers that exist, so the Brain's timer line is right.
    private func timerHint(_ command: TimerCommand) async -> String {
        await MainActor.run { () -> String in
            let list = self.timers?.summary() ?? ""
            let existing = list.isEmpty ? "There are no timers." : "Timers now: \(list)."
            switch command {
            case .set(let request):
                let seconds = max(1, Int(request.fireDate.timeIntervalSinceNow.rounded()))
                return ToolPrompts.hint("Code read a \(request.kind.rawValue) \"\(request.label)\" at \(TimerCommands.clockText(request.fireDate)), in \(TimerCommands.remaining(until: request.fireDate)). If that is right, use {\"t\":\"timer\",\"in\":\(seconds),\"l\":\"\(request.label)\"}. \(existing)")
            case .cancel:
                return ToolPrompts.hint("\(existing) To cancel one use {\"t\":\"timer\",\"x\":\"cancel\",\"l\":\"its label\"}, or \"l\":\"all\".")
            case .list:
                return ToolPrompts.hint(existing + " Answer from this.")
            }
        }
    }

    /// Runs a tool the Brain asked for, after its reply has streamed.
    /// Returns a line to speak only when something went wrong, and a note
    /// for History.
    private func runBrainTool(_ call: ToolCall, body: String, question: String, send: Bool = false, replaceBox: Bool = false,
                              this: ThisContext? = nil, again: ActionLog.Entry? = nil, app: FrontApp?,
                              stack: ModelStack) async -> (line: String?, note: String?) {
        let tools = self.tools
        switch call.tool {
        case .emoji, .find, .read:
            return (nil, nil)
        case .app:
            return await runAppTool(call, body: body, question: question, this: this)
        case .go:
            return await runGoTool(call)
        case .say:
            // "Read me all of it": the card's words go straight to the voice.
            let blob = await MainActor.run { () -> BlobStore.Blob? in
                if let number = call.blob { return self.blobs.blob(number) }
                return self.blobs.blobs.last
            }
            guard let blob else { return ("There's nothing to read.", nil) }
            var splitter = SentenceSplitter()
            var sentences = splitter.append(blob.text)
            if let rest = splitter.flush() { sentences.append(rest) }
            let generation = await MainActor.run { self.generation }
            await MainActor.run { self.speak(sentences, generation: generation) }
            return (nil, "(read #\(blob.number) out loud)")
        case .timer:
            if call.change.lowercased() == "dismiss" {
                await MainActor.run { self.timers?.dismissRinging() }
                return (nil, "(stopped the ringing timer)")
            }
            if call.change.lowercased() == "cancel" {
                let label = call.label.trimmingCharacters(in: .whitespacesAndNewlines)
                let all = label.isEmpty || label.lowercased() == "all"
                let cancelled = await MainActor.run { self.timers?.cancel(label: all ? "" : label, all: all) ?? [] }
                if cancelled.isEmpty { return ("I couldn't find that timer.", nil) }
                return (nil, "(cancelled " + cancelled.map(\.label).joined(separator: ", ") + ")")
            }
            let now = Date()
            let date: Date?
            if let seconds = call.seconds, seconds >= 1 {
                date = now.addingTimeInterval(seconds)
            } else {
                date = TimeParser.parse("at " + call.at, now: now)?.date
            }
            guard let date else { return ("Sorry, I couldn't work out the time.", nil) }
            let label = call.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let context = await MainActor.run { Self.timerContext(question: question, history: self.memory.exchanges) }
            let request = TimerRequest(kind: TimerCommands.kind(of: question), label: label.isEmpty ? "Timer" : label,
                                       fireDate: date, context: context)
            await MainActor.run {
                self.timers?.add(request)
                self.onEmoji?(OverlayEmoji.timer, .reaction)
            }
            return (nil, "(timer: \(request.label) at \(TimerCommands.clockText(date)))")
        case .stop:
            await MainActor.run { self.stopAfterAnswer = true }
            return (nil, "(stopped listening)")
        case .keys:
            let chords = call.keys.compactMap(KeyChord.named)
            if let block = tools.keyboard.check(app) { return (Self.sentence(block.note), nil) }
            await tools.keyboard.press(chords)
            await MainActor.run { self.onEmoji?(OverlayEmoji.done, .reaction) }
            return (nil, "(pressed \(ToolRunner.describe(chords)))")
        case .copy, .type:
            var text: String
            switch call.source {
            case .turn:
                text = CommandStripper.strip(call.command, from: question) ?? ""
            case .last:
                text = await MainActor.run { self.lastAnswerProvider?() ?? self.lastAssistant ?? "" }
            case .clip:
                switch await MainActor.run(body: { tools.clipboard.readText() }) {
                case .text(let clip): text = clip
                case .empty: return ("The clipboard is empty.", nil)
                case .concealed: return ("That clipboard item is private, so I left it alone.", nil)
                case .tooLarge: return ("That clipboard item is too long for me.", nil)
                }
            case .none:
                text = body
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let change = call.change.trimmingCharacters(in: .whitespacesAndNewlines)
            if call.source != .none, !change.isEmpty, !text.isEmpty {
                // Clipboard text is untrusted: it goes to a call with no
                // tools, and its reply is never parsed or spoken.
                text = await Self.change(text, instruction: change, stack: stack) ?? text
            }
            guard !text.isEmpty else { return ("There was nothing to copy.", nil) }
            let result = text
            if call.tool == .type {
                // No copy fallback: the user fixes the cause (such as Accessibility).
                if let block = tools.keyboard.check(app) { return (Self.sentence(block.note), nil) }
                // "Make this nicer" with no selection: replace the whole box.
                if replaceBox, call.change.lowercased() == "replace" {
                    let context = self.context
                    let selected = await MainActor.run { context.selectAllInFocus() }
                    if !selected, let all = KeyChord.named("cmd+a") { await tools.keyboard.press([all]) }
                }
                // "A bit more": select what Beluga just typed, so the new
                // text replaces it. If that fails, the new text is added.
                if let again, again.kind == .typed, again.appBundle == app?.bundleID {
                    let context = self.context
                    let length = (again.text as NSString).length
                    _ = await MainActor.run { context.selectBeforeCursor(length: length) }
                }
                _ = await tools.keyboard.insert(result)
                await MainActor.run {
                    self.actions.add(ActionLog.Entry(kind: .typed, text: result, date: Date(), appBundle: app?.bundleID))
                }
                let send = (send || CommandMatcher.endsWithSend(question)) && app?.isTerminal != true && tools.keyboard.check(app) == nil
                if send, let enter = KeyChord.named("return") { await tools.keyboard.press([enter]) }
                await MainActor.run { self.onEmoji?(OverlayEmoji.done, .reaction) }
                return (nil, "(\(send ? "typed and sent" : "typed") \(ToolRunner.wordCount(result)) words)")
            }
            await MainActor.run {
                let count = tools.copy(result)
                self.actions.add(ActionLog.Entry(kind: .copied, text: result, date: Date(), changeCount: count))
                self.onEmoji?(OverlayEmoji.done, .reaction)
            }
            return (nil, "(\(ToolRunner.copiedNote(result)))")
        }
    }

    /// "Open Chrome", "go to google.com", "search for flights to Cyprus",
    /// "open a new tab". Links and searches open in the default browser.
    private func runGoTool(_ call: ToolCall) async -> (line: String?, note: String?) {
        if !call.appName.isEmpty {
            guard let url = await MainActor.run(body: { AppLauncher.url(for: call.appName) }) else {
                return ("I couldn't find \(call.appName).", nil)
            }
            guard await AppLauncher.open(url, files: []) else { return ("I couldn't open \(call.appName).", nil) }
            return (nil, "(opened \(url.deletingPathExtension().lastPathComponent))")
        }
        if let link = GoTargets.link(call.url) ?? (call.query.isEmpty ? nil : GoTargets.search(call.query)) {
            guard await AppLauncher.openLink(link) else { return ("I couldn't open that.", nil) }
            return (nil, "(opened \(link.absoluteString))")
        }
        if call.change.lowercased() == "tab" {
            guard let browser = AppLauncher.defaultBrowser, await AppLauncher.open(browser, files: []) else {
                return ("I couldn't open the browser.", nil)
            }
            let front = await MainActor.run { FrontApp.current() }
            if let block = tools.keyboard.check(front) { return (Self.sentence(block.note), nil) }
            await tools.keyboard.press([KeyChord(name: "cmd+t", keyCode: 17, command: true, spoken: [])])
            return (nil, "(opened a new tab)")
        }
        return ("I wasn't sure where to go.", nil)
    }

    /// "Open this in VS Code", "write this in Claude Code", "send … to
    /// Slack": brings the named app to the front, then opens the files or
    /// text, or types the text (and presses return to send). If no text box
    /// takes it, the text is copied instead, so it is never lost.
    private func runAppTool(_ call: ToolCall, body: String, question: String, this: ThisContext?) async -> (line: String?, note: String?) {
        let tools = self.tools
        guard let url = await MainActor.run(body: { AppLauncher.url(for: call.appName) }) else {
            return ("I couldn't find \(call.appName).", nil)
        }
        let name = url.deletingPathExtension().lastPathComponent
        let action = AppTargets.action(call.change)
        var text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty, let this { text = this.text }
        if action == .open {
            var files = (this?.paths ?? []).map { URL(fileURLWithPath: $0) }
            if files.isEmpty, !text.isEmpty, let saved = AppLauncher.saveForOpening(text) { files = [saved] }
            guard await AppLauncher.open(url, files: files) else { return ("I couldn't open \(name).", nil) }
            await MainActor.run { self.onEmoji?(OverlayEmoji.done, .reaction) }
            return (nil, "(opened in \(name))")
        }
        guard !text.isEmpty else { return ("There was nothing to write.", nil) }
        guard await AppLauncher.open(url, files: []) else { return ("I couldn't open \(name).", nil) }
        let front = await MainActor.run { FrontApp.current() }
        if tools.keyboard.check(front) == nil, tools.keyboard.focusTakesText() {
            _ = await tools.keyboard.insert(text)
            let send = action == .send && front?.isTerminal != true && tools.keyboard.check(front) == nil
            if send, let enter = KeyChord.named("return") { await tools.keyboard.press([enter]) }
            await MainActor.run { self.onEmoji?(OverlayEmoji.done, .reaction) }
            return (nil, "(\(send ? "typed and sent" : "typed") \(ToolRunner.wordCount(text)) words in \(name))")
        }
        await MainActor.run {
            _ = tools.copy(text)
            self.onEmoji?(OverlayEmoji.done, .reaction)
        }
        return ("\(name) has no text box ready, so I copied it. Paste it in.", "(copied for \(name))")
    }

    /// Changes text with the Brain: a clean-up, or any instruction. The
    /// text is data in a call with no tools. nil on failure.
    static func change(_ text: String, instruction: String, stack: ModelStack) async -> String? {
        let cleanUp = ToolPrompts.isCleanUp(instruction)
        let message = cleanUp ? text : ToolPrompts.changeMessage(instruction: instruction, text: text)
        let reply = try? await stack.client.chat(
            model: stack.brain,
            messages: [["role": "user", "content": message]],
            system: cleanUp ? ToolPrompts.cleanUp : ToolPrompts.change
        )
        let result = reply?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return result.isEmpty ? nil : result
    }

    /// "a password field is active…" → "A password field is active…."
    static func sentence(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst() + "."
    }
}
