import Foundation

// MARK: - Words

/// Splits text into lower-case words, keeping apostrophes ("that's").
func spokenWords(_ text: String) -> [String] {
    text.lowercased()
        .replacingOccurrences(of: "’", with: "'")
        .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
        .map(String.init)
}

// MARK: - Code intents

/// What a dictated note is for.
public enum NoteKind: Equatable {
    /// Copy the words as they are.
    case copy
    /// Tidy the words, then copy.
    case cleanUp
    /// "Write this…", "type this…": type the words at the cursor.
    case write
    /// "Take a note…": type at the cursor if a text field has focus, else copy.
    case note
    /// "Send this…": type at the cursor, then press return.
    case send
}

/// Where a copy takes its text from.
public enum TextSource: String, Equatable {
    /// What the user said this turn, without the command words.
    case turn
    /// Beluga's last answer.
    case last
    /// The clipboard.
    case clip
    /// "This": the selection, text box, Finder file or terminal code found.
    case this
    /// Nothing: the Brain writes new text.
    case none
}

/// A command that code recognises with no model.
public enum CodeIntent: Equatable {
    case none
    /// "Copy this…", "take a note…": the words after it are a note.
    case startDictation(NoteKind, command: String)
    /// "…copy all of that": copy what came before the command.
    case copyBack(source: TextSource, command: String)
    /// "Stop listening".
    case stop(command: String)
    /// "Press enter".
    case keys([KeyChord], command: String)
}

// MARK: - Command matcher

/// Finds tool commands in a transcript with plain rules (under 1 ms), so the
/// common commands need no model, and dictation starts before the turn
/// rules can mistake "copy this" for a request.
public enum CommandMatcher {
    /// Phrases that start a note. The words after them are the note.
    /// Longest first, so "can you copy this to my clipboard" wins over "copy this".
    static let dictationStarts: [(phrase: String, kind: NoteKind)] = [
        ("clean this up and copy it to my clipboard", .cleanUp),
        ("clean this up and copy it", .cleanUp),
        ("clean this up and copy", .cleanUp),
        ("tidy this up and copy it", .cleanUp),
        ("clean up and copy this", .cleanUp),
        ("tidy up and copy this", .cleanUp),
        ("can you copy this to my clipboard", .copy),
        ("could you copy this to my clipboard", .copy),
        ("please copy this to my clipboard", .copy),
        ("copy this to my clipboard", .copy),
        ("copy this to the clipboard", .copy),
        ("copy the following", .copy),
        ("can you copy this", .copy),
        ("could you copy this", .copy),
        ("please copy this", .copy),
        ("copy this", .copy),
        ("can you write this down", .write),
        ("can you write this", .write),
        ("can you type this", .write),
        ("could you type this", .write),
        ("please type this", .write),
        ("type the following", .write),
        ("write the following", .write),
        ("write this down", .write),
        ("write that down", .write),
        ("send a message saying", .send),
        ("send the following", .send),
        ("can you send this", .send),
        ("please send this", .send),
        ("send this", .send),
        ("type this", .write),
        ("write this", .write),
        ("can you take a note", .note),
        ("take a note", .note),
        ("make a note", .note),
        ("take this down", .note),
        ("note this down", .note),
        ("jot this down", .note),
        ("jot down", .note)
    ]

    /// Phrases that end a note when they are its last words.
    static let dictationEnds = [
        "end of note", "end note", "end copy", "that's it", "thats it", "that is it",
        "done", "and copy", "copy that", "stop dictation"
    ]

    /// "…, send it" as its own clause at the end: after punctuation or
    /// "and", "then", "now", "so", "please". Returns the words to remove,
    /// or nil. "Tell him I'll send it" is not a send.
    public static func sendPhrase(in text: String) -> String? {
        let pattern = #"(?i)(?:[,.;:!?]\s*|\b)((?:(?:and|then|now|so|please)\s+)*send (?:it|that|this)(?: now| please)?)[.!]?\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        let phrase = String(text[range])
        let before = text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        // Its own clause: punctuation before it, or a linking word in it.
        let linked = spokenWords(phrase).first != "send"
        guard linked || before.last.map({ ",.;:!?".contains($0) }) == true, !before.isEmpty else { return nil }
        return phrase
    }

    /// True if the turn ends with a "send it" clause.
    public static func endsWithSend(_ text: String) -> Bool {
        sendPhrase(in: text) != nil
    }

    /// Openings that make a "note" an instruction for the Brain, not words
    /// to copy as said: "copy this in all caps: …", "type this as a list…".
    static let noteInstructions = [
        "in all caps", "in all capitals", "in capitals", "in caps", "in uppercase", "in upper case", "in lowercase",
        "in lower case", "in french", "in spanish", "in german", "in italian", "in greek", "in english",
        "as a list", "as bullet points", "as bullets", "as a table", "as an email", "as a message", "as a poem",
        "but in", "but make", "but with", "and make it", "and make that", "translated", "formatted",
        "more politely", "politely", "nicely", "properly"
    ]

