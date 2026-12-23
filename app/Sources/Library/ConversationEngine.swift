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
    /// "Respond automatically": on each short pause the Brain gets the words
    /// so far and "<pause>", and either waits (with an emoji) or answers,
    /// which ends the turn (`checkPause`). Off: no pause checks.
    public var detectEndOfTurn: Bool
    public var mainPrompt: String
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
    /// The Now line (`NowLine`) before the words each turn.
    /// `situation.enabled` in the defaults turns it off, for A/B tests.
    public var situation = true

    public init(mode: ListeningMode, detectEndOfTurn: Bool, mainPrompt: String,
                timings: PauseTimings, keepListening: Bool = true, wakeWord: String = WakeWord.defaultWord,
                memoryMinutes: Int = 2, situation: Bool = true) {
        self.situation = situation
        self.mode = mode
        self.detectEndOfTurn = detectEndOfTurn
        self.mainPrompt = mainPrompt
        self.timings = timings
        self.keepListening = keepListening
        self.wakeWord = wakeWord
        self.memoryMinutes = memoryMinutes
    }

    /// The pause timings in use. Nothing ends a turn by silence alone
    /// (Dave, 2026-12-14); a note sets its own end (`setNoteSilence`).
    public var effectiveTimings: PauseTimings { timings }

    /// True when the Brain is asked on pauses: "Respond automatically", and
    /// always in hands-free turns (wake word, answering Beluga's question),
    /// which have no hotkey press to end them.
    public var checksPauses: Bool {
        detectEndOfTurn || startedByWakeWord || answeringQuestion
    }

    /// True when something other than the hotkey can end a turn.
    public var endsTurnsAutomatically: Bool {
        checksPauses || effectiveTimings.longSilence != nil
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
/// Brain's pause checks (when detection is on), the Brain's answer at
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
    /// A tool could not act (its spoken line, such as "Beluga needs
    /// Accessibility permission…"). The conversation goes on.
    public var onToolFailed: ((String) -> Void)?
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
    /// The voice that says the answers (tests use a silent one).
    var speakerProvider: (ModelStack) -> AnswerSpeaker = { makeSpeaker(for: $0.voice, speed: $0.speed) }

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
    /// How long a `live` scripted turn waits, as if the user were speaking.
    var scriptedSpeakingTime: TimeInterval = 1.5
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
    /// A Brain answer started on the last short pause (see `checkPause`).
    private var draft: AnswerDraft?
    private var turnEndedAt: Date?
    private var stack: ModelStack?
    /// Earlier exchanges the Brain sees (see `ConversationMemory`).
    private var memory = ConversationMemory()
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
    /// What was on screen when the turn started, being read, and when that
    /// began (`takeSituation`).
    private var situation: Task<Situation?, Never>?
    private var situationAt: Date?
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
    /// What Beluga says in this answer: its own words heard back never cut in.
    private var spokenThisAnswer = ""
    /// Increases whenever a pending pause check or answer result must be ignored.
    private var generation = 0
    /// The next pause check while the silence goes on (`scheduleNextCheck`).
    private var nextPauseCheck: DispatchWorkItem?
    /// The latest pause check: an older one still waiting for the situation stops.
    private var pauseCheckID = 0
    private var answerTask: Task<Void, Never>?

    /// The user is dictating a note.
    private var isDictating = false
    /// The app in front when the turn started: typing and keys go only there.
    private var frontApp: FrontApp?
    /// The clipboard, the keyboard and the places on this Mac. Only code acts.
    public var tools: ToolRunner
    /// A step of the turn for the live log in History ("👀 Brain waits
    /// <pause> in 0.23 s"). Called on the main queue.
    /// `listening`: the turn's words are not final yet.
    public var onTrace: ((_ step: String, _ listening: Bool) -> Void)?
    /// The steps of demo turns, which stay out of History (`--demo-test`).
    public var onScriptedTrace: ((String) -> Void)?
    /// A file or long text this turn used, for History: (file?, title, text or path).
    public var onAttachment: ((_ isFile: Bool, _ title: String, _ content: String) -> Void)?
    /// Beluga's last answer from History, for "copy your last answer".
    public var lastAnswerProvider: (() -> String?)?
    /// Timers, alarms and reminders (owned by the model, so they outlive a conversation).
    public var timers: TimerStore?
    /// Past turns, newest first, for history search.
    public var historyProvider: (() -> [HistoryEntry])?
    /// How often the Brain may carry on from what code found in one answer.
    static let maxRounds = 3

    public init(tools: ToolRunner, configProvider: @escaping () -> ConversationConfig,
                stackProvider: @escaping () async throws -> ModelStack) {
        self.configProvider = configProvider
        self.stackProvider = stackProvider
        self.config = configProvider()
        self.tools = tools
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
            let prompt = await MainActor.run { self.configProvider().mainPrompt }
            Task.detached(priority: .userInitiated) {
                await stack.warmUp(mainPrompt: prompt)
            }
            try await MainActor.run {
                guard self.phase == .starting else { return }
                self.stack = stack
                self.speaker = speakerProvider(stack)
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
    /// listening"). Skips the pause checks and sends the transcript to the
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
        nextPauseCheck?.cancel()
        answerTask?.cancel()
        nextPauseCheck = nil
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
    /// Brain, tools, voice. Returns what Beluga heard.
    ///
    /// `live` (the `--turns-test` mode) runs it as a real turn instead: it
    /// goes into History with its steps, and a failed tool shows the error.
    @discardableResult
    public func runScripted(_ text: String, audio: URL? = nil, live: Bool = false) async throws -> String {
        let ready = await MainActor.run { self.phase == .idle }
        guard ready else { return text }
        let stack = try await stackProvider()
        // The situation first, so its pre-warm runs while the line is
        // transcribed (a demo) or, in `live` tests, while the user would
        // still be speaking.
        await MainActor.run {
            self.stack = stack
            self.config = self.configProvider()
            self.takeSituation()
        }
        if live { try? await Task.sleep(nanoseconds: UInt64(scriptedSpeakingTime * 1_000_000_000)) }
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
        let setup = await MainActor.run { () -> (generation: Int, system: String) in
            self.stack = stack
            self.speaker = speakerProvider(stack)
            self.config = self.configProvider()
            self.isScripted = !live
            self.stopAfterAnswer = true
            self.isDictating = false
            self.frontApp = self.tools.places.frontApp() ?? self.frontApp
            self.generation += 1
            self.turnEndedAt = Date()
            self.heardText = question
            if live {
                self.onHeard?(question)
                self.onTrace?("📝 Heard: \"\(question)\"", false)
            }
            self.phase = .thinking
            self.onEmoji?(OverlayEmoji.thinking, .thinking)
            return (self.generation, self.config.mainPrompt)
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.respond(to: question, early: nil, stack: stack, system: setup.system,
                               turnGeneration: setup.generation, keepGoing: false)
        }
        await MainActor.run { self.answerTask = task }
        await task.value
        await MainActor.run {
            self.isScripted = false
            if self.phase != .idle { self.stop() }
        }
        return question
    }

    /// The turn that set a timer and up to two before it (memory only holds
    /// the last few minutes), for the Brain's line when it rings.
    static func timerContext(question: String, history: [ConversationMemory.Exchange]) -> String {
        var lines = history.suffix(2).flatMap { ["User: \($0.words)", "Beluga: \($0.spoken)"] }
        lines.append("User: \(question)")
        return lines.joined(separator: "\n")
    }

    /// The question for the Brain when a timer rings.
    static func ringQuestion(_ item: TimerItem) -> String {
        let set = item.context.map { "It was set in this conversation:\n\($0)\n" } ?? ""
        return "(Beluga's \(item.kind.rawValue) \"\(item.label)\" just went off. \(set)Say one short spoken line that fits, like what to do now, with no tool.)"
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

    /// Speaks a fixed line in Beluga's voice (a demo announcement).
    public func say(_ text: String) async throws {
        let ready = await MainActor.run { self.phase == .idle }
        guard ready else { return }
        let stack = try await stackProvider()
        var splitter = SentenceSplitter()
        var sentences = splitter.append(text + " ")
        if let rest = splitter.flush() { sentences.append(rest) }
        let speaker = await MainActor.run { () -> AnswerSpeaker in
            self.stack = stack
            self.speaker = speakerProvider(stack)
            self.generation += 1
            self.phase = .speaking
            self.onEmoji?(OverlayEmoji.speaking, .speaking)
            for sentence in sentences {
                let split = PauseWords.splitEmoji(sentence)
                if let emoji = split.emoji.last { self.onEmoji?(emoji, .reaction) }
                if !PauseWords.isSilent(split.text) { self.speaker.enqueue(split.text) }
            }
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
        isDictating = false
        frontApp = MainActor.assumeIsolated { tools.places.frontApp() } ?? frontApp
        recognitionError = nil
        isPaused = false
        transcriptIsCurrent = false
        pauseTranscribeTask?.cancel()
        transcript = ""
        firstSpeechAt = nil
        loudSince = nil
        quietSince = nil
        spokenThisAnswer = ""
        turnStartTime = ProcessInfo.processInfo.systemUptime
        takeSituation()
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
        nextPauseCheck?.cancel()
        nextPauseCheck = nil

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
            let heardIn = Self.seconds(since: endedAt)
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
                self.onTrace?("📝 Heard in \(heardIn): \"\(finalQuestion)\"", false)
            }

            await self.respond(to: finalQuestion, early: early, stack: stack, system: system,
                               turnGeneration: turnGeneration, keepGoing: keepGoing)
        }
    }

    /// Adds a step to the live log. Safe from any queue.
    func trace(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            // Demo turns stay out of History, and so do their steps.
            guard let self else { return }
            guard !self.isScripted else { self.onScriptedTrace?(text); return }
            self.onTrace?(text, self.phase == .listening)
        }
    }

    static func seconds(since date: Date) -> String {
        String(format: "%.2f s", Date().timeIntervalSince(date))
    }

    /// True if Beluga's spoken answer ends with a question to the user, so
    /// Beluga listens for the answer. The Brain only asks when it needs
    /// something (its prompt forbids follow-up offers), so a final "?" is
    /// the signal: no tool line or extra tokens needed.
    static func asksUser(_ spoken: String) -> Bool {
        // Emoji are shown, not spoken: "When? ⏰" asks.
        PauseWords.splitEmoji(spoken).text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'”’)"))).hasSuffix("?")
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
        let messages = memory.messages + [["role": "user", "content": "ok"]]
        let system = config.mainPrompt
        latencyLog.log("History trimmed to \(self.memory.tokenCount) tokens; pre-warming")
        Task.detached(priority: .utility) {
            if let timing = try? await stack.client.warm(model: stack.brain, messages: messages, system: system) {
                PromptSpeed.shared.record(timing)
            }
        }
    }

    // MARK: - Situation

    /// What the Brain's Now line needs from the start of the turn.
    struct Situation {
        var screen: Screen
        /// The line so far, without its brackets: the screen, then what
        /// Beluga just said.
        var line: String
    }

    /// Reads what is on screen when a turn starts (again on the first words
    /// if the turn waited over 20 s), never per pause, and pre-warms the
    /// history plus the line, so it is already cached when the words arrive
    /// (Dave, 2026-12-14). Main thread.
    func takeSituation() {
        guard config.situation else {
            situation = nil
            return
        }
        situationAt = Date()
        let system = config.mainPrompt
        situation = Task { @MainActor [weak self] in
            guard let self else { return nil }
            let started = Date()
            let screen = await self.tools.places.screen()
            // Only a word count, never the text: the Brain reads it with a tool.
            let now = NowLine.text(screen, clipboard: self.tools.clipboard.read(), timers: self.timers?.items ?? [],
                                   ringing: self.timers?.ringing ?? [], now: Date())
            let spoken = self.memory.exchanges.suffix(2).map(\.spoken)
            let line = now + NowLine.justSaid(spoken.last, before: spoken.count > 1 ? spoken[0] : nil)
            latencyLog.log("Situation read in \(Date().timeIntervalSince(started) * 1000, format: .fixed(precision: 0)) ms")
            if let stack = self.stack {
                let messages = self.memory.messages + [["role": "user", "content": Self.nowLine(line) + "ok"]]
                Task.detached(priority: .utility) {
                    _ = try? await stack.client.warm(model: stack.brain, messages: messages, system: system)
                }
            }
            return Situation(screen: screen, line: line)
        }
    }

    private static func nowLine(_ line: String) -> String { "(Now: \(line))\n" }

    /// The user's words as the Brain gets them, after the Now line. The app
    /// the words name goes last in the line, so what comes before stays cached.
    @MainActor
    private func brainQuestion(_ words: String, situation: Situation?) -> String {
        guard let situation else { return words }
        var line = situation.line
        // "Copy your last answer" when that conversation is over.
        if memory.exchanges.isEmpty, !Set(spokenWords(words)).isDisjoint(with: ["answer", "said"]) {
            line += NowLine.justSaid(lastAnswerProvider?(), before: nil)
        }
        return Self.nowLine(line + NowLine.named(in: words, screen: situation.screen)) + words
    }

    // MARK: - Early answer

    /// On a pause, the Brain gets the words so far and a tag with the
    /// silence so far ("<pause 5s>", Dave 2026-12-14). Each check adds only
    /// a few tokens to cached text. It either waits (its emoji shows as a
    /// reaction and the turn goes on) or starts its answer, which
    /// ends the turn and is used as the answer if the words are the same.
    /// The history and the words are cached, so each check costs only the
    /// new tokens (measured 2026-12-14: decision in about 230 ms, better
    /// than the emotion model it replaced: 9 of 10 against 4 of 10).
    private func checkPause(count: Int = 0) {
        dropDraft()
        guard config.checksPauses, let stack, !isDictating,
              stack.listening == .mac || transcriptIsCurrent else { return }
        let words = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        let turnGeneration = generation
        pauseCheckID += 1
        let id = pauseCheckID
        Task { @MainActor [weak self] in
            // Usually read long ago, at the start of the turn.
            let situation = await self?.situation?.value ?? nil
            guard let self, self.generation == turnGeneration, self.pauseCheckID == id, self.phase == .listening else { return }
            self.askBrain(about: words, situation: situation, count: count, stack: stack)
        }
    }

    @MainActor
    private func askBrain(about words: String, situation: Situation?, count: Int, stack: ModelStack) {
        let silence = PauseTimings.checkTimes(after: count)
        let marker = PauseTimings.tag(seconds: silence)
        let question = brainQuestion(words, situation: situation) + " " + PauseTimings.note(seconds: silence)
        let messages = memory.messages + [["role": "user", "content": question]]
        let turnGeneration = generation
        let asked = Date()
        var made: AnswerDraft?
        let check = AnswerDraft(
            question: words,
            source: stack.client.streamChat(model: stack.brain, messages: messages, system: config.mainPrompt, grammar: BrainPrompt.grammar)
        ) { [weak self] start in
            DispatchQueue.main.async {
                guard let self, self.generation == turnGeneration, self.phase == .listening,
                      let made, self.draft === made else { return }
                switch start {
                case .wait(let emoji):
                    self.trace("\(emoji.isEmpty ? OverlayEmoji.listening : emoji) Brain waits \(marker) in \(Self.seconds(since: asked))")
                    latencyLog.log("Brain waits \(marker, privacy: .public) in \(Date().timeIntervalSince(asked), format: .fixed(precision: 2)) s")
                    if !emoji.isEmpty { self.onEmoji?(emoji, .reaction) }
                    self.dropDraft()
                    self.scheduleNextCheck(after: count)
                case .answer:
                    self.trace("💭 Brain answers \(marker) in \(Self.seconds(since: asked))")
                    latencyLog.log("Brain answers \(marker, privacy: .public) in \(Date().timeIntervalSince(asked), format: .fixed(precision: 2)) s")
                    self.endTurn(byUser: false)
                }
            }
        }
        made = check
        draft = check
    }

    /// The Brain waited: asks again at the next of `PauseTimings.checkTimes`
    /// (2, 5, 10, 20, 40 s of silence, then every minute), with no end. The
    /// Brain stays loaded (llama-server never sleeps unless told to) and the
    /// last check left the words in its prompt cache, so a late "What do you
    /// think?" answers at once. New words start over on their micro pause.
    private func scheduleNextCheck(after count: Int) {
        nextPauseCheck?.cancel()
        guard let pauseAt else { return }
        let next = count + 1
        let delay = max(0, pauseAt.addingTimeInterval(PauseTimings.checkTimes(after: next) - config.effectiveTimings.shortPause).timeIntervalSinceNow)
        let turnGeneration = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == turnGeneration, self.phase == .listening, self.isPaused else { return }
            self.checkPause(count: next)
        }
        nextPauseCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// With a listening model (no live transcript): on a short pause,
    /// transcribe the turn so far, then ask the Brain (`checkPause`).
    /// Parakeet takes about 0.3–0.45 s for a 2–20 s turn.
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
                self.checkPause()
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
        // Emoji in a spoken line are shown on the notch, not read out (Dave,
        // 2026-12-14: Kokoro read 🥚 as a laugh). The words go to the voice.
        // A "… 🥚" line is a reaction in the wait-line shape: shown, not spoken.
        var sentences = sentences
        for (index, sentence) in sentences.enumerated() {
            let split = PauseWords.splitEmoji(sentence)
            if let emoji = split.emoji.last { onEmoji?(emoji, .reaction) }
            sentences[index] = split.text
        }
        sentences.removeAll { PauseWords.isSilent($0) }
        guard !sentences.isEmpty else { return }
        spokenThisAnswer += " " + sentences.joined(separator: " ")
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

    /// The user cut in (the hotkey, or words while Beluga speaks): stop
    /// speaking and start a new turn, with any words already heard.
    private func bargeIn(preRoll: (samples: [Float], sampleRate: Double)? = nil) {
        generation += 1
        answerTask?.cancel()
        answerTask = nil
        speaker.stopNow()
        beginTurn(preRoll: preRoll)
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
        if changed, isPaused, stack?.listening == .mac, !handleCommands() {
            checkPause()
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
                    if firstSpeechAt == nil {
                        firstSpeechAt = Date()
                        // A turn that waited a while: the facts may be old.
                        if let situationAt, Date().timeIntervalSince(situationAt) > 20 { takeSituation() }
                    }
                    isPaused = false
                    dropDraft()
                    transcriptIsCurrent = false
                    pauseTranscribeTask?.cancel()
                    // The user is still going: drop any pending reaction.
                    generation += 1
                    nextPauseCheck?.cancel()
                    nextPauseCheck = nil
                case .shortPause:
                    pauseAt = Date()
                    isPaused = true
                    if stack?.listening == .mac {
                        if !handleCommands() { checkPause() }
                    } else {
                        transcribeOnPause()
                    }
                case .longSilence:
                    endTurn(byUser: false)
                }
            }
        case .thinking, .speaking:
            // Talking over Beluga only interrupts a hands-free conversation,
            // and only with echo cancellation: without it the microphone
            // hears Beluga's own voice, so only the hotkey can. Loudness
            // alone never cuts in: a short burst is transcribed and only
            // "stop", the wake word or a dictation start count (`BargeIn`).
            guard config.continuesAfterAnswer, transcriber.voiceProcessing,
                  case .builtIn(let model)? = stack?.listening else { return }
            if level >= bargeInThreshold {
                quietSince = nil
                if loudSince == nil {
                    loudSince = now
                    transcriber.beginTurnRecording()
                }
            } else if let started = loudSince {
                if quietSince == nil { quietSince = now }
                if let quietSince, now - quietSince >= 0.5 {
                    loudSince = nil
                    self.quietSince = nil
                    checkBargeIn(seconds: quietSince - started, model: model)
                }
            }
        }
    }

    /// When the user stopped talking over Beluga or quiet followed, since when.
    private var quietSince: TimeInterval?

    /// Transcribes a burst heard while Beluga thinks or speaks and cuts in
    /// only if it asks to (`BargeIn.decide`).
    private func checkBargeIn(seconds: TimeInterval, model: BuiltInModel) {
        guard seconds >= bargeInDuration, seconds <= 6 else {
            _ = transcriber.endTurnRecording().map { try? FileManager.default.removeItem(at: $0) }
            return
        }
        let preRoll = transcriber.turnSamplesSoFar()
        guard let audio = transcriber.endTurnRecording() else { return }
        let speaking = spokenThisAnswer
        let wakeWord = config.wakeWord
        let turnGeneration = generation
        Task { [weak self] in
            let heard = (try? await WhisperCpp.transcribe(audio, with: model)) ?? ""
            try? FileManager.default.removeItem(at: audio)
            await MainActor.run {
                guard let self, self.generation == turnGeneration, self.phase == .thinking || self.phase == .speaking,
                      let cut = BargeIn.decide(heard: heard, speaking: speaking, wakeWord: wakeWord, seconds: seconds) else { return }
                latencyLog.log("Barge-in: \(cut == .stop ? "stop" : "listen", privacy: .public)")
                self.trace("✋ Cut in: \"\(heard)\"")
                if cut == .stop {
                    self.generation += 1
                    self.answerTask?.cancel()
                    self.answerTask = nil
                    self.speaker.stopNow()
                    self.beginTurn()
                } else {
                    self.bargeIn(preRoll: preRoll)
                }
            }
        }
    }

    private func fail(_ error: Error) {
        stop()
        onError?(error)
    }
}

