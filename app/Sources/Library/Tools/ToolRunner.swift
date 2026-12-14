import Foundation

// MARK: - Turn plan

/// What to do at the end of a turn, decided by code from the final words.
public enum TurnPlan: Equatable {
    /// A normal Brain answer. `hint`: the words mention a tool, so the Brain
    /// gets the short tool hint.
    case answer(hint: Bool)
    /// A dictated note: copy it (and clean it up for `.cleanUp`), or type it
    /// at the cursor (`.write`, and `.note` when a text field has focus).
    case note(NoteKind, text: String)
    /// "…copy all of that": copy from this turn or the last answer.
    case copyBack(source: TextSource, text: String)
    /// "Stop listening".
    case stop
    /// "Press enter".
    case keys([KeyChord])
    /// "Set a timer for 5 minutes", "cancel my alarm", "how long is left?".
    case timer(TimerCommand)
    /// "Stop" while a timer rings.
    case dismissTimers
    /// "What was I saying about blueberries?": code searches History and the
    /// Brain answers from the hits.
    case recall(query: String)

    /// A short name for the live log in History.
    public var traceName: String {
        switch self {
        case .answer: return "answer"
        case .note(let kind, _): return "dictated note (\(kind))"
        case .copyBack(let source, _): return "copy back (\(source.rawValue))"
        case .stop: return "stop listening"
        case .keys(let chords): return "keys " + chords.map(\.name).joined(separator: ", ")
        case .timer: return "timer"
        case .dismissTimers: return "stop the ringing timer"
        case .recall(let query): return "history search for \"\(query)\""
        }
    }

    /// A note, unless it opens with an instruction ("copy this in all caps:
    /// …"): then the Brain makes the text, with the tool hint.
    static func notePlan(_ kind: NoteKind, command: String, text: String) -> TurnPlan {
        let end = CommandMatcher.dictationEnd(in: text)
        let note = CommandStripper.note(from: text, start: command, end: end)
        if CommandMatcher.noteIsInstruction(note) { return .answer(hint: true) }
        return .note(kind, text: note)
    }

    /// Decides the plan for the final words of a turn. `dictation`: the turn
    /// was already a note (from a pause). `lastAnswer`: Beluga's last answer.
    public static func decide(final text: String, dictation: (kind: NoteKind, command: String)?,
                              lastAnswer: String?, names: [String] = ["beluga"],
                              ringing: Bool = false, answering: Bool = false, now: Date = Date()) -> TurnPlan {
        if let dictation {
            return notePlan(dictation.kind, command: dictation.command, text: text)
        }
        if ringing, TimerCommands.isDismiss(text, names: names) { return .dismissTimers }
        switch CommandMatcher.match(text, names: names) {
        case .startDictation(let kind, let command):
            return notePlan(kind, command: command, text: text)
        case .copyBack(let source, let command):
            let cleaning = CommandMatcher.isCleanUpBack(command)
            let copied = source == .last ? (lastAnswer ?? "") : (CommandStripper.strip(command, from: text) ?? "")
            // "…tidy all that up and copy it": copied at once, then cleaned up.
            if cleaning { return .note(.cleanUp, text: copied) }
            return .copyBack(source: source, text: copied)
        case .stop:
            return .stop
        case .keys(let chords, _):
            return .keys(chords)
        case .none:
            // An answer to Beluga's question ("At 6 pm" after "What time?")
            // goes to the Brain, which knows what it answers.
            if let query = CommandMatcher.recallQuery(in: text) { return .recall(query: query) }
            if !answering, let command = TimerCommands.parse(text, now: now) { return .timer(command) }
            return .answer(hint: CommandMatcher.mentionsTool(text))
        }
    }
}

// MARK: - Tool runner

/// Runs tools. Only code acts: the models only suggest. Every action is
/// checked against the user's own words first.
public final class ToolRunner {
    public let clipboard: Clipboard
    public let keyboard: KeyboardActions

    public init(clipboard: Clipboard, keyboard: KeyboardActions) {
        self.clipboard = clipboard
        self.keyboard = keyboard
    }

    /// The real clipboard and keyboard.
    public static func system() -> ToolRunner {
        let clipboard = SystemClipboard()
        return ToolRunner(clipboard: clipboard, keyboard: SystemKeyboard(clipboard: clipboard))
    }

    /// Copies text. Returns the clipboard's change count, so a later
    /// clean-up only replaces it if nothing else was copied since.
    @discardableResult
    public func copy(_ text: String) -> Int {
        clipboard.write(text, transient: false)
    }

    // MARK: Validation

