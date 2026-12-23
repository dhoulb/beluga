import Foundation

// MARK: - Tool call

/// One tool the Brain asked for, an object in its reply's "do" list:
/// `{"t":"put","w":"Buy milk.","to":"clipboard"}`. docs/tools.md lists them.
public struct ToolCall: Equatable {
    public enum Tool: String {
        /// Puts words, text or files from one place into others, maybe changed.
        case put
        /// Splits text into named fields: for a form, a table or the Brain.
        case data
        /// Brings an app, window, tab or box to the front, or opens a link.
        case go
        /// Searches a website.
        case search
        /// Sends the draft in the box.
        case send
        case keys, timer, stop
        /// Lookups: code runs them and tells the Brain what it found.
        case read, history
    }

    public var tool: Tool
    /// Words the Brain wrote itself ("w"). nil when they come `from` a place.
    public var words: String?
    /// `data`: words for named boxes ("w":{"subject":"Lunch"}), in order.
    public var values: [(box: String, words: String)] = []
    public var from: [Place] = []
    public var to: [Place] = []
    /// A change to make to the text ("in French").
    public var change = ""
    /// The form it takes: "text", "json", "csv" or "tsv".
    public var form = ""
    /// `data`: names of the fields to look for, and which record.
    public var fields: [String] = []
    public var record: Int?
    /// A link to open.
    public var url = ""
    /// Search words, and the site to search ("in").
    public var query = ""
    public var site = ""
    /// Keys to press, by `KeyChord` name.
    public var keys: [String] = []
    /// Timer: how long from now in seconds ("in":"40 min"), or a clock time
    /// ("at":"18:00"), its label, and whether to cancel it instead.
    public var seconds: Double?
    public var at = ""
    public var label = ""
    public var cancels = false

    public init(_ tool: Tool) { self.tool = tool }

    public static func == (first: ToolCall, second: ToolCall) -> Bool {
        first.tool == second.tool && first.words == second.words && first.from == second.from && first.to == second.to
            && first.values.map(\.box) == second.values.map(\.box) && first.values.map(\.words) == second.values.map(\.words)
            && first.change == second.change && first.form == second.form && first.fields == second.fields
            && first.record == second.record && first.url == second.url && first.query == second.query && first.site == second.site
            && first.keys == second.keys && first.seconds == second.seconds && first.at == second.at
            && first.label == second.label && first.cancels == second.cancels
    }

    /// Looking changes nothing: the Brain gets what was found and answers.
    public var isLookup: Bool { tool == .read || tool == .history || to == [Place(.brain)] }

