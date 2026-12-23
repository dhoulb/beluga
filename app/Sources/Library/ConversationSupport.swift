import Foundation

// MARK: - Pause Timings

/// How long a silence counts as a short pause (the Brain checks if the turn is over) or a
/// long silence (end the turn as a backup). `longSilence` nil: pauses never
/// end the turn ("Respond after pauses" is Off).
public struct PauseTimings: Equatable {
    public let shortPause: TimeInterval
    public let longSilence: TimeInterval?

    public init(shortPause: TimeInterval = 0.4, longSilence: TimeInterval?) {
        self.shortPause = shortPause
        self.longSilence = longSilence
    }

    /// The timings for a conversation: a micro pause, and no silence that
    /// ends a turn by itself. (Dave, 2026-12-14: "Respond after pauses" made
    /// you sit waiting for the robot, and a forced end cut people off. The
    /// Brain alone decides, on the pause checks.)
    public static let automatic = PauseTimings(longSilence: nil)

    /// Seconds of silence at which the Brain is asked while words wait for
    /// an answer: the micro pause, then backing off, then every minute, with
    /// no end (Dave, 2026-12-14). New words start over.
    public static func checkTimes(after count: Int) -> TimeInterval {
        let start: [TimeInterval] = [0.4, 2, 5, 10, 20, 40]
        return count < start.count ? start[count] : start.last! + Double(count - start.count + 1) * 60
    }

    /// The tag after the words: "<pause 0.4s>", "<pause 5s>". One tag, last,
    /// so the words before it stay in the prompt cache.
    public static func tag(seconds: TimeInterval) -> String {
        let text = seconds < 1 ? String(format: "%.1f", seconds) : String(Int(seconds.rounded()))
        return "<pause \(text)s>"
    }

    /// The tag, then how to wait. Said here and not in the system prompt: there
    /// it made replies to finished turns worse (golden suite, 2026-12-23).
    public static func note(seconds: TimeInterval) -> String {
        let tag = Self.tag(seconds: seconds)
        return tag + "\n" + ToolPrompts.code(#"silent for \#(tag.dropFirst(7).dropLast()). Cut off in the middle of a sentence, or still thinking out loud: {"kind":"wait","say":"👀"}, with an emoji that fits. A whole question, request or statement: reply to it now, as usual."#)
    }

    /// The Settings description of "Respond automatically".
    public static let respondDescription = "On each micro pause (0.4 s), the Brain decides whether you've finished: a question (\u{201C}What fruit has its seeds on the outside?\u{201D}) or a request (\u{201C}Tell me how to prepare an avocado\u{201D}). While you're quiet it checks again now and then, so take your time: it never cuts you off."
}

// MARK: - Pause Detector

/// Turns a stream of audio levels into speech and pause events.
///
/// Pure logic (no audio APIs), so it can be unit tested. Feed it one level
/// per audio buffer with a monotonic time.
public final class PauseDetector {
    public enum Event: Equatable {
        /// Voice started after a silence.
        case speechStarted
        /// Silence reached `timings.shortPause` after speech.
        case shortPause
        /// Silence reached `timings.longSilence` after speech.
        case longSilence
    }

    /// Level (RMS, 0…1) at or above which a buffer counts as voice.
    public var threshold: Float
    public var timings: PauseTimings
    /// Silence shorter than this does not end a stretch of speech, so small
    /// dips between words do not fire `speechStarted` again.
    public var speechGap: TimeInterval = 0.15

    /// True once any speech was heard since the last `reset()`.
    public private(set) var heardSpeech = false

    private var isSpeaking = false
    private var lastVoiceTime: TimeInterval?
    private var firedShort = false
    private var firedLong = false

    public init(threshold: Float = 0.015, timings: PauseTimings = .automatic) {
        self.threshold = threshold
        self.timings = timings
    }

    public func reset() {
        heardSpeech = false
        isSpeaking = false
        lastVoiceTime = nil
        firedShort = false
        firedLong = false
    }

    /// Processes one level sample. Returns at most one event.
    public func process(level: Float, at time: TimeInterval) -> Event? {
        if level >= threshold {
            lastVoiceTime = time
            if !isSpeaking {
                isSpeaking = true
                heardSpeech = true
                firedShort = false
                firedLong = false
                return .speechStarted
            }
            return nil
        }

        guard heardSpeech, let lastVoiceTime else { return nil }
        let silence = time - lastVoiceTime
        if silence >= speechGap {
            isSpeaking = false
        }
        if !firedLong, let longSilence = timings.longSilence, silence >= longSilence {
            firedLong = true
            firedShort = true
            return .longSilence
        }
        if !firedShort && silence >= timings.shortPause {
            firedShort = true
            return .shortPause
        }
        return nil
    }
}

// MARK: - Sentence Splitter

/// Collects streamed text and returns complete sentences, so speech can
/// start before the whole answer has arrived.
public struct SentenceSplitter {
    private var buffer = ""
    private var sentFirst = false
    /// The first piece may end at a comma, semicolon, colon or dash once it
    /// has this many words, so Beluga starts speaking sooner.
    public static let firstClauseWords = 4