    /// True if a note opens with an instruction, so the Brain makes the text.
    public static func noteIsInstruction(_ note: String) -> Bool {
        let words = spokenWords(note)
        return noteInstructions.contains { Array(words.prefix(spokenWords($0).count)) == spokenWords($0) }
    }

    /// Phrases at the end of a turn that copy what came before.
    static let copyBacks: [(phrase: String, source: TextSource)] = [
        ("copy your last answer to my clipboard", .last),
        ("copy your last answer", .last),
        ("copy your answer", .last),
        ("copy what you said", .last),
        ("copy all of that to my clipboard", .turn),
        ("copy all that to my clipboard", .turn),
        ("copy that to my clipboard", .turn),
        ("copy that to the clipboard", .turn),
        ("copy it to my clipboard", .turn),
        ("copy all of that", .turn),
        ("copy all that", .turn),
        ("copy everything i said", .turn),
        ("copy it", .turn)
    ]

    /// Clean-up phrases just before a copy back ("…tidy all that up and copy
    /// it to my clipboard"): the text is cleaned up, then copied.
    static let cleanUpBacks = [
        "tidy all of that up", "tidy all that up", "tidy that up", "tidy it up", "tidy this up", "tidy up",
        "clean all of that up", "clean all that up", "clean that up", "clean it up", "clean this up", "clean up",
        "format it nicely", "format that nicely", "format all that nicely"
    ]

    /// True if a copy-back command starts with a clean-up phrase.
    public static func isCleanUpBack(_ command: String) -> Bool {
        let words = Array(spokenWords(command).drop(while: politeWords.contains))
        return cleanUpBacks.contains { Array(words.prefix(spokenWords($0).count)) == spokenWords($0) }
    }

    /// Openings that ask about an earlier conversation; the words after them
    /// are what to search for.
    static let recallStarts = [
        "what was i saying about", "what was i just saying about", "what did i say about", "what did i just say about",
        "what did we say about", "what were we saying about", "what were we talking about", "what did i tell you about",
        "remind me what i said about", "what did you say about", "what was that about",
    ]

    /// The search words of "what was I saying about blueberries?", or nil.
    public static func recallQuery(in text: String) -> String? {
        let words = spokenWords(text)
        let rest = Array(words.dropFirst(leadingSkip(words, names: ["beluga"])))
        for phrase in recallStarts {
            let target = spokenWords(phrase)
            if let index = find(target, in: rest), index <= 2 {
                let query = rest.dropFirst(index + target.count).filter { !["earlier", "before", "again"].contains($0) }
                if !query.isEmpty { return query.joined(separator: " ") }
            }
        }
        return nil
    }

    /// Phrases that stop listening when they are the whole turn, or end it.
    static let stops = [
        "stop listening", "end listening", "you can stop listening", "that's all thanks",
        "that's all thank you", "thats all thanks", "goodbye beluga", "bye beluga"
    ]

    /// Words the Brain's stop tool needs in the user's words. The Brain
    /// decides from the context whether they mean "stop listening".
    static let stopWords: Set<String> = ["stop", "off", "bye", "goodbye", "listening", "quiet", "sleep", "mute", "enough"]

    /// Short stops that count only as the whole turn (after the wake word and
    /// polite words), so "turn off the lights" or a note that ends in "off"
    /// never stops listening.
    static let aloneStops = [
        "off", "turn off", "switch off", "turn yourself off", "switch yourself off"
    ]

    /// Words that make a tool request possible, so the Brain gets the short
    /// tool hint. Turns without them carry no tool text at all.
    static let toolWords: Set<String> = ["copy", "copied", "clipboard", "paste", "type", "insert", "write", "press", "listening",
                                           "timer", "alarm", "remind", "reminder"]

    /// Words that may come before a dictation start ("Hey, can you just copy this…").
    static let politeWords: Set<String> = ["can", "could", "would", "you", "please", "just", "now", "and", "also", "then"]

    /// True if the transcript might ask for a tool.
    public static func mentionsTool(_ text: String) -> Bool {
        !toolWords.isDisjoint(with: spokenWords(text))
    }

    /// Words that start a question about a command ("how do I copy…"), which
    /// must never run a tool.
    static let questionStarts: Set<String> = ["how", "what", "why", "where", "when", "who", "which", "does", "do", "is", "are"]

    /// A dictation start in the first part of the turn (after any wake word
    /// or filler), not inside a question.
    public static func dictationStart(in text: String, names: [String] = ["beluga"]) -> (kind: NoteKind, command: String)? {
        let words = spokenWords(text)
        let skip = leadingSkip(words, names: names)
        let rest = Array(words.dropFirst(skip))
        if let first = rest.first, questionStarts.contains(first) { return nil }
        // The start phrase must come within the first few words ("Hey, can
        // you copy this…", "OK so take a note…").
        // The start phrase must open the turn, after only polite words, so
        // "I want to copy this file to the server" is not a note.
        for (phrase, kind) in dictationStarts {
            let target = spokenWords(phrase)
            if let index = find(target, in: rest), index <= 3, rest[..<index].allSatisfy(politeWords.contains) {
                return (kind, phrase)
            }
        }
        return nil
    }

