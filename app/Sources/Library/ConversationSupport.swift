import Foundation

// MARK: - Pause Timings

/// How long a silence counts as a short pause (ask the emotion model) or a
/// long silence (end the turn as a backup). `longSilence` nil: pauses never
/// end the turn ("Respond after pauses" is Off).
public struct PauseTimings: Equatable {
    public let shortPause: TimeInterval
    public let longSilence: TimeInterval?

    public init(shortPause: TimeInterval = 0.4, longSilence: TimeInterval?) {
        self.shortPause = shortPause
        self.longSilence = longSilence
    }

    /// "Respond after pauses" choices in seconds; 0 is Off (the default).
    public static let pauseChoices = [0, 4, 8, 12]

    /// Timings for a "Respond after pauses" choice. 0 or less is Off.
    public static func afterPause(seconds: Int) -> PauseTimings {
        PauseTimings(longSilence: seconds > 0 ? TimeInterval(seconds) : nil)
    }

    /// "Off" or "4 sec".
    public static func pauseLabel(seconds: Int) -> String {
        seconds > 0 ? "\(seconds) sec" : "Off"
    }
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

    public init(threshold: Float = 0.015, timings: PauseTimings = .afterPause(seconds: 0)) {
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
        public let user: String
        public let assistant: String
    }

    /// How many exchanges the Brain sees (Dave, 2026-12-13: "last few turns").
    /// Dave (2026-12-14): keep the context until a break, unless it gets
    /// huge. Cached history is nearly free; only a trim re-reads it.
    public static let maxExchanges = 16
    /// When there are more than `maxExchanges`, the oldest are dropped down
    /// to this many at once. Dropping one a turn would change the start of
    /// the history every turn and break llama.cpp's prompt cache.
    public static let trimTo = 8
    /// How long they are kept after listening stops.
    public static let keepFor: TimeInterval = 120

    public private(set) var exchanges: [Exchange] = []
    private var stoppedAt: Date?

    public init() {}

    public mutating func add(user: String, assistant: String) {
        let user = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let assistant = assistant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !assistant.isEmpty else { return }
        exchanges.append(Exchange(user: user, assistant: assistant))
        if exchanges.count > Self.maxExchanges {
            exchanges.removeFirst(exchanges.count - Self.trimTo)
        }
    }

    public mutating func stoppedListening(at date: Date = Date()) {
        stoppedAt = date
    }

    /// At the start of a conversation: forget everything if listening
    /// stopped more than `keepFor` ago.
    public mutating func forgetIfStale(at date: Date = Date()) {
        if let stoppedAt, date.timeIntervalSince(stoppedAt) > Self.keepFor {
            exchanges = []
        }
        stoppedAt = nil
    }
}
