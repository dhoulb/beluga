import Foundation

// MARK: - Tool call

/// A tool the Brain asked for, from the first line of its reply:
/// `{"t":"copy","s":"turn","c":"copy all of that"}`. Short keys keep the
/// tool hint and the reply small.
public struct ToolCall: Equatable {
    public enum Tool: String {
        case copy, type, keys, stop, emoji, timer
        /// Open, write or send in a named app ("a").
        case app
        /// Go somewhere: switch to or open an app ("a"), open a link ("u"),
        /// search the web ("q"), or a new browser tab ("x":"tab").
        case go
        /// Read a text card ("b") out loud as it is: code sends it straight
        /// to the voice, never through the Brain.
        case say
        /// Lookups: code runs them and the Brain carries on with the results.
        /// `history` searches past conversations (never the web: that is `go`).
        case history, read

        public var isLookup: Bool { self == .history || self == .read }
    }

    public var tool: Tool
    /// Where the text comes from (copy and type).
    public var source: TextSource
    /// The user's command words, quoted exactly, so code can remove them.
    public var command: String
    /// How to act ("x"): "send", "replace", "again", "cancel", "tab"…; for
    /// copy and type an older form of the change ("x":"in all caps").
    public var change: String
    /// A change to make to the text ("c": "in French"), or empty.
    public var edit = ""
    /// Keys to press, by `KeyChord` name.
    public var keys: [String]
    /// An emoji to show.
    public var emoji: String
    /// Timer: seconds from now ("in"), or a clock time ("at", "15:00"), and its label.
    public var seconds: Double?
    public var at: String
    public var label: String
    /// Lookups: search words ("q"), a blob number ("b"), a part ("p":
    /// "start" or "end") and a line count ("n").
    public var query = ""
    /// App tool: the app's name ("VS Code").
    public var appName = ""
    /// Go tool: a link ("google.com").
    public var url = ""
    public var blob: Int?
    public var part = ""
    public var count: Int?
    /// A step of several ("more":true): code runs it at once and sends the
    /// result back, so the Brain can write the next step.
    public var more = false
    /// The text to copy or type ("w"). When empty, the text after `---` is used.
    public var text = ""

    public init(tool: Tool, source: TextSource = .turn, command: String = "", change: String = "", keys: [String] = [], emoji: String = "",
                seconds: Double? = nil, at: String = "", label: String = "") {
        self.seconds = seconds
        self.at = at
        self.label = label
        self.tool = tool
        self.source = source
        self.command = command
        self.change = change
        self.keys = keys
        self.emoji = emoji
    }

