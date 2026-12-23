import Foundation

// MARK: - Words

/// Splits text into lower-case words, keeping apostrophes ("that's").
func spokenWords(_ text: String) -> [String] {
    text.lowercased()
        .replacingOccurrences(of: "’", with: "'")
        .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
        .map(String.init)
}

// MARK: - Turn commands

/// What code hears in the words on a pause. It only decides when a turn
/// ends; the Brain decides what to do.
public enum TurnCommand: Equatable {
    case none
    /// "Copy this…", "take a note…": the user is dictating, so a question
    /// in it is not for Beluga. `hasWords`: the note itself has begun.
    case dictation(hasWords: Bool)
    /// "…copy all of that", "stop listening", "press enter": the turn is
    /// complete, with no need to ask the Brain.
    case endsTurn
}

// MARK: - Command matcher

/// Finds dictation and finished commands in a transcript with plain rules
/// (under 1 ms), so dictation starts before a pause check can mistake "copy
/// this" for a request, and a finished command is not kept waiting.
public enum CommandMatcher {
    /// Phrases that start a note. Longest first. Polite words before them
    /// ("can you", "please") are allowed by `dictationStart`.
    static let dictationStarts = [
        "clean this up and copy it to my clipboard", "clean this up and copy it", "clean this up and copy",
        "tidy this up and copy it", "clean up and copy this", "tidy up and copy this",
        "copy this to my clipboard", "copy this to the clipboard", "copy the following", "copy this",
        "type the following", "write the following", "write this down", "write that down",
        "send a message saying", "send the following", "send this", "type this", "write this",
        "take a note", "make a note", "take this down", "note this down", "jot this down", "jot down"
    ]

    /// Phrases that end a note when they are its last words.
    static let dictationEnds = [
        "end of note", "end note", "end copy", "that's it", "thats it", "that is it",
        "done", "and copy", "copy that", "stop dictation"
    ]

    /// Phrases that copy what came before, at the end of a turn.
    static let copyBacks = [
        "copy your last answer", "copy your answer", "copy what you said", "copy all of that", "copy all that",
        "copy everything i said", "copy it", "to my clipboard", "copy that to the clipboard"
    ]

    /// Phrases that stop listening when they are the whole turn, or end it.
    static let stops = [
        "stop listening", "end listening", "you can stop listening", "that's all thanks",
        "that's all thank you", "thats all thanks", "goodbye beluga", "bye beluga"
    ]

    /// Words that may come before a dictation start ("Hey, can you just copy this…").
    static let politeWords: Set<String> = ["can", "could", "would", "you", "please", "just", "now", "and", "also", "then"]

    /// Words that start a question about a command ("how do I copy…").
    static let questionStarts: Set<String> = ["how", "what", "why", "where", "when", "who", "which", "does", "do", "is", "are"]

    /// "…, send it" as its own clause at the end: after punctuation or
    /// "and", "then", "now", "so", "please". "Tell him I'll send it" is not
    /// a send.
    public static func endsWithSend(_ text: String) -> Bool {
        let pattern = #"(?i)(?:[,.;:!?]\s*|\b)((?:(?:and|then|now|so|please)\s+)*send (?:it|that|this)(?: now| please)?)[.!]?\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return false }
        let before = text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        // Its own clause: punctuation before it, or a linking word in it.
        let linked = spokenWords(String(text[range])).first != "send"
        return !before.isEmpty && (linked || before.last.map { ",.;:!?".contains($0) } == true)
    }

    /// A dictation start in the first part of the turn (after any wake word
    /// or filler), not inside a question. Returns the words after it.
    public static func dictationStart(in text: String, names: [String] = ["beluga"]) -> [String]? {
        let words = spokenWords(text)
        let rest = Array(words.dropFirst(leadingSkip(words, names: names)))
        if let first = rest.first, questionStarts.contains(first) { return nil }
        // The start phrase must open the turn, after only polite words ("can
        // you copy this…"), so "I want to copy this file to the server" is
        // not a note.
        for phrase in dictationStarts {
            let target = spokenWords(phrase)
            if let index = find(target, in: rest), index <= 3, rest[..<index].allSatisfy(politeWords.contains) {
                return Array(rest[(index + target.count)...])
            }
        }
        return nil
    }

    /// True if a note ends with an end phrase.
    public static func dictationEnds(in text: String) -> Bool {
        if endsWithSend(text) { return true }
        let words = spokenWords(text)
        return dictationEnds.contains { phrase in
            let target = spokenWords(phrase)
            return words.count > target.count && Array(words.suffix(target.count)) == target
        }
    }

    /// Checked on each pause.
    public static func match(_ text: String, names: [String] = ["beluga"]) -> TurnCommand {
        let words = spokenWords(text)
        let rest = Array(words.dropFirst(leadingSkip(words, names: names)))
        guard !rest.isEmpty else { return .none }
        if let note = dictationStart(in: text, names: names) { return .dictation(hasWords: !note.isEmpty) }
        if let first = rest.first, questionStarts.contains(first) { return .none }
        for phrase in stops {
            let target = spokenWords(phrase)
            if rest == target { return .endsTurn }
            guard rest.count > target.count, rest.count <= target.count + 3, Array(rest.suffix(target.count)) == target else { continue }
            // "Don't stop listening" is not a stop.
            if !["don't", "dont", "not", "never"].contains(rest[rest.count - target.count - 1]) { return .endsTurn }
        }
        for phrase in copyBacks {
            let target = spokenWords(phrase)
            if rest.count >= target.count, Array(rest.suffix(target.count)) == target { return .endsTurn }
        }
        return KeyChord.isSpokenCommand(rest) ? .endsTurn : .none
    }

    /// How many leading words are fillers or the wake word ("hey beluga, …").
    static func leadingSkip(_ words: [String], names: [String]) -> Int {
        let nameWords = Set(names.flatMap { WakeWord.words(in: $0) })
        var count = 0
        while count < words.count - 1,
              WakeWord.fillers.contains(words[count]) || nameWords.contains(words[count]) || ["ok", "okay", "so", "right"].contains(words[count]) {
            count += 1
        }
        return count
    }

    /// The index of `target` as a run of words in `words`, or nil.
    static func find(_ target: [String], in words: [String]) -> Int? {
        guard !target.isEmpty, words.count >= target.count else { return nil }
        for index in 0...(words.count - target.count) where Array(words[index..<index + target.count]) == target {
            return index
        }
        return nil
    }
}