// MARK: - Answer draft

/// A Brain answer that started early, on a pause. Its pieces are kept
/// until the turn ends and reads `stream`; `cancel()` stops the request.
/// `onStart` says once how the reply starts: a wait, or an answer (tools too).
final class AnswerDraft {
    enum Start: Equatable {
        case wait(emoji: String)
        case answer
    }

    let question: String
    let stream: AsyncThrowingStream<String, Error>
    private let task: Task<Void, Never>

    init(question: String, source: AsyncThrowingStream<String, Error>, onStart: ((Start) -> Void)? = nil) {
        self.question = question
        var relay: AsyncThrowingStream<String, Error>.Continuation?
        stream = AsyncThrowingStream { relay = $0 }
        let output = relay!
        task = Task {
            var head = ""
            var decided = onStart == nil
            do {
                for try await piece in source {
                    if Task.isCancelled { break }
                    output.yield(piece)
                    guard !decided else { continue }
                    head += piece
                    if let start = Self.start(of: head, finished: false) {
                        decided = true
                        onStart?(start)
                        // A wait is the whole reply.
                        if case .wait = start { break }
                    }
                }
                if !decided { onStart?(Self.start(of: head, finished: true) ?? .wait(emoji: "")) }
                output.finish()
            } catch {
                if !decided { onStart?(.wait(emoji: "")) }
                output.finish(throwing: error)
            }
        }
    }