    /// Parses a tool line. Accepts code fences and spaces around it. nil if
    /// it is not a valid tool line.
    public static func parse(_ line: String) -> ToolCall? {
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = text.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let name = (object["t"] ?? object["tool"]) as? String,
              let tool = Tool(rawValue: name.lowercased()) else { return nil }
        let source = ((object["s"] ?? object["source"]) as? String).flatMap { TextSource(rawValue: $0.lowercased()) } ?? .turn
        let keys: [String]
        if let list = (object["k"] ?? object["keys"]) as? [String] {
            keys = list
        } else if let one = (object["k"] ?? object["keys"]) as? String {
            keys = [one]
        } else {
            keys = []
        }
        // A clock time put in "in" ("13:00") means "at".
        var seconds = (object["in"] as? NSNumber)?.doubleValue ?? (object["in"] as? String).flatMap(Double.init)
        var at = (object["at"] as? String) ?? ""
        if seconds == nil, at.isEmpty, let clock = object["in"] as? String, clock.contains(":") { at = clock }
        if seconds != nil, seconds! <= 0 { seconds = nil }
        var call = ToolCall(
            tool: tool,
            source: source,
            command: (object["command"] as? String) ?? "",
            change: ((object["x"] ?? object["change"]) as? String) ?? "",
            keys: keys,
            emoji: ((object["e"] ?? object["emoji"]) as? String) ?? "",
            seconds: seconds,
            at: at,
            label: ((object["l"] ?? object["label"]) as? String) ?? ""
        )
        call.query = ((object["q"] ?? object["query"]) as? String) ?? ""
        call.appName = ((object["a"] ?? object["app"]) as? String) ?? ""
        call.url = ((object["u"] ?? object["url"]) as? String) ?? ""
        call.blob = (object["b"] as? NSNumber)?.intValue ?? (object["b"] as? String).flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) }
        call.part = ((object["p"] ?? object["part"]) as? String)?.lowercased() ?? ""
        call.count = (object["n"] as? NSNumber)?.intValue
        call.more = (object["more"] as? Bool) ?? false
        call.text = ((object["w"] ?? object["text"]) as? String) ?? ""
        // "c" is a change to the text ("in French"); "x" says how to act.
        if let change = object["c"] as? String, !change.trimmingCharacters(in: .whitespaces).isEmpty {
            call.edit = change
        }
        return call
    }

    /// The tool line in short, for the live log: `copy s=none`.
    public var summary: String {
        var parts = [tool.rawValue]
        if [.copy, .type].contains(tool) { parts.append("s=\(source.rawValue)") }
        if !edit.isEmpty { parts.append("c=\"\(edit)\"") }
        if !change.isEmpty { parts.append("x=\(change)") }
        if !keys.isEmpty { parts.append("k=" + keys.joined(separator: "+")) }
        if !emoji.isEmpty { parts.append(emoji) }
        if let seconds { parts.append("in=\(Int(seconds)) s") }
        if !at.isEmpty { parts.append("at=\(at)") }
        if !label.isEmpty { parts.append("l=\"\(label)\"") }
        if !appName.isEmpty { parts.append("a=\(appName)") }
        if !url.isEmpty { parts.append("u=\(url)") }
        if !query.isEmpty { parts.append("q=\"\(query)\"") }
        if !text.isEmpty { parts.append("w=\(text.split(separator: " ").count) words") }
        if let blob { parts.append("b=#\(blob)") }
        if !part.isEmpty { parts.append("p=\(part)") }
        return parts.joined(separator: " ")
    }

    /// The lookup as a tool line, for the conversation sent back to the Brain.
    public var lookupLine: String {
        var object: [String: Any] = ["t": tool.rawValue]
        if !query.isEmpty { object["q"] = query }
        if let blob { object["b"] = blob }
        if !part.isEmpty { object["p"] = part }
        if let count { object["n"] = count }
        if tool == .read, source == .clip || source == .this { object["s"] = source.rawValue }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else { return "{\"t\":\"\(tool.rawValue)\"}" }
        return line
    }
}

// MARK: - Brain stream parser

/// What a piece of the Brain's reply means.
public enum BrainEvent: Equatable {
    /// Sentences to speak.
    case speak([String])
    /// The reply began with a tool line.
    case tool(ToolCall)
    /// Text after a `---` line: for the clipboard or the cursor, never spoken.
    case text(String)
    /// The reply began like a tool line but it could not be read.
    case badTool(String)
}

/// Reads the Brain's streamed reply. A normal answer goes straight to the
/// sentence splitter, so it is spoken exactly as soon as before. A reply
/// whose first character is `{` (or a code fence) is a tool reply:
///
///     {"t":"copy","s":"turn","c":"copy all of that"}
///     Copied.
///     ---
///     text for the clipboard or cursor (only for writing or changes)
///
/// The tool line and the text are never spoken.
public struct BrainStreamParser {
    private enum State { case start, answer, toolLine, spoken, text, json }
    private var reply = ReplyJSON()
    private var state = State.start
    private var buffer = ""
    private var splitter = SentenceSplitter()
    /// Everything that was (or will be) spoken, for history.
    public private(set) var spokenText = ""
    /// The text after `---`.
    public private(set) var bodyText = ""
    public init() {}

