import Foundation

// MARK: - Emotion Result

/// What the emotion model decided after a short pause.
public struct EmotionResult: Equatable {
    public enum Turn: String {
        /// The user is mid-thought; keep listening.
        case `continue`
        /// The user has finished; send the transcript to the main model.
        case respond
    }

    public let turn: Turn
    /// A single emoji reaction, already validated.
    public let emoji: String

    public init(turn: Turn, emoji: String) {
        self.turn = turn
        self.emoji = emoji
    }
}

// MARK: - Emotion Model

/// The small, fast model that reacts with an emoji on each short pause and
/// decides when the user has finished their turn.
public enum EmotionModel {
    /// Emoji used when the model returns something that is not one emoji.
    public static let fallbackEmoji = OverlayEmoji.thinking

    /// JSON schema passed as Ollama's `format`. Ollama constrains the reply to
    /// this shape. The emoji itself is free, so only its length is limited.
    public static var schema: [String: Any] {
        let turn: [String: Any] = ["type": "string", "enum": ["continue", "respond"]]
        let emotion: [String: Any] = ["type": "string", "minLength": 1, "maxLength": 16]
        let properties: [String: Any] = ["turn": turn, "emotion": emotion]
        return [
            "type": "object",
            "properties": properties,
            "required": ["turn", "emotion"]
        ]
    }

    // MARK: Turn rule

    /// Words that leave a sentence hanging ("So I was thinking about").
    static let hangingWords: Set<String> = [
        "about", "its", "it's", "to", "and", "so", "but", "or", "because", "the", "a", "an", "of",
        "um", "uh", "erm", "like", "with", "for", "my", "your", "our", "their", "is", "was", "are",
        "that", "if", "when", "then", "i", "in", "on", "at", "from", "by", "into", "than", "as"
    ]

    /// First words of a question or request ("What…", "Tell me…").
    static let askingWords: Set<String> = [
        "what", "what's", "whats", "how", "how's", "who", "who's", "where", "where's", "when", "why",
        "which", "can", "could", "would", "will", "should", "is", "are", "do", "does", "did",
        "tell", "give", "show", "set", "make", "play", "please", "explain", "help", "write",
        "copy", "find", "remind", "list", "describe", "translate", "summarise", "summarize"
    ]

    /// Decides whether the turn is over. A small emotion model is unreliable
    /// at this (Gemma 3 1B got 8–11 of 18 test pauses right, saying
    /// "continue" to "What fruit has its seeds on the outside"), so plain
    /// rules come first and the model decides only what they cannot:
    /// - ends on a hanging word: continue
    /// - starts like a question or request: respond
    /// - otherwise: the model's answer
    /// A leading "Beluga," or wake word ("Hey Beluga, what…") is skipped.
    public static func decideTurn(transcript: String, model: EmotionResult.Turn, names: [String] = ["beluga"]) -> EmotionResult.Turn {
        var words = transcript.lowercased()
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map(String.init)
        let nameWords = Set(names.flatMap { WakeWord.words(in: $0) })
        while let first = words.first, WakeWord.fillers.contains(first) || nameWords.contains(first), words.count > 1 {
            words.removeFirst()
        }
        guard let last = words.last, let first = words.first else { return .continue }
        if hangingWords.contains(last) { return .continue }
        if askingWords.contains(first) || (first == "so" && words.count > 1 && askingWords.contains(words[1])) {
            return .respond
        }
        return model
    }

    /// Builds the user message: the transcript so far, plus the last
    /// exchange for context.
    public static func makeUserMessage(transcript: String, lastUser: String?, lastAssistant: String?) -> String {
        var parts: [String] = []
        if let lastUser, let lastAssistant {
            parts.append("Previous exchange:\nUser: \(lastUser)\nBeluga: \(lastAssistant)")
        }
        parts.append("Live transcript so far:\n\(transcript)")
        return parts.joined(separator: "\n\n")
    }

    /// Parses the model's JSON reply. Never throws: anything unexpected
    /// becomes `continue` with the fallback emoji.
    public static func parse(_ content: String) -> EmotionResult {
        guard let data = content.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return EmotionResult(turn: .continue, emoji: fallbackEmoji)
        }
        let turn = (object["turn"] as? String).flatMap(EmotionResult.Turn.init(rawValue:)) ?? .continue
        let emoji = sanitizeEmoji(object["emotion"] as? String ?? "")
        return EmotionResult(turn: turn, emoji: emoji)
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
