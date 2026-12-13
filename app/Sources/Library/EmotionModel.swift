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
    /// Setting value meaning "pick a small installed model automatically".
    public static let automaticID = "Automatic"
    /// Setting value meaning "no emotion model" (silence timeout only).
    public static let offID = "Off"

    /// Automatic picks the first installed match, in this order.
    public static let automaticCandidates = ["gemma3:1b", "gemma3:270m", "qwen3.5:0.8b", "granite4:1b"]

    /// Emoji used when the model returns something that is not one emoji.
    public static let fallbackEmoji = OverlayEmoji.thinking

    /// Resolves the emotion model setting to an installed Ollama model name.
    /// Returns `nil` when the emotion model is off or nothing suitable is
    /// installed.
    public static func resolve(setting: String, installed: [String]) -> String? {
        switch setting {
        case offID:
            return nil
        case automaticID:
            for candidate in automaticCandidates {
                if let match = installed.first(where: { $0 == candidate || $0.hasPrefix(candidate + "-") }) {
                    return match
                }
            }
            return nil
        default:
            return installed.contains(setting) ? setting : nil
        }
    }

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