    public mutating func append(_ piece: String) -> [BrainEvent] {
        var events: [BrainEvent] = []
        var rest = piece
        while !rest.isEmpty {
            switch state {
            case .start:
                buffer += rest
                rest = ""
                let trimmed = buffer.drop { $0.isWhitespace }
                guard let first = trimmed.first else { break }
                if first == "{" {
                    // The JSON reply ({"do":…,"say":…} or {"wait":…}), or an
                    // old-style tool line ({"t":…}): the first key decides.
                    guard let key = Self.firstKey(String(trimmed)) else { break }
                    if ["say", "do", "wait"].contains(key) {
                        state = .json
                        rest = String(trimmed)
                        buffer = ""
                        break
                    }
                }
                if first == "{" || first == "`" {
                    state = .toolLine
                    rest = String(trimmed)
                    buffer = ""
                } else {
                    state = .answer
                    rest = String(trimmed)
                    buffer = ""
                }
            case .answer:
                // A model may skip the tool line but still write "---" and
                // text: that text is never spoken. A line that could still
                // become "---" is held back until it is complete.
                buffer += rest
                rest = ""
                var spoken = ""
                // A JSON line later in a reply is a tool line, never speech.
                while let newline = buffer.firstIndex(of: "\n") {
                    let line = String(buffer[...newline])
                    buffer = String(buffer[buffer.index(after: newline)...])
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed == "---" {
                        state = .text
                        rest = buffer
                        buffer = ""
                        break
                    }
                    if Self.looksLikeToolLine(trimmed) {
                        say(&spoken, into: &events)
                        if let rest = splitter.flush() { events.append(.speak([rest])) }
                        events += toolEvents(trimmed)
                        continue
                    }
                    spoken += line
                }
                if state == .answer {
                    let partial = buffer.trimmingCharacters(in: .whitespaces)
                    if partial.isEmpty || !("---".hasPrefix(partial) || partial.hasPrefix("{")) {
                        spoken += buffer
                        buffer = ""
                    }
                }
                say(&spoken, into: &events)
            case .toolLine:
                buffer += rest
                rest = ""
                // A fenced line ends at the closing fence; a plain one at the newline.
                if buffer.hasPrefix("`") {
                    let fence = buffer.components(separatedBy: "```")
                    guard fence.count >= 3 else { break }
                    let line = fence[1]
                    rest = fence.dropFirst(2).joined(separator: "```")
                    buffer = ""
                    events += toolEvents(line)
                    state = .spoken
                } else if let newline = buffer.firstIndex(of: "\n") {
                    let line = String(buffer[..<newline])
                    rest = String(buffer[buffer.index(after: newline)...])
                    buffer = ""
                    events += toolEvents(line)
                    state = .spoken
                }
            case .spoken:
                buffer += rest
                rest = ""
                while let newline = buffer.firstIndex(of: "\n") {
                    let line = String(buffer[..<newline])
                    buffer = String(buffer[buffer.index(after: newline)...])
                    if line.trimmingCharacters(in: .whitespaces) == "---" {
                        state = .text
                        rest = buffer
                        buffer = ""
                        break
                    }
                    // "✍️ --- the text" on one line: the marker still splits.
                    if let marker = line.range(of: "---") {
                        let before = line[..<marker.lowerBound].trimmingCharacters(in: .whitespaces)
                        if !before.isEmpty {
                            spokenText += (spokenText.isEmpty ? "" : " ") + before
                            events.append(.speak([before]))
                        }
                        state = .text
                        let after = line[marker.upperBound...].trimmingCharacters(in: .whitespaces)
                        rest = after + (buffer.isEmpty ? "" : "\n" + buffer)
                        buffer = ""
                        break
                    }
                    let spoken = line.trimmingCharacters(in: .whitespaces)
                    if Self.looksLikeToolLine(spoken) {
                        events += toolEvents(spoken)
                    } else if !spoken.isEmpty {
                        spokenText += (spokenText.isEmpty ? "" : " ") + spoken
                        events.append(.speak([spoken]))
                    }
                }
            case .text:
                bodyText += rest
                events.append(.text(rest))
                rest = ""
            case .json:
                events += jsonEvents(rest)
                rest = ""
            }
        }
        return events
    }

    /// The first key of a JSON object being streamed, once it is complete.
    /// A first character that is not a quote gives "".
    static func firstKey(_ text: String) -> String? {
        let afterBrace = text.dropFirst().drop { $0.isWhitespace }
        guard let quote = afterBrace.first else { return nil }
        guard quote == "\"" else { return "" }
        let keyStart = afterBrace.dropFirst()
        guard let end = keyStart.firstIndex(of: "\"") else { return nil }
        return String(keyStart[..<end])
    }