    /// How a reply starts, once that is clear: its kind says if the Brain
    /// waits (also for words not said to it), and "say" holds the emoji to
    /// show. A plain "… 👀" also waits: Ollama has no grammar to stop one.
    /// nil while it is not clear yet.
    static func start(of head: String, finished: Bool) -> Start? {
        let text = head.trimmingCharacters(in: .whitespacesAndNewlines)
        func wait(_ words: String) -> Start {
            .wait(emoji: PauseWords.splitEmoji(words).emoji.last ?? "")
        }
        guard let first = text.first else { return finished ? .wait(emoji: "") : nil }
        if first == "{" {
            var parser = BrainStreamParser()
            _ = parser.append(text)
            if parser.kind == "wait" || parser.kind == "ignore" {
                return finished || text.hasSuffix("}") ? wait(parser.spokenText) : nil
            }
            // "act", "answer"…, or a reply with no kind.
            return parser.kind.isEmpty && !text.contains("\"say\"") && !text.contains("\"do\"") && !finished ? nil : .answer
        }
        guard first == "…" || first == "." else { return .answer }
        return finished || head.drop(while: \.isWhitespace).contains("\n") ? wait(text) : nil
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
    /// On a pause, before the Brain's pause check: plain rules for tool commands
    /// and dictation. Returns true if they decided, so the pause check and
    /// the draft are skipped.
    fileprivate func handleCommands() -> Bool {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if isDictating {
            // A note: only an end phrase or a pause ends it.
            stopModelsForNote()
            if CommandMatcher.dictationEnds(in: text) {
                latencyLog.log("Note ended by its end phrase")
                trace("✍️ Dictation ended by its end phrase")
                endTurn(byUser: false)
            } else {
                setNoteSilence(for: text)
            }
            return true
        }
        switch CommandMatcher.match(text, names: ["beluga", config.wakeWord]) {
        case .dictation(let hasWords):
            latencyLog.log("Note started")
            trace("✍️ Dictation started")
            isDictating = true
            stopModelsForNote()
            onEmoji?(OverlayEmoji.dictating, .listening)
            if hasWords, CommandMatcher.dictationEnds(in: text) {
                endTurn(byUser: false)
            } else {
                setNoteSilence(for: hasWords ? text : "")
            }
            return true
        case .endsTurn:
            // The request is complete: no need to ask the Brain if it is.
            latencyLog.log("Turn ended by a command")
            trace("⏹ Turn ended by a command in your words")
            endTurn(byUser: false)
            return true
        case .none:
            return false
        }
    }

    /// During a note, the Brain's pause checks are not used:
    /// "How's the wife?" is part of the note, not a question for Beluga.
    private func stopModelsForNote() {
        generation += 1
        nextPauseCheck?.cancel()
        nextPauseCheck = nil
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
        return !PauseWords.hangingWords.contains(word)
    }

    // MARK: End of turn

    /// The end of a turn: the Brain gets the Now line and the words, and its
    /// reply is followed as it streams. Each tool runs as soon as it is
    /// written; its emoji or words wait until the tools worked. When code
    /// found something, or could not find a place, the Brain hears it and
    /// carries on in the same cached conversation. Code never changes what
    /// the Brain wrote, and never acts by itself (Dave, 2026-12-14).
    @MainActor
    fileprivate func respond(to question: String, early: AnswerDraft?, stack: ModelStack, system: String,
                             turnGeneration: Int, keepGoing: Bool) async {
        let earlier = memory.messages
        var user = brainQuestion(question, situation: await situation?.value ?? nil)
        var draft = early
        if let hint = ToolPrompts.clockHint(question, answering: Self.asksUser(memory.exchanges.last?.spoken ?? "")) {
            // The draft was written without it.
            draft?.cancel()
            draft = nil
            user += "\n" + hint
        }
        trace("🧩 The Brain gets: " + user)
        var messages = earlier + [["role": "user", "content": user]]
        var spoken = ""
        var notes: [String] = []
        var rounds = 0
        var retried = false
        var turn: ToolTurn?

        do {
            while true {
                let pieces = draft?.stream ?? stack.client.streamChat(model: stack.brain, messages: messages, system: system, grammar: BrainPrompt.answerGrammar)
                draft = nil
                var parser = BrainStreamParser()
                var reply = ToolReply()
                var raw = ""

                func handle(_ events: [BrainEvent]) async {
                    for event in events {
                        switch event {
                        case .steps(let list):
                            trace("🪜 Steps: \(list)")
                        case .speak(let sentences):
                            // Words after a tool wait until it worked.
                            if reply.usedTools { reply.held += sentences } else { speak(sentences, generation: turnGeneration) }
                        case .badTool(let line):
                            trace("⚠️ Brain tool could not be read: \(line)")
                            reply.unreadable = line
                        case .tool(let call):
                            guard !reply.hasStopped, !Task.isCancelled else {
                                trace("🚫 Not run, an earlier tool stopped: \(call.summary)")
                                continue
                            }
                            trace("🔧 Brain tool: \(call.summary)")
                            if call.isLookup { onEmoji?(OverlayEmoji.lookup, .thinking) }
                            let runner = turn ?? ToolTurn(tools, app: frontApp, words: question, actions: toolActions(question: question, stack: stack, turnGeneration: turnGeneration))
                            turn = runner
                            await reply.run(call, with: runner)
                            trace(reply.lastTrace)
                        }
                    }
                }

                for try await piece in pieces {
                    if Task.isCancelled { return }
                    raw += piece
                    await handle(parser.append(piece))
                }
                await handle(parser.finish())
                if Task.isCancelled { return }
                raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                // The Brain's reply word for word, so History shows what it
                // really wrote when something goes wrong.
                trace("🧾 Brain wrote: " + raw)

                // Nothing to follow: a tool that could not be read, a "wait"
                // (Ollama has no grammar to forbid one), or nothing at all.
                // Ask once more, saying so.
                let isEmpty = parser.spokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || parser.kind == "wait"
                if !retried, reply.didNothing, reply.unreadable != nil || isEmpty {
                    retried = true
                    trace("🔁 Asking the Brain again")
                    messages.append(["role": "assistant", "content": raw])
                    messages.append(["role": "user", "content": ToolPrompts.code(reply.unreadable != nil
                        ? "that could not be read. Write it in one of the shapes given, or answer in words"
                        : "the user has finished speaking. Answer now")])
                    continue
                }
                notes += reply.did
                if reply.failed == nil, let note = reply.noteForBrain {
                    if rounds < Self.maxRounds {
                        rounds += 1
                        messages.append(["role": "assistant", "content": Self.withoutSay(raw)])
                        messages.append(["role": "user", "content": ToolPrompts.code(note)])
                        continue
                    }
                    reply.failed = "Sorry, I couldn't find that."
                }
                if reply.failed == nil, reply.unreadable != nil { reply.failed = "Sorry, I couldn't do that." }
                if let line = reply.failed {
                    // The error window too: never only a spoken line.
                    if !isScripted { onToolFailed?(line) }
                    speak([line], generation: turnGeneration)
                    spoken += line
                    messages.append(["role": "assistant", "content": Self.withoutSay(raw)])
                    messages.append(["role": "user", "content": ToolPrompts.code(line)])
                    messages.append(["role": "assistant", "content": Self.answerJSON(line)])
                } else {
                    if reply.usedTools {
                        if !reply.held.contains(where: { !PauseWords.splitEmoji($0).emoji.isEmpty }) { onEmoji?(OverlayEmoji.done, .reaction) }
                        speak(reply.held, generation: turnGeneration)
                    }
                    spoken += parser.spokenText
                    messages.append(["role": "assistant", "content": raw])
                }
                break
            }

            spoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
            let answer = ([spoken] + (notes.isEmpty ? [] : ["(\(notes.joined(separator: ", ")))"])).filter { !$0.isEmpty }.joined(separator: " ")
            if isScripted { onScriptedAnswer?(answer) } else { onAnswer?(answer) }
            await speaker.waitUntilDone()
            guard !Task.isCancelled, generation == turnGeneration else { return }
            let exchange = ConversationMemory.Exchange(words: question, spoken: spoken, messages: Array(messages[earlier.count...]))
            if memory.add(exchange, msPerToken: PromptSpeed.shared.msPerToken) { prewarmHistory() }
            // A question to the user always gets a chance to answer, even
            // with "Keep listening" off or after push to talk (Dave,
            // 2026-12-14). Stop listening still stops.
            let asked = Self.asksUser(spoken)
            isAnsweringQuestion = asked
            if (keepGoing || asked) && !stopAfterAnswer {
                if asked {
                    latencyLog.log("Beluga asked a question: listening for the answer")
                    trace("❓ Beluga asked a question: listening for the answer")
                }
                isFollowUp = true
                answerEndedAt = Date()
                beginTurn()
            } else {
                stop()
            }
        } catch {
            guard !Task.isCancelled, generation == turnGeneration else { return }
            fail(error)
        }
    }

    /// A reply whose tools did not finish, as it goes into the messages:
    /// what it would have said was never said.
    static func withoutSay(_ raw: String) -> String {
        guard let say = raw.range(of: ",\"say\":\"", options: .backwards) else { return raw }
        return raw[..<say.lowerBound] + ",\"say\":\"\"}"
    }

    /// A line code said for the Brain, in the Brain's own format.
    static func answerJSON(_ line: String) -> String {
        "{\"kind\":\"answer\",\"say\":\"" + line.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"}"
    }

    // MARK: What the tools use

    /// The parts of the conversation the tools of one turn need.
    private func toolActions(question: String, stack: ModelStack, turnGeneration: Int) -> ToolActions {
        ToolActions(
            change: { text, instruction in
                await Self.ask(ToolPrompts.changeMessage(instruction: instruction, text: text), system: ToolPrompts.change, stack: stack)
            },
            extract: { text, fields, change in
                await Self.ask(ToolPrompts.extractMessage(fields: fields, change: change, text: text), system: ToolPrompts.extract, stack: stack)
                    .flatMap(DataRecord.parse)
            },
            speak: { @MainActor [weak self] text in
                var splitter = SentenceSplitter()
                var sentences = splitter.append(text)
                if let rest = splitter.flush() { sentences.append(rest) }
                self?.speak(sentences, generation: turnGeneration)
            },
            history: { @MainActor [weak self] query in
                HistorySearch.results(for: query, in: self?.historyProvider?() ?? [])
            },
            timer: { @MainActor [weak self] call in
                try self?.runTimer(call, question: question) ?? ""
            },
            stop: { @MainActor [weak self] in
                self?.stopAfterAnswer = true
            },
            attach: { @MainActor [weak self] content in
                guard let self, !self.isScripted else { return }
                for file in content.files { self.onAttachment?(true, file.lastPathComponent, file.path) }
                if content.text.count > Self.longText { self.onAttachment?(false, content.label, content.text) }
            }
        )
    }

    /// Text over this many characters shows as a chip in History.
    static let longText = 4_000

    /// A call with no tools, for changing text or splitting it into fields.
    /// The text may come from anywhere (a page, the clipboard): it is data,
    /// and the reply is never read as a tool. nil on failure.
    private static func ask(_ message: String, system: String, stack: ModelStack) async -> String? {
        let reply = try? await stack.client.chat(model: stack.brain, messages: [["role": "user", "content": message]], system: system)
        let result = reply?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return result.isEmpty ? nil : result
    }

    /// Sets, cancels or stops a timer.
    @MainActor
    private func runTimer(_ call: ToolCall, question: String) throws -> String {
        guard let timers else { throw StepError.failed("Sorry, I can't set timers now.") }
        if call.cancels { return try Self.cancelTimer(call.label, in: timers) }
        guard let date = TimerCommands.date(for: call, words: question) else { throw StepError.failed("Sorry, I couldn't work out the time.") }
        let kind = TimerCommands.kind(of: question)
        let label = call.label.isEmpty ? kind.defaultLabel : call.label.prefix(1).uppercased() + call.label.dropFirst()
        let request = TimerRequest(kind: kind, label: label, fireDate: date,
                                   context: Self.timerContext(question: question, history: memory.exchanges))
        timers.add(request)
        onEmoji?(OverlayEmoji.timer, .reaction)
        return "timer: \(request.label) at \(TimerCommands.clockText(date))"
    }

    /// A ringing timer stops; else the waiting one with this label is cancelled.
    static func cancelTimer(_ label: String, in timers: TimerStore) throws -> String {
        let all = spokenWords(label) == ["all"]
        let words = Set(spokenWords(label))
        let rings = timers.ringing.contains { !words.isDisjoint(with: spokenWords($0.label + " " + $0.kind.rawValue)) }
        if timers.isRinging, all || words.isEmpty || rings || timers.items.isEmpty {
            timers.dismissRinging()
            if all { timers.cancel(label: "", all: true) }
            return "stopped the ringing timer"
        }
        let cancelled = timers.cancel(label: all ? "" : label, all: all)
        guard !cancelled.isEmpty else {
            let names = timers.items.map(\.label)
            throw StepError.notFound(names.isEmpty ? "there are no timers." : "which timer? There are: \(names.joined(separator: ", ")).")
        }
        return "cancelled " + cancelled.map(\.label).joined(separator: ", ")
    }
}

// MARK: - Tool reply

/// What came of the tools in one Brain reply.
@MainActor
struct ToolReply {
    /// Sentences after the tools, said once they worked.
    var held: [String] = []
    /// What the tools did: "copied 3 words".
    private(set) var did: [String] = []
    private(set) var found: [String] = []
    /// A place that was not there: the Brain hears why.
    private(set) var missing: String?
    /// Beluga says this line.
    var failed: String?
    /// A tool that could not be read.
    var unreadable: String?
    private(set) var lastTrace = ""

