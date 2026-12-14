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
    /// A time in the answer to Beluga's question ("At six pm" after
    /// "When?"): the Brain gets the time code read, and sets the timer.
    case answerTime(Date)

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
        case .answerTime: return "time in an answer"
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
            if answering, let match = TimeParser.parse(text, now: now) { return .answerTime(match.date) }
            if !answering, let command = TimerCommands.parse(text, now: now) { return .timer(command) }
            return .answer(hint: CommandMatcher.mentionsTool(text))
        }
    }
}

// MARK: - Tool runner

/// Runs tools. Only code acts, and it does what the Brain's tool line says.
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

    // MARK: Checks

    /// Code follows the Brain's tool line as written (Dave, 2026-12-14: code
    /// interprets and follows; fixes go in the prompts). It checks only what
    /// could do harm that the user can't undo: keys come from the short
    /// `KeyChord.allowed` list, at most 3 a turn and 1 in a terminal. Typing
    /// and keys also need the same front app and no secure input
    /// (`runBrainTool`), and concealed clipboard items are never read.
    /// `words`: the user's words this turn; each key must be named in them.
    public static func validate(_ call: ToolCall, app: FrontApp?, words: String? = nil) -> ToolCall? {
        guard call.tool == .keys else { return call }
        let chords = call.keys.compactMap(KeyChord.named)
        guard !chords.isEmpty, chords.count == call.keys.count, chords.count <= KeyChord.maxPerTurn else { return nil }
        if let words {
            let said = Set(spokenWords(words))
            guard chords.allSatisfy({ $0.isNamed(in: said) }) else { return nil }
        }
        if app?.isTerminal == true, chords.count > 1 { return nil }
        return call
    }

    // MARK: Typing guards

    /// The text a copy or type with `"s":"this"` uses. The Brain's own text
    /// (`"w"`) wins, as it does for `"s":"turn"`. Without it, typing over
    /// "this" only makes sense for a selection, a text box or the last
    /// answer: a window's, page's, terminal's or Finder's words are never
    /// typed (Dave, 2026-12-14: "send crack on to this" got `"w":"Krakon"`,
    /// but code typed the Claude window's 1,735 words, one line at a time).
    public static func thisText(tool: ToolCall.Tool, body: String, this: ThisContext?) -> (text: String?, refusal: String?) {
        let own = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !own.isEmpty { return (body, nil) }
        guard let this, !this.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (nil, "Nothing is selected.")
        }
        if tool == .type, ![.selection, .box, .lastAnswer].contains(this.kind) {
            return (nil, "I can only type over selected text or a text box.")
        }
        return (this.text, nil)
    }

    /// The most Beluga types in one go. Longer text is copied instead, so a
    /// runaway reply can never flood a chat box.
    public static let maxTypedCharacters = 4_000

    /// Why text should be copied instead of typed, or nil to type it: too
    /// long, or more than one line in a terminal (each line would run).
    public static func copyInsteadOfTyping(_ text: String, inTerminal: Bool) -> String? {
        if text.count > maxTypedCharacters { return "That's too long to type, so I copied it." }
        if inTerminal, text.contains(where: \.isNewline) { return "That has several lines, so I copied it instead of running them." }
        return nil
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