    /// Reads the JSON reply character by character: the tool object ("do")
    /// as soon as it closes, and the words ("say") as they stream, decoded.
    private mutating func jsonEvents(_ piece: String) -> [BrainEvent] {
        var events: [BrainEvent] = []
        var said = ""
        func flushSaid(_ events: inout [BrainEvent]) {
            guard !said.isEmpty else { return }
            spokenText += said
            let sentences = splitter.append(said)
            if !sentences.isEmpty { events.append(.speak(sentences)) }
            said = ""
        }
        for char in piece {
            switch reply.feed(char) {
            case .none: break
            case .said(let text): said += text
            case .tool(let line):
                flushSaid(&events)
                events.append(Self.toolEvent(line))
            case .wait(let emoji):
                flushSaid(&events)
                if !emoji.isEmpty { events.append(.speak([emoji])) }
            }
        }
        flushSaid(&events)
        return events
    }

    /// Sends answer words to the splitter.
    private mutating func say(_ spoken: inout String, into events: inout [BrainEvent]) {
        guard !spoken.isEmpty else { return }
        spokenText += spoken
        let sentences = splitter.append(spoken)
        if !sentences.isEmpty { events.append(.speak(sentences)) }
        spoken = ""
    }

    /// The end of the reply: whatever is left.
    public mutating func finish() -> [BrainEvent] {
        var events: [BrainEvent] = []
        switch state {
        case .start:
            let rest = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty { spokenText += rest; events.append(.speak([rest])) }
        case .answer:
            let last = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.looksLikeToolLine(last) {
                if let rest = splitter.flush() { events.append(.speak([rest])) }
                events += toolEvents(last)
                buffer = ""
                return events
            }
            if !buffer.isEmpty, last != "---" {
                spokenText += buffer
                _ = splitter.append(buffer)
            }
            if let rest = splitter.flush() { events.append(.speak([rest])) }
        case .toolLine:
            // A reply that is only a tool line, with no newline.
            events += toolEvents(buffer)
        case .spoken:
            let rest = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.looksLikeToolLine(rest) {
                events += toolEvents(rest)
            } else if let marker = rest.range(of: "---") {
                let before = rest[..<marker.lowerBound].trimmingCharacters(in: .whitespaces)
                if !before.isEmpty {
                    spokenText += (spokenText.isEmpty ? "" : " ") + before
                    events.append(.speak([before]))
                }
                let after = rest[marker.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                bodyText += after
                if !after.isEmpty { events.append(.text(after)) }
            } else if !rest.isEmpty {
                spokenText += (spokenText.isEmpty ? "" : " ") + rest
                events.append(.speak([rest]))
            }
        case .text:
            break
        case .json:
            if let open = reply.openTool { events.append(.badTool(open)) }
            if let rest = splitter.flush() { events.append(.speak([rest])) }
        }
        buffer = ""
        return events
    }

    /// A tool line's event. Words after the JSON on the same line
    /// (`{"t":"go","a":"Chrome"} 🌍`) are spoken as the reply.
    mutating func toolEvents(_ line: String) -> [BrainEvent] {
        let (json, after) = Self.splitToolLine(line)
        var events = [Self.toolEvent(json)]
        let words = after.trimmingCharacters(in: .whitespaces)
        if !words.isEmpty {
            spokenText += (spokenText.isEmpty ? "" : " ") + words
            events.append(.speak([words]))
        }
        return events
    }

    static func toolEvent(_ line: String) -> BrainEvent {
        if let call = ToolCall.parse(line) { return .tool(call) }
        return .badTool(line)
    }

    /// Splits `{…} words` after the JSON object's closing brace. Braces in
    /// strings are skipped. A line with no closing brace is all JSON.
    static func splitToolLine(_ line: String) -> (json: String, after: String) {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("{") else { return (text, "") }
        var depth = 0
        var inString = false
        var escaped = false
        for index in text.indices {
            let char = text[index]
            if inString {
                if escaped { escaped = false } else if char == "\\" { escaped = true } else if char == "\"" { inString = false }
                continue
            }
            if char == "\"" { inString = true } else if char == "{" { depth += 1 } else if char == "}" {
                depth -= 1
                if depth == 0 {
                    let end = text.index(after: index)
                    return (String(text[..<end]), String(text[end...]))
                }
            }
        }
        return (text, "")
    }

    /// A line that is JSON, not words: `{"t":"history","q":"tokyo"}`. It is
    /// never spoken, wherever it is in the reply.
    static func looksLikeToolLine(_ line: String) -> Bool {
        line.hasPrefix("{") && line.contains("\"")
    }
}


// MARK: - JSON reply

/// A streaming reader for the Brain's JSON reply, one character at a time:
/// `{"do":{"t":"copy",…},"say":"Copied."}` or `{"wait":"👀"}`. llama.cpp's
/// grammar (`ToolPrompts.grammar`) keeps the syntax valid; unknown keys are
/// skipped.
struct ReplyJSON {
    enum Output: Equatable {
        case said(String)
        case tool(String)
        case wait(String)
    }

