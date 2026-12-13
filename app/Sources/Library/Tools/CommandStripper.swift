import Foundation

// MARK: - Command stripper

/// Removes the command words from what the user said, so "Meeting moved to
/// Thursday, copy all of this by the way, bring the slides" copies
/// "Meeting moved to Thursday, bring the slides". Keeps the user's own
/// capitals and punctuation for the rest.
public enum CommandStripper {
    /// Linking words removed with a command when they sit right next to it.
    static let linkingBefore: [[String]] = [["and"], ["so"], ["okay"], ["ok"], ["please"], ["oh"], ["also"]]
    static let linkingAfter: [[String]] = [["by", "the", "way"], ["please"], ["for", "me"], ["thanks"], ["thank", "you"]]

    /// A word in the original text with its range.
    struct Token {
        let word: String
        let range: Range<String.Index>
    }

    static func tokens(_ text: String) -> [Token] {
        var result: [Token] = []
        var start: String.Index?
        var index = text.startIndex
        func isWordCharacter(_ character: Character) -> Bool {
            character.isLetter || character.isNumber || character == "'" || character == "’"
        }
        while index < text.endIndex {
            if isWordCharacter(text[index]) {
                if start == nil { start = index }
            } else if let wordStart = start {
                result.append(Token(word: normalise(text[wordStart..<index]), range: wordStart..<index))
                start = nil
            }
            index = text.index(after: index)
        }
        if let wordStart = start {
            result.append(Token(word: normalise(text[wordStart..<text.endIndex]), range: wordStart..<text.endIndex))
        }
        return result
    }

    static func normalise(_ word: Substring) -> String {
        word.lowercased().replacingOccurrences(of: "’", with: "'")
    }

    /// The text without `command`. nil if the command words are not in it.
    public static func strip(_ command: String, from text: String) -> String? {
        let target = spokenWords(command)
        let words = tokens(text)
        guard !target.isEmpty, words.count >= target.count else { return nil }
        // The last match: commands are usually at the end ("…copy all of that").
        var found: Int?
        for index in 0...(words.count - target.count) where words[index..<index + target.count].map(\.word) == target {
            found = index
        }
        guard var first = found else { return nil }
        var last = first + target.count - 1
        for linking in linkingBefore where first >= linking.count {
            if words[(first - linking.count)..<first].map(\.word) == linking { first -= linking.count; break }
        }
        for linking in linkingAfter where last + linking.count < words.count {
            if words[(last + 1)...(last + linking.count)].map(\.word) == linking { last += linking.count; break }
        }
        var result = text
        result.replaceSubrange(words[first].range.lowerBound..<words[last].range.upperBound, with: "")
        return tidy(result)
    }

    /// The note after a dictation start: everything after the start
    /// command (and any wake word or filler before it), without an end
    /// phrase.
    public static func note(from text: String, start command: String, end: String? = nil) -> String {
        let target = spokenWords(command)
        let words = tokens(text)
        var body = text
        if let index = CommandMatcher.find(target, in: words.map(\.word)) {
            body = String(text[words[index + target.count - 1].range.upperBound...])
        }
        if let end {
            let endWords = spokenWords(end)
            let bodyWords = tokens(body)
            if bodyWords.count >= endWords.count, bodyWords.suffix(endWords.count).map(\.word) == endWords {
                body = String(body[..<bodyWords[bodyWords.count - endWords.count].range.lowerBound])
            }
        }
        return tidy(body)
    }

    /// Cleans the gaps left by a removed command: doubled spaces, a space
    /// before punctuation, punctuation at the start, a lower-case first letter.
    public static func tidy(_ text: String) -> String {
        var result = text
        while result.contains("  ") { result = result.replacingOccurrences(of: "  ", with: " ") }
        for mark in [",", ".", "?", "!", ";", ":"] {
            result = result.replacingOccurrences(of: " \(mark)", with: mark)
        }
        result = result.replacingOccurrences(of: ",,", with: ",")
        result = result.replacingOccurrences(of: ",.", with: ".")
        result = result.replacingOccurrences(of: ".,", with: ".")
        result = result.replacingOccurrences(of: "..", with: ".")
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = result.first, ",.?!;:-—".contains(first) {
            result.removeFirst()
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        while let last = result.last, ",;:-—".contains(last) {
            result.removeLast()
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let first = result.first, first.isLowercase {
            result = first.uppercased() + result.dropFirst()
        }
        return result
    }
}