    /// The end phrase if the note ends with one, else nil.
    public static func dictationEnd(in text: String) -> String? {
        if let send = sendPhrase(in: text) { return send }
        let words = spokenWords(text)
        for phrase in dictationEnds {
            let target = spokenWords(phrase)
            if words.count > target.count, Array(words.suffix(target.count)) == target {
                return phrase
            }
        }
        return nil
    }

    /// Plain rules for commands that code can run with no model. Checked on
    /// each pause and at the end of a turn, in normal mode.
    public static func match(_ text: String, names: [String] = ["beluga"]) -> CodeIntent {
        let words = spokenWords(text)
        let rest = Array(words.dropFirst(leadingSkip(words, names: names)))
        guard !rest.isEmpty else { return .none }
        if let start = dictationStart(in: text, names: names) {
            return .startDictation(start.kind, command: start.command)
        }
        if let first = rest.first, questionStarts.contains(first) { return .none }
        for phrase in stops {
            let target = spokenWords(phrase)
            let atEnd = rest.count > target.count && Array(rest.suffix(target.count)) == target && rest.count <= target.count + 3
            // "Don't stop listening" is not a stop.
            let negated = atEnd && ["don't", "dont", "not", "never"].contains(rest[rest.count - target.count - 1])
            if rest == target || (atEnd && !negated) {
                return .stop(command: phrase)
            }
        }
        let bare = Array(rest.drop(while: politeWords.contains))
        for phrase in aloneStops where bare == spokenWords(phrase) {
            return .stop(command: phrase)
        }
        for (phrase, source) in copyBacks {
            let target = spokenWords(phrase)
            guard rest.count >= target.count, Array(rest.suffix(target.count)) == target else { continue }
            // "Write a note to Sandra…, copy it": Beluga must write the text
            // first, so the Brain answers (with the tool hint). "Hey John, I
            // want you to write…, copy that" is the user's own words: copied.
            var before = Array(rest.dropLast(target.count))
            if asksToWrite(before) { return .none }
            var command = phrase
            // "…tidy all that up and copy it": the command grows to include the clean-up.
            if let last = before.last, ["and", "then"].contains(last) { before.removeLast() }
            if let last = before.last, ["and", "then"].contains(last) { before.removeLast() }
            for cleanUp in cleanUpBacks {
                let words = spokenWords(cleanUp)
                if before.count >= words.count, Array(before.suffix(words.count)) == words {
                    before.removeLast(words.count)
                    // "…can you tidy that up and copy it": "can you" is part of the command.
                    while let last = before.last, politeWords.contains(last) { before.removeLast() }
                    command = Array(rest.suffix(rest.count - before.count)).joined(separator: " ")
                    break
                }
            }
            // "…make that sound more polite and copy it": a change only the
            // Brain can make, so it answers (with the tool hint) and copies.
            if command == phrase, asksForChange(before) { return .none }
            // "Copy all of that" with nothing before it copies nothing this
            // turn: leave it to the Brain (it may mean the last answer).
            if source == .turn, before.isEmpty { return .copyBack(source: .last, command: command) }
            return .copyBack(source: source, command: command)
        }
        if let keys = KeyChord.spokenKeys(rest) {
            return .keys(keys.chords, command: keys.command)
        }
        return .none
    }

    /// Verbs that change text ("make that shorter", "rephrase it").
    static let changeVerbs: Set<String> = [
        "make", "rewrite", "rephrase", "reword", "shorten", "simplify", "polish", "fix", "turn", "change",
        "translate", "summarise", "summarize", "expand"
    ]

    /// True if the last few words, just before a copy back, ask to change
    /// the text: a change verb then "that", "it", "this" or "all".
    static func asksForChange(_ words: [String]) -> Bool {
        let tail = Array(words.suffix(8))
        guard tail.count >= 2 else { return false }
        for index in 0..<(tail.count - 1) where changeVerbs.contains(tail[index]) {
            if ["that", "it", "this", "all"].contains(tail[index + 1]) { return true }
        }
        return false
    }

    /// Verbs that ask Beluga to make new text.
    static let writeVerbs: Set<String> = ["write", "draft", "compose", "rewrite", "translate", "summarise", "summarize"]

    /// True if the words open with a request for Beluga to write
    /// ("can you write…", "please draft…"), after polite words only.
    static func asksToWrite(_ words: [String]) -> Bool {
        var rest = Array(words.drop(while: politeWords.contains))
        // "I want you to write…", "I'd like you to draft…": still a request
        // to Beluga. "John, I want you to…" is not (it starts with a name).
        for frame in requestFrames {
            let target = spokenWords(frame)
            if Array(rest.prefix(target.count)) == target {
                rest = Array(rest.dropFirst(target.count).drop(while: politeWords.contains))
                break
            }
        }
        guard let verb = rest.first else { return false }
        return writeVerbs.contains(verb)
    }

    /// Openings that put a request to Beluga in other words.
    static let requestFrames = [
        "i want you to", "i'd like you to", "i would like you to", "i need you to", "i want to get you to",
        "i'd love you to", "can i get you to", "could i get you to"
    ]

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
