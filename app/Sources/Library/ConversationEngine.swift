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
    /// The situation line (`Situation`) before the words each turn.
    /// `situation.enabled` in the defaults turns it off, for A/B tests.
    public var situation = true

    /// With the wake word and "Respond after pauses" Off, this much silence
    /// ends a turn, so a wake word conversation always ends turns by itself:
    /// 2 s alone, 4 s as a backup to the Brain's pause checks.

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
    /// A Brain answer started on the last short pause (see `checkPause`).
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
    /// This turn's situation line and when it was read (`takeSituation`).
    private var turnSituation = ""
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
    private var answerTask: Task<Void, Never>?

    /// The current turn is a note (dictation mode), with its start command.
    private var dictation: (kind: NoteKind, command: String)?
    /// The app in front when the turn started: typing and keys go only there.
    private var frontApp: FrontApp?
    /// Runs tools: clipboard, typing, keys. Only code acts.
    public var tools: ToolRunner = .system()
    /// A step of the turn for the live log in History ("👀 Brain waits
    /// <pause> in 0.23 s"). Called on the main queue.
    /// `listening`: the turn's words are not final yet.
    public var onTrace: ((_ step: String, _ listening: Bool) -> Void)?
    /// The steps of demo turns, which stay out of History (`--demo-test`).
    public var onScriptedTrace: ((String) -> Void)?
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
    /// The most "more" steps in one answer.
    static let maxSteps = 4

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
            let prompt = await MainActor.run { self.configProvider().mainPrompt }
            Task.detached(priority: .userInitiated) {
                await stack.warmUp(mainPrompt: prompt)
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
    /// turn plan, tools, Brain, voice. Returns what Beluga heard.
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
        if live { try? await Task.sleep(nanoseconds: 1_500_000_000) }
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
            self.isScripted = !live
            self.stopAfterAnswer = true
            self.dictation = nil
            self.frontApp = FrontApp.current() ?? self.frontApp
            self.generation += 1
            self.turnEndedAt = Date()
            self.heardText = question
            if live {
                self.onHeard?(question)
                self.onTrace?("📝 Heard: \"\(question)\"", false)
            }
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
        dictation = nil
        frontApp = FrontApp.current() ?? frontApp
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

    /// The situation line for this turn (`Situation`), with a new line
    /// after it, or "". Taken once when the turn starts (again on the first
    /// words if the turn waited over 20 s), never per pause, and put before
    /// the words: `takeSituation` pre-warms history plus the line, so the
    /// line is already cached when the words arrive (Dave, 2026-12-14).
    var situationPrefix: String { turnSituation.isEmpty ? "" : turnSituation + "\n" }

    /// Reads the facts for this turn and pre-warms them. Main thread.
    func takeSituation() {
        guard config.situation else {
            turnSituation = ""
            return
        }
        let started = Date()
        let app = FrontApp.current()
        // Only a word count, never the text: the Brain reads it with a tool.
        var clipboardWords: Int?
        if case .text(let clip) = tools.clipboard.readText() { clipboardWords = ToolRunner.wordCount(clip) }
        turnSituation = Situation.text(now: Date(), appName: app?.name, window: Situation.windowTitle(of: app),
                                       selected: Situation.hasSelection(), clipboardWords: clipboardWords,
                                       timers: timers?.summary() ?? "")
        situationAt = Date()
        latencyLog.log("Situation read in \(Date().timeIntervalSince(started) * 1000, format: .fixed(precision: 0)) ms")
        guard let stack else { return }
        let messages = Self.brainMessages(question: turnSituation, history: memory.exchanges)
        let system = config.mainPrompt
        Task.detached(priority: .utility) {
            _ = try? await stack.client.warm(model: stack.brain, messages: messages, system: system)
        }
    }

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

    /// On a pause, the Brain gets the words so far and a tag with the
    /// silence so far ("<pause 5s>", Dave 2026-12-14). Each check adds only
    /// a few tokens to cached text. It either waits (a line "… 👀": the emoji
    /// shows as a reaction and the turn goes on) or starts its answer, which
    /// ends the turn and is used as the answer if the words are the same.
    /// The history and the words are cached, so each check costs only the
    /// new tokens (measured 2026-12-14: decision in about 230 ms, better
    /// than the emotion model it replaced: 9 of 10 against 4 of 10).
    private func checkPause(count: Int = 0) {
        dropDraft()
        guard config.checksPauses, let stack, dictation == nil,
              stack.listening == .mac || transcriptIsCurrent else { return }
        let words = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        let marker = PauseTimings.tag(seconds: PauseTimings.checkTimes(after: count))
        let messages = Self.brainMessages(question: situationPrefix + words + " " + marker, history: memory.exchanges)
        let turnGeneration = generation
        let asked = Date()
        var made: AnswerDraft?
        let check = AnswerDraft(
            question: words,
            source: stack.client.streamChat(model: stack.brain, messages: messages, system: config.mainPrompt, grammar: ToolPrompts.grammar)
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
/// `onStart` says once how the reply starts: a wait line ("… 👀") or an
/// answer (anything else, a tool line too).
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
                        // A wait line is the whole reply.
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

    /// How a reply starts, once that is clear: "…" (or "...") then an
    /// optional emoji on the first line is a wait; anything else is an
    /// answer. nil while it is not clear yet.
    static func start(of head: String, finished: Bool) -> Start? {
        let text = head.drop { $0.isWhitespace }
        guard let first = text.first else { return finished ? .wait(emoji: "") : nil }
        if first == "{" {
            // The JSON reply: {"wait":"👀"} waits; "do" or "say" answers.
            guard let key = BrainStreamParser.firstKey(String(text)) else { return finished ? .wait(emoji: "") : nil }
            guard key == "wait" else { return .answer }
            var reader = ReplyJSON()
            for char in text {
                if case .wait(let emoji) = reader.feed(char) { return .wait(emoji: emoji) }
            }
            return finished ? .wait(emoji: "") : nil
        }
        guard first == "…" || first == "." else { return .answer }
        guard finished || text.contains("\n") else { return nil }
        let line = text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        let rest = line.drop { $0 == "…" || $0 == "." || $0.isWhitespace }
        let emoji = rest.isEmpty ? "" : PauseWords.sanitizeEmoji(String(rest))
        return .wait(emoji: emoji)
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
        // tool line and the text, and code follows it. Code never changes
        // what the Brain wrote. Only the hotkey acts with no model.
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
            } else if let entry = await followUpEntry(for: question) {
                // "A bit more formal": change the last thing Beluga did.
                draft = nil
                againEntry = entry
                brainQuestion = question + "\n" + ActionLog.hint(entry)
            } else if let note = await clipboardNote(for: question) {
                draft = nil
                brainQuestion = question + "\n" + note
            } else if let note = ToolPrompts.copyHint(Set(spokenWords(question))) {
                draft = nil
                brainQuestion = question + "\n" + note
            }
        case .timer(let command):
            draft = nil
            brainQuestion = question + "\n" + (await timerHint(command))
        case .dismissTimers:
            draft = nil
            brainQuestion = question + "\n" + ToolPrompts.hint("a timer is ringing.")
        case .answerTime(let date):
            draft = nil
            let seconds = max(1, Int(date.timeIntervalSinceNow.rounded()))
            let when = "the time said is \(TimerCommands.clockText(date)), in \(TimerCommands.remaining(until: date))"
            if let tool = ToolPrompts.clockTool(date, label: nil) {
                brainQuestion = question + "\n" + ToolPrompts.hint("\(when): \(tool) with a label for what it is for.")
            } else {
                brainQuestion = question + "\n" + ToolPrompts.hint("\(when) (\"in\":\(seconds)).")
            }
        case .recall(let query):
            // Read only: code searches, the Brain answers from the hits.
            draft = nil
            await MainActor.run { self.onEmoji?(OverlayEmoji.lookup, .thinking) }
            var find = ToolCall(tool: .history)
            find.query = query
            let found = await lookup(find)
            brainQuestion = question + "\n\n" + found
        case .note(let kind, let text):
            draft = nil
            // "Take a note" writes into the focused text field if there is one.
            let writes = kind == .write || kind == .send || (kind == .note && tools.keyboard.focusTakesText())
            let sends = writes && (kind == .send || CommandMatcher.endsWithSend(question))
            brainQuestion = question + "\n" + ToolPrompts.noteHint(text, type: writes, send: sends, cleanUp: kind == .cleanUp)
        case .copyBack(let source, let text):
            draft = nil
            brainQuestion = question + "\n" + ToolPrompts.copyBackHint(text, last: source == .last)
        case .stop:
            draft = nil
            brainQuestion = question + "\n" + ToolPrompts.hint(#"this may mean stop listening: {"do":{"t":"stop"},"say":"Bye. 👋"}."#)
        case .keys(let chords):
            draft = nil
            brainQuestion = question + "\n" + ToolPrompts.keysHint(chords.map(\.name))
        }
        // Running timers are facts the Brain may need ("how long is left?").
        if case .timer = plan {} else {
            let list = await MainActor.run { self.timers?.summary() ?? "" }
            if !list.isEmpty {
                draft = nil
                brainQuestion += "\n" + ToolPrompts.hint("timers now: \(list).")
            }
        }
        if draft == nil { early?.cancel() }
        if brainQuestion != question {
            trace("🧩 Code's note to the Brain: " + brainQuestion.dropFirst(question.count).trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            trace("🧩 Code's plan: \(plan.traceName)")
        }

        brainQuestion = await MainActor.run { self.situationPrefix } + brainQuestion
        var messages = Self.brainMessages(question: brainQuestion, history: history)
        var pieces = draft?.stream ?? stack.client.streamChat(model: stack.brain, messages: messages, system: system, grammar: ToolPrompts.answerGrammar)
        var parser = BrainStreamParser()
        var lookups = 0
        var spokenBefore = ""
        var call: ToolCall?
        var badTool: String?
        var retried = false
        var steps = 0
        var stepNotes = ""

        func handle(_ events: [BrainEvent]) async {
            for event in events {
                switch event {
                case .speak(let sentences):
                    await MainActor.run { self.speak(sentences, generation: turnGeneration) }
                case .tool(let suggested):
                    // Once a turn. Only keys are checked (`ToolRunner.validate`).
                    guard call == nil else {
                        trace("🚫 Second tool line in one reply, not run: \(suggested.summary)")
                        continue
                    }
                    guard let checked = ToolRunner.validate(suggested, app: app, words: question) else {
                        latencyLog.log("Tool line refused")
                        trace("🚫 Brain tool refused (keys not allowed here, or not named): \(suggested.summary)")
                        continue
                    }
                    trace("🔧 Brain tool: \(checked.summary)")
                    // Any tool line can carry an emoji ("e"): the reply for
                    // typing and going somewhere, or a reaction.
                    if !checked.emoji.isEmpty {
                        let emoji = PauseWords.sanitizeEmoji(checked.emoji)
                        await MainActor.run { self.onEmoji?(emoji, .reaction) }
                    }
                    if checked.tool != .emoji { call = checked }
                case .text:
                    break
                case .badTool(let line):
                    latencyLog.log("Tool line could not be read")
                    trace("⚠️ Brain tool line could not be read: \(line)")
                    badTool = line
                }
            }
        }

        do {
            while true {
                var raw = ""
                for try await piece in pieces {
                    if Task.isCancelled { return }
                    raw += piece
                    await handle(parser.append(piece))
                }
                await handle(parser.finish())
                if Task.isCancelled { return }
                // The Brain's reply word for word, so History shows what it
                // really wrote when something goes wrong.
                trace("🧾 Brain wrote: " + raw.trimmingCharacters(in: .whitespacesAndNewlines))
                // A tool line that could not be read, and nothing else: ask
                // once more, saying so. Nothing of it was spoken.
                // A reply with nothing in it (a "wait" where no grammar
                // forbids one, as on Ollama): ask once more, saying the user
                // has finished.
                let silent = (spokenBefore + parser.spokenText).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if call == nil, !retried, silent, badTool != nil || raw.contains("\"wait\"") || raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    retried = true
                    let bad = badTool ?? raw
                    let note = badTool != nil ? "That tool line could not be read. Write it in one of the shapes given, or answer in words"
                                              : "The user has finished speaking. Answer now"
                    badTool = nil
                    trace("🔁 Asking the Brain again")
                    messages.append(["role": "assistant", "content": bad])
                    messages.append(["role": "user", "content": "(" + note + ": " + question + ")"])
                    pieces = stack.client.streamChat(model: stack.brain, messages: messages, system: system, grammar: ToolPrompts.answerGrammar)
                    parser = BrainStreamParser()
                    continue
                }
                // One step of several: code runs it now, then the Brain
                // writes the next step from the result.
                if let step = call, step.more, !step.tool.isLookup, steps < Self.maxSteps {
                    steps += 1
                    call = nil
                    let outcome = await runBrainTool(step, body: step.text.isEmpty ? parser.bodyText : step.text, question: question,
                                                     replaceBox: thisContext?.kind == .box, this: thisContext, again: againEntry, app: app, stack: stack)
                    if outcome.note == nil, let line = outcome.line {
                        trace("⚠️ \(step.tool.rawValue) failed: \(line)")
                        await MainActor.run { if !self.isScripted { self.onToolFailed?(line) } }
                        await MainActor.run { self.speak([line], generation: turnGeneration) }
                        spokenBefore += line + " "
                        break
                    }
                    let done = outcome.note ?? "(done)"
                    trace("🪜 Step \(steps): \(step.summary) \(done)")
                    if !stepNotes.isEmpty { stepNotes += " " }
                    stepNotes += done
                    messages.append(["role": "assistant", "content": #"{"do":"# + step.lookupLine + #","say":""}"#])
                    messages.append(["role": "user", "content": done + "\n(Write the next step, or reply if that was the last: " + question + ")"])
                    pieces = stack.client.streamChat(model: stack.brain, messages: messages, system: system, grammar: ToolPrompts.answerGrammar)
                    parser = BrainStreamParser()
                    badTool = nil
                    continue
                }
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
                messages.append(["role": "assistant", "content": #"{"do":"# + lookupCall.lookupLine + #","say":""}"#])
                messages.append(["role": "user", "content": found + "\n(Now answer from this, with no more lookups: " + question + ")"])
                pieces = stack.client.streamChat(model: stack.brain, messages: messages, system: system, grammar: ToolPrompts.answerGrammar)
                parser = BrainStreamParser()
                badTool = nil
            }
            if call?.tool.isLookup == true { call = nil }

            var spoken = (spokenBefore + parser.spokenText).trimmingCharacters(in: .whitespacesAndNewlines)
            if let call {
                let body = call.text.isEmpty ? parser.bodyText : call.text
                let outcome = await runBrainTool(call, body: body, question: question,
                                                 replaceBox: thisContext?.kind == .box, this: thisContext, again: againEntry, app: app, stack: stack)
                // No note means the tool did nothing: show why, not only say it.
                if outcome.note == nil, let line = outcome.line {
                    trace("⚠️ \(call.tool.rawValue) failed: \(line)")
                    await MainActor.run { if !self.isScripted { self.onToolFailed?(line) } }
                }
                if let line = outcome.line {
                    await MainActor.run { self.speak([line], generation: turnGeneration) }
                    spoken += (spoken.isEmpty ? "" : " ") + line
                }
                historyNote = outcome.note
                trace("✅ Done: " + (outcome.note ?? outcome.line ?? call.tool.rawValue))
            } else if badTool != nil, spoken.isEmpty {
                trace("⚠️ The Brain's tool line could not be read")
                let line = "Sorry, I couldn't do that."
                await MainActor.run { self.speak([line], generation: turnGeneration) }
                spoken = line
            }

            if !stepNotes.isEmpty { historyNote = stepNotes + (historyNote.map { " " + $0 } ?? "") }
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
        case .history:
            let entries = await MainActor.run { self.historyProvider?() ?? [] }
            let found = HistorySearch.results(for: call.query, in: entries)
            return found.isEmpty ? "(Nothing in past conversations about \"\(call.query)\".)" : "Past conversations:\n" + found
        case .read where call.source == .clip:
            // A step that needs the clipboard ("copy this, then…").
            switch await MainActor.run(body: { self.tools.clipboard.readText() }) {
            case .text(let clip):
                if clip.count > 4_000 { return "Clipboard (start):\n" + String(clip.prefix(4_000)) }
                return "Clipboard:\n" + clip
            case .empty: return "(The clipboard is empty.)"
            case .concealed: return "(That clipboard item is private.)"
            case .tooLarge: return "(The clipboard is too long to read.)"
            }
        case .read where call.source == .this:
            // What is on screen: the selection, the page, the window.
            return await MainActor.run { () -> String in
                guard let found = self.context.read(app: self.frontApp) else { return "(Nothing on screen to read.)" }
                self.trace("👉 \"This\" is \(found.label)")
                guard found.text.count > BlobStore.threshold else { return "\(found.label.prefix(1).uppercased() + found.label.dropFirst()):\n" + found.text }
                let number = self.blobs.add(found.text, source: found.label)
                if found.paths.isEmpty, !self.isScripted { self.onAttachment?(false, found.label, found.text) }
                let card = self.blobs.blob(number).map(BlobStore.card) ?? "#\(number)"
                return "(Text card \(card).) Its start:\n" + BlobStore.slice(found.text, query: "", part: "start", count: nil)
            }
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
            // An answer that was only an emoji ("✍️") is nothing to point at.
            if found == nil, let last = self.lastAnswerProvider?() ?? self.lastAssistant,
               !PauseWords.splitEmoji(last).text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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

    /// When the words mention the clipboard ("what I copied"): a card for
    /// long text, else a hint that names the clipboard as the source, so the
    /// Brain uses "s":"clip" and not the turn's words (Dave, 2026-12-14:
    /// "type what I copied in French" typed nothing).
    private func clipboardNote(for question: String) async -> String? {
        let words = Set(spokenWords(question))
        guard !words.isDisjoint(with: ["clipboard", "copied", "pasted"]) else { return nil }
        let tools = self.tools
        guard case .text(let text) = await MainActor.run(body: { tools.clipboard.readText() }) else { return nil }
        guard text.count > BlobStore.threshold else {
            return ToolPrompts.clipHint(words: ToolRunner.wordCount(text), verb: ToolPrompts.clipVerb(words))
        }
        return await MainActor.run { () -> String? in
            let number = self.blobs.add(text, source: "clipboard")
            if !self.isScripted { self.onAttachment?(false, "clipboard", text) }
            return self.blobs.blob(number).map { ToolPrompts.cardHint(BlobStore.card($0), number: number) }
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
                let when = "at \(TimerCommands.clockText(request.fireDate)), in \(TimerCommands.remaining(until: request.fireDate))"
                let a = request.kind == .alarm ? "an" : "a"
                // A clock time gets its "at" tool line; a duration only its
                // seconds (the full line made Gemma skip "do", 2026-12-14).
                if request.isClock, let tool = ToolPrompts.clockTool(request.fireDate, label: request.label) {
                    return ToolPrompts.hint("\(a) \(request.kind.rawValue) \"\(request.label)\" \(when): \(tool). \(existing)")
                }
                return ToolPrompts.hint("\(a) \(request.kind.rawValue) \"\(request.label)\" \(when) (\"in\":\(seconds)). \(existing)")
            case .cancel:
                return ToolPrompts.hint(existing)
            case .list:
                return ToolPrompts.hint(existing)
            }
        }
    }

    /// Runs a tool the Brain asked for, after its reply has streamed.
    /// Returns a line to speak only when something went wrong, and a note
    /// for History.
    private func runBrainTool(_ call: ToolCall, body: String, question: String, replaceBox: Bool = false,
                              this: ThisContext? = nil, again: ActionLog.Entry? = nil, app: FrontApp?,
                              stack: ModelStack) async -> (line: String?, note: String?) {
        let tools = self.tools
        switch call.tool {
        case .emoji, .history, .read:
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
            await MainActor.run { self.onEmoji?(Self.doneEmoji(call), .reaction) }
            return (nil, "(pressed \(ToolRunner.describe(chords)))")
        case .copy, .type:
            var text: String
            switch call.source {
            case .turn:
                // The Brain's own text wins: "s" left out (it means "turn")
                // with "w" set typed nothing before (History, 2026-12-14).
                text = !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? body
                    : CommandStripper.strip(call.command, from: question) ?? ""
            case .last:
                text = await MainActor.run { self.lastAnswerProvider?() ?? self.lastAssistant ?? "" }
            case .clip:
                switch await MainActor.run(body: { tools.clipboard.readText() }) {
                case .text(let clip): text = clip
                case .empty: return ("The clipboard is empty.", nil)
                case .concealed: return ("That clipboard item is private, so I left it alone.", nil)
                case .tooLarge: return ("That clipboard item is too long for me.", nil)
                }
            case .this:
                let found = ToolRunner.thisText(tool: call.tool, body: body, this: this)
                guard let thisText = found.text else { return (found.refusal ?? "Nothing is selected.", nil) }
                text = thisText
            case .none:
                text = body
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // "c" is a change to make ("in French"); "x" is how to type:
            // "send" (then return), "replace" (over "this"), "again". An
            // older reply put the change in "x".
            let mode = call.change.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            let modes = ["send", "replace", "again", "clear"]
            let change = !call.edit.isEmpty ? call.edit.trimmingCharacters(in: .whitespacesAndNewlines)
                : modes.contains(mode) ? "" : call.change.trimmingCharacters(in: .whitespacesAndNewlines)
            if call.source != .none, !change.isEmpty, !text.isEmpty {
                // Clipboard text is untrusted: it goes to a call with no
                // tools, and its reply is never parsed or spoken.
                text = await Self.change(text, instruction: change, stack: stack) ?? text
            }
            // "Clear it": select the box (or the selection stays), then delete.
            if call.tool == .type, mode == "clear" {
                if let block = tools.keyboard.check(app) { return (Self.sentence(block.note), nil) }
                if this?.kind != .selection {
                    let context = self.context
                    let selected = await MainActor.run { context.selectAllInFocus() }
                    if !selected, let all = KeyChord.named("cmd+a") { await tools.keyboard.press([all]) }
                }
                if let delete = KeyChord.named("delete") { await tools.keyboard.press([delete]) }
                await MainActor.run { self.onEmoji?(Self.doneEmoji(call), .reaction) }
                return (nil, "(cleared)")
            }
            guard !text.isEmpty else {
                switch call.source {
                case .turn: return ("I didn't hear any words to \(call.tool == .type ? "type" : "copy").", nil)
                case .last: return ("There's no answer to copy yet.", nil)
                default: return ("The Brain sent no text to \(call.tool == .type ? "type" : "copy").", nil)
                }
            }
            let result = text
            if call.tool == .type, let reason = ToolRunner.copyInsteadOfTyping(result, inTerminal: app?.isTerminal == true) {
                await MainActor.run {
                    let count = tools.copy(result)
                    self.actions.add(ActionLog.Entry(kind: .copied, text: result, date: Date(), changeCount: count))
                }
                return (reason, "(\(ToolRunner.copiedNote(result)) instead of typing)")
            }
            if call.tool == .type {
                // No copy fallback: the user fixes the cause (such as Accessibility).
                if let block = tools.keyboard.check(app) { return (Self.sentence(block.note), nil) }
                // "Make this nicer" with no selection: replace the whole box.
                if replaceBox, mode == "replace" || call.source == .this {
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
                let send = mode == "send" && KeyChord.userAsksToSend(question) && app?.isTerminal != true && tools.keyboard.check(app) == nil
                if send, let enter = KeyChord.named("return") { await tools.keyboard.press([enter]) }
                await MainActor.run { self.onEmoji?(Self.doneEmoji(call), .reaction) }
                return (nil, "(\(send ? "typed and sent" : "typed") \(ToolRunner.wordCount(result)) words)")
            }
            await MainActor.run {
                let count = tools.copy(result)
                self.actions.add(ActionLog.Entry(kind: .copied, text: result, date: Date(), changeCount: count))
                self.onEmoji?(Self.doneEmoji(call), .reaction)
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
            await MainActor.run { self.onEmoji?(Self.doneEmoji(call), .reaction) }
            return (nil, "(opened in \(name))")
        }
        guard !text.isEmpty else { return ("There was nothing to write.", nil) }
        guard await AppLauncher.open(url, files: []) else { return ("I couldn't open \(name).", nil) }
        let front = await MainActor.run { FrontApp.current() }
        if tools.keyboard.check(front) == nil, tools.keyboard.focusTakesText() {
            _ = await tools.keyboard.insert(text)
            let send = action == .send && KeyChord.userAsksToSend(question) && front?.isTerminal != true && tools.keyboard.check(front) == nil
            if send, let enter = KeyChord.named("return") { await tools.keyboard.press([enter]) }
            await MainActor.run { self.onEmoji?(Self.doneEmoji(call), .reaction) }
            return (nil, "(\(send ? "typed and sent" : "typed") \(ToolRunner.wordCount(text)) words in \(name))")
        }
        await MainActor.run {
            _ = tools.copy(text)
            self.onEmoji?(Self.doneEmoji(call), .reaction)
        }
        return ("\(name) has no text box ready, so I copied it. Paste it in.", "(copied for \(name))")
    }

    /// The emoji to show when a tool is done: the Brain's own ("e"), else ✅.
    static func doneEmoji(_ call: ToolCall) -> String {
        call.emoji.isEmpty ? OverlayEmoji.done : PauseWords.sanitizeEmoji(call.emoji)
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