    public init() {}

    /// Adds text and returns any sentences it completed. A sentence ends at
    /// a newline, or at `.`, `!` or `?` followed by whitespace (so "3.5"
    /// does not split). The very first piece can also end at a clause break
    /// (see `firstClauseWords`).
    public mutating func append(_ text: String) -> [String] {
        buffer += text
        var sentences: [String] = []
        var start = buffer.startIndex
        var index = buffer.startIndex
        while index < buffer.endIndex {
            let character = buffer[index]
            let next = buffer.index(after: index)
            var cut = false
            if character == "\n" {
                cut = true
            } else if ".!?".contains(character), next < buffer.endIndex, buffer[next].isWhitespace {
                cut = true
            } else if !sentFirst, sentences.isEmpty, ",;:—".contains(character),
                      next < buffer.endIndex, buffer[next].isWhitespace,
                      buffer[start..<index].split(whereSeparator: \.isWhitespace).count >= Self.firstClauseWords {
                cut = true
            }
            if cut {
                let sentence = buffer[start..<next].trimmingCharacters(in: .whitespacesAndNewlines)
                if !sentence.isEmpty {
                    sentences.append(sentence)
                    sentFirst = true
                }
                start = next
            }
            index = next
        }
        buffer = String(buffer[start...])
        return sentences
    }

    /// Returns whatever text is left (the last sentence), then clears it.
    public mutating func flush() -> String? {
        let rest = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        buffer = ""
        return rest.isEmpty ? nil : rest
    }
}

// MARK: - Overlay State

/// How the emoji in the notch overlay moves.
public enum OverlayMotion: Equatable {
    /// Slow pulse.
    case listening
    /// Pops in, then pulses slowly.
    case reaction
    /// Faster pulse.
    case thinking
    /// Gentle pulse while Beluga speaks.
    case speaking
    /// No pulse; shown briefly before the overlay hides.
    case error
}

/// What the notch overlay shows.
public struct OverlayState: Equatable {
    public var isVisible: Bool
    public var emoji: String
    public var motion: OverlayMotion
    /// Increases for each new reaction, so the view can play the pop.
    public var popCount: Int

    public init(isVisible: Bool, emoji: String, motion: OverlayMotion, popCount: Int) {
        self.isVisible = isVisible
        self.emoji = emoji
        self.motion = motion
        self.popCount = popCount
    }

    public static let hidden = OverlayState(isVisible: false, emoji: OverlayEmoji.listening, motion: .listening, popCount: 0)
}

// MARK: - Conversation memory

/// The earlier exchanges the Brain sees, so "What about Germany?" works
/// after "What's the capital of France?". Keeps the last `maxExchanges`, and
/// forgets them `keepFor` after listening stops: a new start within that
/// time carries on. Only in memory, so Quit forgets everything.
public struct ConversationMemory {
    public struct Exchange: Equatable {
        /// What the user said, and what Beluga said back.
        public let words: String
        public let spoken: String
        /// The messages as the Brain got and wrote them (Now line, tools,
        /// notes from code), so they are still in the prompt cache.
        public var messages: [[String: String]]

        public init(words: String, spoken: String, messages: [[String: String]]) {
            self.words = words
            self.spoken = spoken
            self.messages = messages
        }
    }

    /// A note from code longer than this many characters (a page, the
    /// clipboard) is cut in the history: its answer is there.
    static let longestNote = 600

    /// Dave (2026-12-14): keep the context until a break, unless it gets
    /// huge. What counts is its length in tokens, not the number of turns.
    /// Measured on Dave's Mac (Gemma 4 E4B): cached history answers in under
    /// 100 ms up to 4,000 tokens; history the runner has not seen costs about
    /// 1 ms a token. So the history is cut in one block (the cache breaks
    /// once, not every turn) and then pre-warmed in the background.
    ///
    /// How long the background pre-warm after a trim may take. The trim size
    /// comes from this and the Mac's own speed (`PromptSpeed`).
    public static let warmUpBudget: Double = 2000
    /// Trim sizes in tokens, whatever the Mac's speed.
    public static let trimRange = 500...4000