    private enum Place {
        case expectKey, inKey, expectColon, expectValue
        case inSay, inWait, inTool, skipString, skipOther, afterValue, done
    }

    private var place = Place.expectKey
    private var started = false
    private var key = ""
    private var escaped = false
    private var unicode: String?
    private var highSurrogate: UInt16?
    private var depth = 0
    private var inString = false
    private var toolText = ""
    private var waitText = ""
    private var stringClosed = false

    /// A tool object that never closed, for the error log.
    var openTool: String? { place == .inTool ? toolText : nil }

    mutating func feed(_ char: Character) -> Output? {
        if !started {
            if char == "{" { started = true }
            return nil
        }
        switch place {
        case .expectKey:
            if char == "\"" { key = ""; place = .inKey }
            else if char == "}" { place = .done }
        case .inKey:
            if char == "\"" { place = .expectColon } else { key.append(char) }
        case .expectColon:
            if char == ":" { place = .expectValue }
        case .expectValue:
            if char.isWhitespace { return nil }
            switch (key, char) {
            case ("say", "\""): place = .inSay; escaped = false
            case ("wait", "\""): place = .inWait; escaped = false; waitText = ""
            case ("do", "{"): place = .inTool; toolText = "{"; depth = 1; inString = false; escaped = false
            case (_, "\""): place = .skipString; escaped = false
            default:
                place = .skipOther; depth = (char == "{" || char == "[") ? 1 : 0; inString = false; escaped = false
                if depth == 0 { place = .afterValue }
            }
        case .inSay:
            let text = decode(char)
            if stringClosed { place = .afterValue }
            if let text { return .said(text) }
        case .inWait:
            if let text = decode(char) { waitText += text }
            if stringClosed { place = .afterValue }
            if place == .afterValue { return .wait(PauseWords.sanitizeEmoji(waitText)) }
        case .inTool:
            toolText.append(char)
            if inString {
                if escaped { escaped = false } else if char == "\\" { escaped = true } else if char == "\"" { inString = false }
            } else if char == "\"" {
                inString = true
            } else if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 { place = .afterValue; return .tool(toolText) }
            }
        case .skipString:
            if escaped { escaped = false } else if char == "\\" { escaped = true } else if char == "\"" { place = .afterValue }
        case .skipOther:
            if inString {
                if escaped { escaped = false } else if char == "\\" { escaped = true } else if char == "\"" { inString = false }
            } else if char == "\"" {
                inString = true
            } else if char == "{" || char == "[" {
                depth += 1
            } else if char == "}" || char == "]" {
                depth -= 1
                if depth == 0 { place = .afterValue }
            }
        case .afterValue:
            if char == "," { place = .expectKey } else if char == "}" { place = .done }
        case .done:
            break
        }
        return nil
    }

    /// One character of a JSON string: the decoded text, or nil (inside an
    /// escape, or the closing quote, which sets `stringClosed`).
    private mutating func decode(_ char: Character) -> String? {
        stringClosed = false
        if var hex = unicode {
            hex.append(char)
            guard hex.count == 4 else { unicode = hex; return nil }
            unicode = nil
            guard let unit = UInt16(hex, radix: 16) else { return nil }
            if UTF16.isLeadSurrogate(unit) { highSurrogate = unit; return nil }
            if UTF16.isTrailSurrogate(unit), let high = highSurrogate {
                highSurrogate = nil
                return String(decoding: [high, unit], as: UTF16.self)
            }
            return String(decoding: [unit], as: UTF16.self)
        }
        if escaped {
            escaped = false
            switch char {
            case "n": return "\n"
            case "t": return " "
            case "r", "b", "f": return ""
            case "u": unicode = ""; return nil
            default: return String(char)
            }
        }
        if char == "\\" { escaped = true; return nil }
        if char == "\"" { stringClosed = true; return nil }
        return String(char)
    }
}