    /// Reads one tool object. nil if it is not one of the tools, or has
    /// nothing to act on.
    public static func parse(_ json: String) -> ToolCall? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let tool = (object["t"] as? String).flatMap({ Tool(rawValue: $0.lowercased()) }) else { return nil }
        func text(_ key: String) -> String { object[key] as? String ?? "" }
        var call = ToolCall(tool)
        call.words = object["w"] as? String
        if let boxes = object["w"] as? [String: Any] {
            // In the order they were written: JSONSerialization loses it.
            call.values = boxes.map { (box: $0.key, words: $0.value as? String ?? "\($0.value)") }
                .sorted { position(of: $0.box, in: json) < position(of: $1.box, in: json) }
        }
        call.from = Place.list(object["from"])
        call.to = Place.list(object["to"])
        call.change = text("change").trimmingCharacters(in: .whitespacesAndNewlines)
        call.form = text("as").lowercased()
        call.fields = object["fields"] as? [String] ?? []
        call.record = (object["record"] as? NSNumber)?.intValue
        call.url = text("u")
        call.query = text("q")
        call.site = text("in")
        call.keys = object["k"] as? [String] ?? (object["k"] as? String).map { [$0] } ?? []
        call.at = text("at")
        call.label = text("l").trimmingCharacters(in: .whitespacesAndNewlines)
        call.cancels = text("x").lowercased() == "cancel"
        if tool == .timer {
            call.site = ""
            call.seconds = (object["in"] as? NSNumber)?.doubleValue ?? seconds(text("in"))
        }
        switch tool {
        case .put:
            guard call.words != nil || !call.from.isEmpty, !call.to.isEmpty else { return nil }
        case .data:
            guard !call.values.isEmpty || !call.from.isEmpty, !call.to.isEmpty else { return nil }
        case .go:
            guard !call.to.isEmpty || !call.url.isEmpty || !call.from.isEmpty else { return nil }
        case .search:
            guard !call.query.isEmpty || !call.from.isEmpty else { return nil }
        case .read:
            guard !call.from.isEmpty else { return nil }
        case .timer:
            guard call.cancels || call.seconds != nil || !call.at.isEmpty else { return nil }
        case .keys:
            guard !call.keys.isEmpty else { return nil }
        case .send, .stop, .history:
            break
        }
        return call
    }

    private static func position(of key: String, in json: String) -> String.Index {
        json.range(of: "\"\(key)\"")?.lowerBound ?? json.endIndex
    }

    /// "40 min", "30 s" or "2 h" in seconds.
    static func seconds(_ text: String) -> Double? {
        let parts = text.lowercased().split(separator: " ")
        guard let first = parts.first, let number = Double(first), number > 0 else { return nil }
        switch parts.dropFirst().first?.first {
        case "h"?: return number * 3600
        case "m"?: return number * 60
        default: return number
        }
    }

    /// The tool in short, for the live log: `put 3 words → clipboard`.
    public var summary: String {
        var parts = [tool.rawValue]
        if let words { parts.append(words.isEmpty ? "nothing" : "\(words.split(whereSeparator: \.isWhitespace).count) words") }
        if !values.isEmpty { parts.append("words for " + values.map(\.box).joined(separator: ", ")) }
        if !from.isEmpty { parts.append(from.map(\.summary).joined(separator: " + ")) }
        if !fields.isEmpty { parts.append("(" + fields.joined(separator: ", ") + ")") }
        if let record { parts.append("record \(record)") }
        if !change.isEmpty { parts.append("changed \"\(change)\"") }
        if !form.isEmpty { parts.append("as \(form)") }
        if !url.isEmpty { parts.append(url) }
        if !site.isEmpty { parts.append(site) }
        if !query.isEmpty { parts.append("\"\(query)\"") }
        if !keys.isEmpty { parts.append(keys.joined(separator: ", ")) }
        if cancels { parts.append("cancel") }
        if let seconds { parts.append("in \(Int(seconds)) s") }
        if !at.isEmpty { parts.append("at \(at)") }
        if !label.isEmpty { parts.append("\"\(label)\"") }
        if !to.isEmpty { parts.append("→ " + to.map(\.summary).joined(separator: " + ")) }
        return parts.joined(separator: " ")
    }
}

// MARK: - Brain stream parser

/// What a piece of the Brain's reply means.
public enum BrainEvent: Equatable {
    /// Sentences to speak.
    case speak([String])
    /// A tool to run, in order.
    case tool(ToolCall)
    /// A tool that could not be read.
    case badTool(String)
    /// The steps the Brain listed before its tools, for the live log.
    case steps(String)
}

/// Reads the Brain's streamed reply, always one JSON object:
/// `{"kind":"act","do":[{…},{…}],"say":"✍️"}`. Each tool is an event as soon as
/// it closes, and "say" goes to the sentence splitter as it streams. A reply
/// that is not JSON (Ollama has no grammar to stop one) is spoken as it is.
public struct BrainStreamParser {
    private enum State { case start, words, json }
    private var state = State.start
    private var reply = ReplyJSON()
    private var splitter = SentenceSplitter()
    /// Everything that was (or will be) spoken, for history.
    public private(set) var spokenText = ""
    /// The reply's kind ("act", "answer", "wait"…), once read.
    public var kind: String { reply.kind }