    /// The Brain's tool line, kept only if the user's words back it up.
    /// A model can never act on its own idea.
    public static func validate(_ call: ToolCall, transcript: String, app: FrontApp?) -> ToolCall? {
        let words = Set(spokenWords(transcript))
        let leading = spokenWords(transcript).first ?? ""
        let isQuestion = CommandMatcher.questionStarts.contains(leading) && !words.contains("please")
        switch call.tool {
        case .emoji:
            return call
        case .copy:
            guard !isQuestion else { return nil }
            let asks = !words.isDisjoint(with: ["copy", "clipboard", "note", "paste"])
            guard asks else { return nil }
            if call.source == .clip, !words.contains("clipboard") { return nil }
            return call
        case .type:
            guard !isQuestion else { return nil }
            let asks = !words.isDisjoint(with: ["type", "paste", "insert", "write", "send"])
                || transcript.lowercased().contains("write it here") || transcript.lowercased().contains("write here")
                || transcript.lowercased().contains("write it in")
            guard asks else { return nil }
            if call.source == .clip, !words.contains("clipboard") { return nil }
            return call
        case .keys:
            let chords = call.keys.compactMap(KeyChord.named)
            guard !chords.isEmpty, chords.count == call.keys.count, chords.count <= KeyChord.maxPerTurn,
                  chords.allSatisfy({ $0.isNamed(in: transcript) }) else { return nil }
            if app?.isTerminal == true, chords.count > 1 { return nil }
            return call
        case .timer:
            return TimerCommands.mentionsTimer(transcript) ? call : nil
        case .app:
            // The user must name the app and say what to do.
            guard AppTargets.isNamed(call.appName, in: transcript),
                  !words.isDisjoint(with: AppTargets.actionWords) else { return nil }
            return call
        case .go:
            guard !words.isDisjoint(with: GoTargets.goWords) else { return nil }
            if !call.appName.isEmpty, !AppTargets.isNamed(call.appName, in: transcript) { return nil }
            if !call.url.isEmpty {
                guard let url = GoTargets.link(call.url), GoTargets.linkIsNamed(url, in: transcript) else { return nil }
            }
            return call
        case .say:
            return words.isDisjoint(with: ["read", "say", "speak"]) ? nil : call
        case .find, .read:
            // Read only: they change nothing.
            return call
        case .stop:
            let text = spokenWords(transcript).joined(separator: " ")
            // The Brain decides from the context ("turn off the lights" is not
            // a stop); code only checks that the user said a stop-like word.
            let words = Set(spokenWords(transcript))
            let asks = !words.isDisjoint(with: CommandMatcher.stopWords) || text.contains("that's all")
            return asks ? call : nil
        }
    }

    /// A tool for a reply that has a text block (after "---") but no tool
    /// line: type it if the user said type/write here/insert, else copy it
    /// if they said copy. nil if the words ask for neither.
    public static func inferredCall(body: String, transcript: String) -> ToolCall? {
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let words = Set(spokenWords(transcript))
        if !words.isDisjoint(with: ["type", "insert"]) { return ToolCall(tool: .type, source: .none) }
        if !words.isDisjoint(with: ["copy", "clipboard"]) { return ToolCall(tool: .copy, source: .none) }
        return nil
    }

    /// The text to copy when the Brain wrote it as its spoken line instead of
    /// after "---": the spoken words without "Copied." and the like. The 4B
    /// Brain does not always follow the format, so code accepts both shapes.
    public static func textFromSpoken(_ spoken: String) -> String {
        let confirmations: Set<String> = ["copied", "done", "typed", "sent", "here you go", "ok", "okay", "edited",
                                          "copied to your clipboard", "copied it", "all done"]
        var sentences = spoken.components(separatedBy: CharacterSet(charactersIn: ".!\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        while let last = sentences.last, confirmations.contains(spokenWords(last).joined(separator: " ")) { sentences.removeLast() }
        while let first = sentences.first, confirmations.contains(spokenWords(first).joined(separator: " ")) { sentences.removeFirst() }
        guard !sentences.isEmpty else { return "" }
        // Put the original punctuation back by cutting the original text.
        guard let start = spoken.range(of: sentences.first!), let end = spoken.range(of: sentences.last!, options: .backwards) else {
            return sentences.joined(separator: ". ")
        }
        var text = String(spoken[start.lowerBound..<end.upperBound])
        if let mark = spoken[end.upperBound...].first, ".!".contains(mark) { text.append(mark) }
        return text
    }

    // MARK: Notes for the Brain

    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    /// "copied 42 words to the clipboard".
    public static func copiedNote(_ text: String, cleaning: Bool = false) -> String {
        let count = wordCount(text)
        let words = count == 1 ? "1 word" : "\(count) words"
        return cleaning ? "copied \(words) to the clipboard and is cleaning them up" : "copied \(words) to the clipboard"
    }

    /// A key chord's spoken name for notes ("Return", "Command A").
    static func describe(_ chords: [KeyChord]) -> String {
        chords.map { chord in
            switch chord.name {
            case "cmd+a": return "Command A"
            case "cmd+z": return "Command Z"
            case "cmd+return": return "Command Return"
            default: return chord.name.capitalized
            }
        }.joined(separator: ", ")
    }
}