    nonisolated init() {}

    var didNothing: Bool { did.isEmpty && found.isEmpty && missing == nil && failed == nil }
    var usedTools: Bool { !didNothing || unreadable != nil }
    /// The first failure stops the rest.
    var hasStopped: Bool { missing != nil || failed != nil || unreadable != nil }

    /// What the Brain needs to hear before it can finish, if anything.
    var noteForBrain: String? {
        guard missing != nil || !found.isEmpty else { return nil }
        // Steps already done are named, so it does not do them again.
        let done = missing != nil && !did.isEmpty ? ["done: " + did.joined(separator: ", ") + ". But " + (missing ?? "")] : [missing].compactMap { $0 }
        return (found + done).joined(separator: "\n")
    }

    mutating func run(_ call: ToolCall, with turn: ToolTurn) async {
        do {
            switch try await turn.run(call) {
            case .did(let note):
                did.append(note)
                lastTrace = "✅ Done: \(note)"
            case .found(let text):
                found.append(text)
                lastTrace = "🧠 Found \(text.count) characters"
            }
        } catch StepError.notFound(let why) {
            missing = why
            lastTrace = "🤷 Not found: \(why)"
        } catch StepError.failed(let line) {
            failed = line
            lastTrace = "⚠️ \(call.tool.rawValue) failed: \(line)"
        } catch {
            failed = "Sorry, I couldn't do that."
            lastTrace = "⚠️ \(call.tool.rawValue) failed: \(error.localizedDescription)"
        }
    }
}