    public init() {}

    public mutating func append(_ piece: String) -> [BrainEvent] {
        var events: [BrainEvent] = []
        var said = ""
        for char in piece {
            if state == .start {
                if char.isWhitespace { continue }
                state = char == "{" ? .json : .words
            }
            guard state == .json else { said.append(char); continue }
            switch reply.feed(char) {
            case nil, .kind?: break
            case .said(let text)?: said += text
            case .tool(let json)?: events.append(ToolCall.parse(json).map { .tool($0) } ?? .badTool(json))
            case .steps(let json)?: events.append(.steps(json))
            }
        }
        // A wait shows its emoji; the words so far are not answered.
        if !said.isEmpty {
            spokenText += said
            let sentences = splitter.append(said)
            if !sentences.isEmpty { events.append(.speak(sentences)) }
        }
        return events
    }

    /// The end of the reply: whatever is left.
    public mutating func finish() -> [BrainEvent] {
        var events: [BrainEvent] = []
        if let open = reply.openTool { events.append(.badTool(open)) }
        if let rest = splitter.flush() { events.append(.speak([rest])) }
        return events
    }
}

// MARK: - JSON reply

/// A streaming reader for the Brain's JSON reply, one character at a time.
/// llama.cpp's grammar (`BrainPrompt.grammar`) keeps the syntax valid; unknown
/// keys are skipped.
struct ReplyJSON {
    enum Output: Equatable {
        case kind(String)
        case said(String)
        case tool(String)
        case steps(String)
    }

    private enum Place {
        case expectKey, inKey, expectColon, expectValue
        case inKind, inSay, inTools, inTool, skipString, skipOther, afterValue, done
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
    private var skipped = ""
    private var stringClosed = false
    /// "do" held one object, not a list.
    private var oneTool = false
    private var word = ""
    /// The kind, once it is read whole.
    private(set) var kind = ""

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
            case ("kind", "\""): place = .inKind
            case ("say", "\""): place = .inSay; escaped = false
            case ("do", "["): place = .inTools; oneTool = false
            case ("do", "{"): beginTool(); oneTool = true
            case (_, "\""): place = .skipString; escaped = false
            default:
                place = .skipOther; depth = (char == "{" || char == "[") ? 1 : 0; inString = false; escaped = false
                skipped = String(char)
                if depth == 0 { place = .afterValue }
            }
        case .inKind:
            guard char == "\"" else { word.append(char); return nil }
            kind = word
            place = .afterValue
            return .kind(kind)
        case .inSay:
            let text = decode(char)
            if stringClosed { place = .afterValue }
            if let text { return .said(text) }
        case .inTools:
            if char == "{" { beginTool() } else if char == "]" { place = .afterValue }
        case .inTool:
            toolText.append(char)
            if nested(char) { place = oneTool ? .afterValue : .inTools; return .tool(toolText) }
        case .skipString:
            if escaped { escaped = false } else if char == "\\" { escaped = true } else if char == "\"" { place = .afterValue }
        case .skipOther:
            skipped.append(char)
            if nested(char) {
                place = .afterValue
                if key == "steps" { return .steps(skipped) }
            }
        case .afterValue:
            if char == "," { place = .expectKey } else if char == "}" { place = .done }
        case .done:
            break
        }
        return nil
    }

    private mutating func beginTool() {
        place = .inTool; toolText = "{"; depth = 1; inString = false; escaped = false
    }

    /// Follows brackets outside strings. True when the outermost one closes.
    private mutating func nested(_ char: Character) -> Bool {
        if inString {
            if escaped { escaped = false } else if char == "\\" { escaped = true } else if char == "\"" { inString = false }
        } else if char == "\"" {
            inString = true
        } else if char == "{" || char == "[" {
            depth += 1
        } else if char == "}" || char == "]" {
            depth -= 1
            return depth == 0
        }
        return false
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