    /// The history is trimmed when it passes `limit` tokens, down to
    /// `trimTo`. On a Mac that reads 1 token a millisecond: 4,000, then 2,000.
    public static func limits(msPerToken: Double) -> (limit: Int, trimTo: Int) {
        let raw = warmUpBudget / max(msPerToken, 0.01)
        let trimTo = min(max(Int(raw), trimRange.lowerBound), trimRange.upperBound)
        return (trimTo * 2, trimTo)
    }

    /// Estimated tokens of a text. English is about 3.85 bytes a token;
    /// 3.5 leaves a margin, and emoji and other languages count high, which
    /// is the safe side. Plus a few tokens for the message markers.
    public static func tokens(in text: String) -> Int {
        Int((Double(text.utf8.count) / 3.5).rounded(.up)) + 4
    }

    /// How long they are kept after listening stops, by default. Settings
    /// can change it ("Remember conversation", `memoryChoices`).
    public static let keepFor: TimeInterval = 120
    /// "Remember conversation" choices in minutes (Dave, 2026-12-14: 2 by
    /// default, up to 60).
    /// 0 is Off: each start of listening begins a new conversation.
    public static let memoryChoices = [0, 1, 2, 5, 10, 15, 30, 60]

    /// "Off", "2 min", "1 hour".
    public static func memoryLabel(minutes: Int) -> String {
        minutes == 0 ? "Off" : minutes == 60 ? "1 hour" : "\(minutes) min"
    }

    public private(set) var exchanges: [Exchange] = []
    private var stoppedAt: Date?

    public init() {}

    /// Every message, oldest first.
    public var messages: [[String: String]] { exchanges.flatMap(\.messages) }

    /// Estimated tokens of all exchanges.
    public var tokenCount: Int {
        messages.reduce(0) { $0 + Self.tokens(in: $1["content"] ?? "") }
    }

    /// Adds an exchange. Returns true if the history was trimmed, so the
    /// caller can pre-warm the new start of it.
    @discardableResult
    public mutating func add(_ exchange: Exchange, msPerToken: Double = PromptSpeed.defaultMsPerToken) -> Bool {
        var exchange = exchange
        exchange.messages = exchange.messages.map { message in
            guard message["role"] == "user", let text = message["content"], text.hasPrefix("(Code:"), text.count > Self.longestNote else { return message }
            return ["role": "user", "content": text.prefix(Self.longestNote) + "…)"]
        }
        exchanges.append(exchange)
        let limits = Self.limits(msPerToken: msPerToken)
        guard tokenCount > limits.limit else { return false }
        while exchanges.count > 1, tokenCount > limits.trimTo {
            exchanges.removeFirst()
        }
        return true
    }

    public mutating func stoppedListening(at date: Date = Date()) {
        stoppedAt = date
    }

    /// At the start of a conversation: forget everything if listening
    /// stopped more than `keepFor` ago.
    public mutating func forgetIfStale(at date: Date = Date(), keepFor: TimeInterval = Self.keepFor) {
        if let stoppedAt, date.timeIntervalSince(stoppedAt) > keepFor {
            exchanges = []
        }
        stoppedAt = nil
    }
}

// MARK: - Prompt speed

/// How fast this Mac reads a prompt the runner has not cached, learned from
/// llama.cpp's timings (Ollama gives none, so the default stays). Slower
/// Macs trim the history sooner.
public final class PromptSpeed {
    public static let shared = PromptSpeed()
    /// Measured on Dave's Mac (M-series, Gemma 4 E4B), 2026-12-14.
    public static let defaultMsPerToken: Double = 1
    /// Prompts shorter than this give noisy timings.
    static let minimumTokens = 200

    private let lock = NSLock()
    private var value: Double?

    public init() {}

    /// Milliseconds a token, or the default before any measurement.
    public var msPerToken: Double {
        lock.lock(); defer { lock.unlock() }
        return value ?? Self.defaultMsPerToken
    }

    /// Adds one measurement. The first one replaces the default; later ones
    /// are averaged in, so one slow call does not swing it.
    public func record(_ timing: PromptTiming) {
        guard timing.tokens >= Self.minimumTokens, timing.milliseconds > 0 else { return }
        let sample = timing.milliseconds / Double(timing.tokens)
        lock.lock(); defer { lock.unlock() }
        value = value.map { $0 * 0.5 + sample * 0.5 } ?? sample
    }
}

// MARK: - Pause words and emoji

/// Small word and emoji helpers for pauses and reactions.
public enum PauseWords {
    /// Shown when a reaction is not one emoji.
    public static let fallbackEmoji = OverlayEmoji.listening

    /// Words that leave a sentence hanging ("So I was thinking about").
    /// Only used to time a note's pause, never to change a model's decision.
    static let hangingWords: Set<String> = [
        "about", "its", "it's", "to", "and", "so", "but", "or", "because", "the", "a", "an", "of",
        "um", "uh", "erm", "like", "with", "for", "my", "your", "our", "their", "is", "was", "are",
        "that", "if", "when", "then", "i", "in", "on", "at", "from", "by", "into", "than", "as"
    ]

    /// True if a character is an emoji (not a digit, '#' or '*').
    static func isEmoji(_ character: Character) -> Bool {
        guard let first = character.unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation || (first.properties.isEmoji && first.value > 0x238C)
    }

    /// Splits a spoken line into its words and its emoji, so the emoji can
    /// be shown instead of read out. Spaces left around them are tidied.
    public static func splitEmoji(_ text: String) -> (text: String, emoji: [String]) {
        var words = ""
        var emoji: [String] = []
        for character in text {
            if isEmoji(character) {
                emoji.append(String(character) == "🤔" ? OverlayEmoji.thinking : String(character))
            } else {
                words.append(character)
            }
        }
        guard !emoji.isEmpty else { return (text, []) }
        let tidy = words.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            .replacingOccurrences(of: " .", with: ".").replacingOccurrences(of: " ,", with: ",")
        return (tidy, emoji)
    }

    /// True if a line has nothing to say: empty, or only "…" or dots.
    public static func isSilent(_ text: String) -> Bool {
        text.allSatisfy { $0.isWhitespace || $0 == "." || $0 == "…" }
    }

    /// Returns the value if it is exactly one emoji, else the fallback.
    /// 🤔 is never shown: thinking is always 💭.
    public static func sanitizeEmoji(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 1, let first = trimmed.unicodeScalars.first else {
            return fallbackEmoji
        }
        if trimmed == "🤔" {
            return OverlayEmoji.thinking
        }
        // Digits, '#' and '*' have the emoji property too; exclude plain
        // ASCII and other low code points.
        let isEmoji = first.properties.isEmojiPresentation
            || (first.properties.isEmoji && first.value > 0x238C)
        return isEmoji ? trimmed : fallbackEmoji
    }
}

// MARK: - Barge-in

/// What a short burst of speech heard while Beluga speaks means (Dave,
/// 2026-12-14). Only with echo cancellation on: without it the microphone
/// hears Beluga's own voice, so only the hotkey cuts in. Never a false cut:
/// a word Beluga is saying in this answer never counts, and a stop word
/// counts only as a short utterance on its own.
public enum BargeIn: Equatable {
    /// "Stop", "enough": stop speaking.
    case stop
    /// The wake word, or a dictation start ("copy this…"): stop speaking
    /// and listen, keeping the words heard.
    case listen

    /// Stop phrases, the whole utterance after the wake word and fillers.
    static let stopPhrases: [[String]] = [
        ["stop"], ["enough"], ["shush"], ["quiet"], ["be", "quiet"], ["stop", "talking"], ["stop", "it"],
        ["ok", "stop"], ["okay", "stop"], ["that's", "enough"], ["thats", "enough"], ["stop", "stop"]
    ]

    /// Longest burst (seconds) that is checked for a stop word.
    public static let maxStopSeconds: TimeInterval = 2

    /// nil unless `heard` clearly asks to cut in. `speaking`: what Beluga
    /// says in this answer, so its own words heard back never count.
    public static func decide(heard: String, speaking: String, wakeWord: String, seconds: TimeInterval) -> BargeIn? {
        let words = spokenWords(heard)
        guard !words.isEmpty else { return nil }
        let own = Set(spokenWords(speaking))
        let names = WakeWord.words(in: wakeWord)
        // The wake word as a call ("Beluga, …"), when Beluga is not saying it.
        if own.isDisjoint(with: names), WakeWord.matchesAnywhere(heard, wakeWord: wakeWord) {
            return .listen
        }
        // "Copy this…", "take a note…" at the start.
        if let note = CommandMatcher.dictationStart(in: heard, names: [wakeWord]),
           own.isDisjoint(with: words.dropLast(note.count)) {
            return .listen
        }
        guard seconds <= maxStopSeconds else { return nil }
        let rest = Array(words.dropFirst(CommandMatcher.leadingSkip(words, names: [wakeWord])))
        guard stopPhrases.contains(rest), own.isDisjoint(with: rest) else { return nil }
        return .stop
    }
}
