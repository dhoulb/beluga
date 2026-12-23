import Foundation

// MARK: - Tool runner

/// Runs the Brain's tools. Only code acts, and it does what the Brain wrote
/// (Dave, 2026-12-14: code interprets and follows; fixes go in the prompts).
/// It checks only what could do harm the user can't undo: keys, sending, the
/// app in front, password boxes, terminals and private clipboard items.
public final class ToolRunner {
    public let clipboard: Clipboard
    public let keyboard: KeyboardActions
    public let places: Places

    public init(clipboard: Clipboard, keyboard: KeyboardActions, places: Places) {
        self.clipboard = clipboard
        self.keyboard = keyboard
        self.places = places
    }
}

/// What the tools need from the conversation.
public struct ToolActions {
    /// Changes text as told, in a call with no tools. nil if it failed.
    public var change: (_ text: String, _ instruction: String) async -> String?
    /// Splits text into records of named fields. nil if it failed.
    public var extract: (_ text: String, _ fields: [String], _ change: String) async -> [DataRecord]?
    /// Reads text out loud.
    public var speak: (_ text: String) async -> Void
    /// Searches past conversations.
    public var history: (_ query: String) async -> String
    /// Sets, cancels or stops a timer. Returns what it did.
    public var timer: (_ call: ToolCall) async throws -> String
    /// Stops listening after this answer.
    public var stop: () async -> Void
    /// A file or long text this turn used, for History.
    public var attach: (_ content: PlaceContent) async -> Void

    public init(change: @escaping (String, String) async -> String? = { _, _ in nil },
                extract: @escaping (String, [String], String) async -> [DataRecord]? = { _, _, _ in nil },
                speak: @escaping (String) async -> Void = { _ in },
                history: @escaping (String) async -> String = { _ in "" },
                timer: @escaping (ToolCall) async throws -> String = { _ in "" },
                stop: @escaping () async -> Void = {},
                attach: @escaping (PlaceContent) async -> Void = { _ in }) {
        self.change = change
        self.extract = extract
        self.speak = speak
        self.history = history
        self.timer = timer
        self.stop = stop
        self.attach = attach
    }
}

// MARK: - One turn's tools

/// Runs the tools of one turn, in order. It remembers where the user was, so
/// after reading from somewhere else it comes back before it types.
@MainActor
public final class ToolTurn {
    public enum Outcome: Equatable {
        /// What it did, for the live log and History: "copied 3 words".
        case did(String)
        /// What a lookup found, for the Brain.
        case found(String)
    }

    private let clipboard: Clipboard
    private let keyboard: KeyboardActions
    private let places: Places
    private let actions: ToolActions
    /// The user's words this turn: sending and keys must be named in them.
    private let words: String
    /// Where the user is: typing and keys go only there. Moves when a tool
    /// goes somewhere to stay (`go`, or typing into another app).
    private var here: Bookmark
    /// Reading took Beluga somewhere else.
    private var isAway = false
    /// How long to wait for typed text to show in the box, or a sent
    /// message to leave it. Tests make it short.
    var patience: TimeInterval = 1.5

    /// `app`: the app in front when the turn started.
    public init(_ tools: ToolRunner, app: FrontApp?, words: String, actions: ToolActions) {
        clipboard = tools.clipboard
        keyboard = tools.keyboard
        places = tools.places
        self.actions = actions
        self.words = words
        here = tools.places.bookmark()
        // The app from when the user spoke: if another one is in front by
        // now, typing is refused (`KeyboardActions.check`).
        here.app = app
    }

    /// Runs one tool. Throws `StepError` if it could not.
    public func run(_ call: ToolCall) async throws -> Outcome {
        switch call.tool {
        case .put: return .did(try await put(call))
        case .data: return try await data(call)
        case .go: return .did(try await go(call))
        case .search: return .did(try await search(call))
        case .send: return .did(try await send())
        case .keys: return .did(try await press(call))
        case .timer: return .did(try await actions.timer(call))
        case .stop:
            await actions.stop()
            return .did("stopped listening")
        case .read:
            var found: [String] = []
            for place in call.from {
                let content = try await read(place)
                found.append("\(content.label): \"\(ToolText.excerpt(await text(of: content), question: words))\"")
            }
            await comeBack()
            return .found(found.joined(separator: "\n"))
        case .history:
            let query = call.query.isEmpty ? words : call.query
            let found = await actions.history(query)
            return .found(found.isEmpty ? "nothing in past conversations about \(query)." : "history: \"\(found)\"")
        }
    }

    // MARK: Put

    /// The longest text the Brain changes, in characters: about 8,000 tokens.
    static let longestChange = 30_000

    private func put(_ call: ToolCall) async throws -> String {
        var content = PlaceContent(label: "your words", text: call.words ?? "")
        if call.words == nil {
            var parts: [PlaceContent] = []
            for place in call.from { parts.append(try await read(place)) }
            content = parts[0]
            // Files stay files, unless their text is asked for, changed or
            // put together with something else.
            if parts.count > 1 || !call.change.isEmpty || call.form == "text" || content.files.isEmpty {
                var texts: [String] = []
                for part in parts { texts.append(await text(of: part)) }
                content.text = texts.joined(separator: "\n\n")
                content.files = []
            }
            if !call.change.isEmpty {
                if content.text.count > Self.longestChange {
                    // Part of a page is fine to work from, but never put part
                    // of a text back over all of it.
                    guard call.from.allSatisfy({ $0.spot == .page || $0.spot == .clipboard || !$0.file.isEmpty }) else { throw StepError.failed("That's too long for me to change.") }
                    content.text = String(content.text.prefix(Self.longestChange))
                }
                guard let changed = await actions.change(content.text, call.change) else { throw StepError.failed("I couldn't change that.") }
                content.text = changed
            }
        }
        // "box" after reading a named box means that same box.
        let named = call.from.first { !$0.box.isEmpty }
        let targets = call.to.map { $0 == Place(.box) ? named ?? $0 : $0 }
        return try await deliver(content, to: targets, inPlace: call.words?.isEmpty == true || named.map(targets.contains) == true)
    }

    /// Puts text or files in each place: the clipboard first, since it can't
    /// fail, then typing, then reading out loud.
    private func deliver(_ content: PlaceContent, to targets: [Place], inPlace: Bool = false) async throws -> String {
        var done: [String] = []
        for place in targets.sorted(by: { $0.order < $1.order }) {
            if !place.file.isEmpty {
                done.append(try save(await text(of: content), to: place))
            } else if place.isHandOver {
                done.append(try await handOver(content, to: place))
            } else if place == Place(.clipboard) {
                if content.files.isEmpty {
                    guard !content.text.isEmpty else { throw StepError.failed("There were no words to copy.") }
                    clipboard.write(content.text)
                    done.append("copied \(ToolText.words(content.text))")
                } else {
                    clipboard.write(files: content.files)
                    done.append("copied " + content.files.map(\.lastPathComponent).joined(separator: ", "))
                }
            } else if place == Place(.voice) {
                let words = await text(of: content)
                await actions.speak(words)
                done.append("read \(ToolText.words(words)) out loud")
            } else {
                done.append(try await type(await text(of: content), at: place, inPlace: inPlace))
            }
        }
        return done.joined(separator: ", ")
    }

    /// Drops the thing on an app: its own Service or opening with it, else
    /// it is typed in the app's box.
    private func handOver(_ content: PlaceContent, to place: Place) async throws -> String {
        do {
            if try await places.handOver(content, to: place.app) {
                settle()
                return "handed to \(place.app)"
            }
        } catch StepError.notFound {
            // No such app: a tab may have that name (`visit` looks).
        }
        var box = place
        box.spot = .cursor
        do {
            return try await type(await text(of: content), at: box, inPlace: false)
        } catch StepError.notFound(let why) where why.hasPrefix("no box") {
            // Never lost: the user can paste it.
            clipboard.write(await text(of: content))
            throw StepError.failed("\(place.app) has no text box ready, so I copied it. Paste it in.")
        }
    }

    /// Adds to a plain text file, or makes a new one. Never writes over one.
    private func save(_ text: String, to place: Place) throws -> String {
        guard !text.isEmpty else { throw StepError.failed("There was nothing to save.") }
        do {
            if let file = places.file(named: place.file) {
                guard place.spot == .end || place.spot == .cursor else {
                    let new = FileNames.free(near: file)
                    try text.write(to: new, atomically: true, encoding: .utf8)
                    return "saved \(new.lastPathComponent)"
                }
                guard let old = try? String(contentsOf: file, encoding: .utf8), FileNames.isPlainText(file) else {
                    throw StepError.failed("I can only add to plain text files.")
                }
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(((old.isEmpty || old.hasSuffix("\n") ? "" : "\n") + text + "\n").utf8))
                return "added \(ToolText.words(text)) to \(file.lastPathComponent)"
            }
            guard let new = FileNames.new(place.file) else { throw StepError.failed("I can only save files in your home folder.") }
            try text.write(to: new, atomically: true, encoding: .utf8)
            return "saved \(new.lastPathComponent)"
        } catch let error as StepError {
            throw error
        } catch {
            throw StepError.failed("I couldn't save that.")
        }
    }

    // MARK: Typing

    /// Types text at a place. `inPlace`: it replaces all of a named box.
    private func type(_ text: String, at place: Place, inPlace: Bool) async throws -> String {
        try await arrive(at: place)
        if place.spot == .selection || place.spot == .box || place.spot == .end {
            try check()
        }
        var text = text
        switch place.spot {
        case .selection?:
            guard (try? places.read(.selection)) != nil else { throw StepError.notFound("nothing is selected.") }
        case .box?:
            try await selectBox()
        case .end?:
            guard let box = places.focusedBox() else { throw noBox() }
            guard places.moveToEnd() else { throw StepError.failed("I couldn't type here.") }
            // A new line after a long text, a space after a short one.
            if let last = box.text?.last, !last.isWhitespace, text.first?.isWhitespace == false { text = (box.isLong ? "\n" : " ") + text }
        default:
            if place.box.isEmpty {
                // No cursor in a box: the window's only box, or its main one.
                // Keys with no box could run an app's shortcuts.
                if !keyboard.focusTakesText(), !(await places.goToMainBox()) { throw noBox() }
            } else if let box = places.focusedBox(), !box.isEmpty, inPlace || !box.isLong {
                // A one-line box takes the new words instead of the old. A
                // long one (an email with a signature) keeps what it has.
                try await selectBox()
            }
        }
        return try await insert(text)
    }

    private func insert(_ text: String) async throws -> String {
        try check()
        var text = text
        if here.app?.isTerminal == true {
            // A new line would run it.
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.contains("\n") else { throw StepError.failed("That's several lines, so I won't type it in a terminal.") }
        }
        let before = places.focusedBox()?.text
        if text.isEmpty {
            if let delete = KeyChord.named("delete") { await keyboard.press([delete]) }
        } else {
            guard await keyboard.insert(text) else { throw StepError.failed("I couldn't type here.") }
        }
        // Read it back, where the box can be read.
        if let before, before != text, !(before.isEmpty && text.isEmpty) {
            let landed = await wait { self.places.focusedBox()?.text != before }
            guard landed else { throw StepError.failed("I couldn't type here.") }
        }
        return text.isEmpty ? "deleted it" : "typed \(ToolText.words(text))"
    }

    private func selectBox() async throws {
        try check()
        guard places.focusedBox() != nil || keyboard.focusTakesText() else { throw noBox() }
        if !places.selectAll(), let all = KeyChord.named("cmd+a") { await keyboard.press([all]) }
    }

    /// Goes to the place if it is elsewhere and stays there; else comes back
    /// from any reading.
    private func arrive(at place: Place) async throws {
        guard place.isElsewhere else { return await comeBack() }
        if place.app.isEmpty, place.tab == nil, place.window.isEmpty {
            // A box in this window: only if the user is still in it.
            await comeBack()
            try check()
        }
        try await visit(place)
        settle()
    }

    private func check() throws {
        // The user cut in: nothing more is typed.
        try Task.checkCancellation()
        if let block = keyboard.check(here.app) { throw StepError.failed(block.line) }
    }

    private func noBox() -> StepError {
        let labels = places.boxes().map(\.label).filter { !$0.isEmpty }
        return .notFound("no box has the cursor." + (labels.isEmpty ? "" : " Boxes here: " + labels.joined(separator: ", ") + "."))
    }

    /// Waits until something is true, for up to `patience`.
    private func wait(until isTrue: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(patience)
        while !isTrue() {
            guard Date() < end else { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return true
    }

    // MARK: Moving around

    /// Brings an app, window, tab or box to the front.
    private func visit(_ place: Place) async throws {
        if !place.app.isEmpty, !(try await places.goTo(app: place.app)) {
            // People call a site an app: "Trello" may be a tab.
            do { try await places.goTo(tab: .named(place.app), app: "") } catch { throw StepError.notFound("no app called \(place.app).") }
        }
        if !place.window.isEmpty { try await places.goTo(window: place.window) }
        if place.tab == .new {
            try await openNewTab()
        } else if let tab = place.tab {
            do {
                try await places.goTo(tab: tab, app: place.app)
            } catch StepError.notFound(let why) {
                // And the other way round: "my Slack tab" may be the app.
                guard case .named(let name) = tab, place.app.isEmpty, try await places.goTo(app: name) else { throw StepError.notFound(why) }
            }
        }
        if !place.box.isEmpty { try await places.goTo(box: place.box) }
    }

    private func openNewTab() async throws {
        try await places.goToBrowser()
        if let block = keyboard.check(places.frontApp()) { throw StepError.failed(block.line) }
        if let chord = KeyChord.named("cmd+t") { await keyboard.press([chord]) }
    }

    /// The user is wherever Beluga just went.
    private func settle() {
        here = places.bookmark()
        isAway = false
    }

    /// Back to where the user was, after reading somewhere else.
    private func comeBack() async {
        guard isAway else { return }
        await here.restore()
        isAway = false
    }

    // MARK: Reading

    /// What a place holds. Reading somewhere else goes there; the next tool
    /// that needs to be back comes back.
    private func read(_ place: Place) async throws -> PlaceContent {
        if !place.file.isEmpty {
            guard let file = places.file(named: place.file) else { throw StepError.notFound("no file called \(place.file).") }
            let content = PlaceContent(label: file.lastPathComponent, files: [file])
            await actions.attach(content)
            return content
        }
        if place.spot == .clipboard {
            switch clipboard.read() {
            case .text(let text): return PlaceContent(label: "clipboard", text: text)
            case .files(let files): return PlaceContent(label: "clipboard", files: files)
            case .empty: throw StepError.failed("The clipboard is empty.")
            case .concealed: throw StepError.failed("That clipboard item is private, so I left it alone.")
            case .tooLarge: throw StepError.failed("That clipboard item is too long for me.")
            }
        }
        if place.isElsewhere {
            try await visit(place)
            isAway = true
        } else {
            await comeBack()
        }
        let content = try places.read(place.spot ?? (place.box.isEmpty ? .page : .box))
        await actions.attach(content)
        return content
    }

    /// The words of what was read: files as their text.
    private func text(of content: PlaceContent) async -> String {
        guard !content.files.isEmpty else { return content.text }
        let names = content.files.map(\.lastPathComponent)
        let texts = content.files.prefix(5).map { places.text(of: $0) }
        if texts.count == 1 { return texts[0] ?? names[0] }
        return zip(names, texts).map { "\($0):\n\($1 ?? "(not text)")" }.joined(separator: "\n\n")
            + (names.count > 5 ? "\n\nAnd: " + names.dropFirst(5).joined(separator: ", ") : "")
    }

    // MARK: Data

    private func data(_ call: ToolCall) async throws -> Outcome {
        let toForm = call.to == [Place(.form)]
        var records: [DataRecord]
        if call.values.isEmpty {
            var texts: [String] = []
            for place in call.from { texts.append(await text(of: try await read(place))) }
            var fields = call.fields
            if fields.isEmpty, toForm {
                await comeBack()
                fields = places.boxes().map(\.label).filter { !$0.isEmpty }
            }
            guard let found = await actions.extract(texts.joined(separator: "\n\n"), fields, call.change), !found.isEmpty else {
                throw StepError.failed("I couldn't find that in the text.")
            }
            records = found
            if let record = call.record {
                guard records.indices.contains(record - 1) else { throw StepError.notFound("no record \(record). There are \(records.count).") }
                records = [records[record - 1]]
            }
        } else {
            records = [DataRecord(call.values.map { (name: $0.box, value: $0.words) })]
        }
        if call.to == [Place(.brain)] {
            await comeBack()
            return .found("data: " + DataRecord.json(records))
        }
        if toForm { return .did(try await fill(records[0], needsAll: !call.values.isEmpty)) }
        let table = PlaceContent(label: "data", text: DataRecord.table(records, form: call.form))
        return .did(try await deliver(table, to: call.to))
    }

    /// Puts each value in the box with its name. Every box is found before
    /// anything is typed, so a wrong name types nothing.
    private func fill(_ record: DataRecord, needsAll: Bool) async throws -> String {
        await comeBack()
        try check()
        let labels = places.boxes().map(\.label)
        var matched: [(box: String, value: String)] = []
        for field in record.fields {
            if let index = PlaceName.box(field.name, in: labels) {
                if !field.value.isEmpty { matched.append((labels[index], field.value)) }
            } else if needsAll {
                throw StepError.notFound("no box called \(field.name)." + (labels.isEmpty ? "" : " Boxes here: " + labels.filter { !$0.isEmpty }.joined(separator: ", ") + "."))
            }
        }
        guard !matched.isEmpty else { throw StepError.notFound("no box here fits what's in the text.") }
        for (box, value) in matched { _ = try await type(value, at: Place(box: box), inPlace: false) }
        return "filled in " + matched.map(\.box).joined(separator: ", ")
    }

    // MARK: Go and search

    private func go(_ call: ToolCall) async throws -> String {
        if !call.url.isEmpty || !call.from.isEmpty {
            var link = GoTargets.link(call.url)
            if !call.from.isEmpty {
                let content = try await read(call.from[0])
                if !content.files.isEmpty {
                    try await places.open(files: content.files)
                    settle()
                    return "opened " + content.files.map(\.lastPathComponent).joined(separator: ", ")
                }
                link = ToolText.link(in: content.text)
                await comeBack()
            }
            guard let link else { throw StepError.notFound("no web address there.") }
            if let place = call.to.first { try await visit(place) }
            try await places.open(link, inFrontTab: call.to.first?.tab != nil)
            settle()
            return "opened \(link.absoluteString)"
        }
        guard let place = call.to.first else { throw StepError.notFound("nowhere to go.") }
        if !place.file.isEmpty {
            guard let file = places.file(named: place.file) else { throw StepError.notFound("no file called \(place.file).") }
            if place.app.isEmpty {
                try await places.open(files: [file])
            } else if !(try await places.handOver(PlaceContent(label: file.lastPathComponent, files: [file]), to: place.app)) {
                throw StepError.failed("I couldn't open \(file.lastPathComponent) in \(place.app).")
            }
            settle()
            return "opened \(file.lastPathComponent)"
        }
        if place.isElsewhere { try await visit(place) }
        settle()
        if place.spot == .end { _ = places.moveToEnd() }
        if place.spot == .cursor || place.spot == .box, place.box.isEmpty, !keyboard.focusTakesText(), !(await places.goToMainBox()) {
            throw noBox()
        }
        return "went to \(place.summary)"
    }

    private func search(_ call: ToolCall) async throws -> String {
        var query = call.query
        if query.isEmpty, let place = call.from.first {
            query = await text(of: try await read(place))
            await comeBack()
        }
        query = String(query.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(300))
        guard !query.isEmpty else { throw StepError.failed("There were no words to search for.") }
        guard let link = GoTargets.search(query, site: call.site) else {
            throw StepError.notFound("I don't know how to search \(call.site). Sites I know: " + GoTargets.sites.map(\.name).joined(separator: ", ") + ".")
        }
        try await places.open(link, inFrontTab: false)
        settle()
        return "searched \(call.site.isEmpty ? GoTargets.sites[0].name : call.site) for \"\(query)\""
    }

    // MARK: Send and keys

    /// Presses the app's Send button, else return, and checks the message
    /// left the box. Sending can't be undone, so the user's own words must
    /// ask for it, whatever the Brain wrote.
    private func send() async throws -> String {
        guard KeyChord.userAsksToSend(words) else { throw StepError.failed("I didn't send it: you didn't say send.") }
        guard here.app?.isTerminal != true else { throw StepError.failed("I won't press return in a terminal.") }
        await comeBack()
        try check()
        let before = places.focusedBox()
        if before?.isEmpty == true { throw StepError.notFound("the box is empty, so there is nothing to send.") }
        // Give the app a moment to take in text typed just now.
        try? await Task.sleep(nanoseconds: 50_000_000)
        if !(await places.pressSend()), let key = KeyChord.named("return") { await keyboard.press([key]) }
        if let text = before?.text {
            guard await wait(until: { self.places.focusedBox()?.text != text }) else { throw StepError.failed("I didn't see it send.") }
        }
        return "sent it"
    }

    /// Keys come from `KeyChord.allowed`, at most 3 a turn and 1 in a
    /// terminal, and the user's words must name each one.
    private func press(_ call: ToolCall) async throws -> String {
        await comeBack()
        let chords = call.keys.compactMap(KeyChord.named)
        let said = Set(spokenWords(words))
        let searches = !said.isDisjoint(with: ["search", "find", "look"]) && places.focusedBox()?.isSearch == true
        guard !chords.isEmpty, chords.count == call.keys.count, chords.count <= KeyChord.maxPerTurn,
              chords.allSatisfy({ $0.isNamed(in: said) || ($0.name == "return" && searches) }) else {
            throw StepError.failed("I can't press that.")
        }
        if chords.map(\.name) == ["cmd+t"] {
            try await openNewTab()
            settle()
            return "opened a new tab"
        }
        guard here.app?.isTerminal != true || chords.count == 1 else { throw StepError.failed("I only press one key in a terminal.") }
        try check()
        await keyboard.press(chords)
        return "pressed " + chords.map(\.name).joined(separator: ", ")
    }
}

// MARK: - Records

/// Named fields taken from a text, in order.
public struct DataRecord: Equatable {
    public var fields: [(name: String, value: String)]

    public init(_ fields: [(name: String, value: String)]) { self.fields = fields }

    public static func == (first: DataRecord, second: DataRecord) -> Bool {
        first.fields.map(\.name) == second.fields.map(\.name) && first.fields.map(\.value) == second.fields.map(\.value)
    }

    /// Reads the records out of a model's reply: a JSON list of flat
    /// objects, or one object. nil if there are none.
    public static func parse(_ reply: String) -> [DataRecord]? {
        guard let start = reply.firstIndex(where: { $0 == "[" || $0 == "{" }), let end = reply.lastIndex(where: { $0 == "]" || $0 == "}" }), start < end else { return nil }
        let json = String(reply[start...end])
        guard let value = try? JSONSerialization.jsonObject(with: Data(json.utf8)) else { return nil }
        let objects = value as? [[String: Any]] ?? (value as? [String: Any]).map { [$0] } ?? []
        // The keys in the order they were written: a dictionary loses it.
        func position(_ key: String) -> String.Index { json.range(of: "\"\(key)\"")?.lowerBound ?? json.endIndex }
        let names = Set(objects.flatMap(\.keys)).sorted { position($0) < position($1) }
        let records = objects.map { object in
            DataRecord(names.compactMap { name in
                guard let value = object[name] else { return nil }
                return (name, value as? String ?? (value is NSNull ? "" : "\(value)"))
            })
        }.filter { !$0.fields.isEmpty }
        return records.isEmpty ? nil : records
    }

    /// Every field name, in the order they first come.
    private static func names(_ records: [DataRecord]) -> [String] {
        var names: [String] = []
        for name in records.flatMap({ $0.fields.map(\.name) }) where !names.contains(name) { names.append(name) }
        return names
    }

    /// The records as a table with a heading row: tsv pastes into any
    /// spreadsheet, csv and json when asked for.
    public static func table(_ records: [DataRecord], form: String) -> String {
        if form == "json" { return json(records) }
        let names = names(records), isCSV = form == "csv"
        func cell(_ text: String) -> String {
            guard isCSV else { return text.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
            return text.contains(where: { ",\"\n".contains($0) }) ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
        }
        let rows = [names] + records.map { record in names.map { name in record.fields.first { $0.name == name }?.value ?? "" } }
        return rows.map { $0.map(cell).joined(separator: isCSV ? "," : "\t") }.joined(separator: "\n")
    }

    public static func json(_ records: [DataRecord]) -> String {
        func quote(_ text: String) -> String {
            let data = try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes])
            return data.map { String(decoding: $0, as: UTF8.self).dropFirst().dropLast() }.map(String.init) ?? "\"\""
        }
        return "[" + records.map { "{" + $0.fields.map { quote($0.name) + ":" + quote($0.value) }.joined(separator: ",") + "}" }.joined(separator: ",") + "]"
    }
}

// MARK: - File names

/// Where `put` may write files: new ones in the user's home folder.
public enum FileNames {
    static let plainText: Set<String> = ["txt", "text", "md", "markdown", "csv", "tsv", "json", "log", "yml", "yaml", "html", "css"]

    static func isPlainText(_ file: URL) -> Bool {
        plainText.contains(file.pathExtension.lowercased())
    }

    /// A new file for a spoken name: in Downloads, or the folder it names
    /// ("Desktop/todo.txt"). ".txt" if it has no ending. nil outside the
    /// home folder and for hidden files.
    static func new(_ name: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        var path = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("~/") { path = String(path.dropFirst(2)) }
        if path.hasPrefix(home.path + "/") { path = String(path.dropFirst(home.path.count + 1)) }
        let parts = path.split(separator: "/").map(String.init)
        guard !path.hasPrefix("/"), !parts.isEmpty, !parts.contains(where: { $0.hasPrefix(".") }), parts.first != "Library" else { return nil }
        var file = parts.count == 1 ? home.appendingPathComponent("Downloads/" + parts[0]) : home.appendingPathComponent(parts.joined(separator: "/"))
        if file.pathExtension.isEmpty { file.appendPathExtension("txt") }
        return free(near: file)
    }

    /// The same name if it is free, else "todo 2.txt". Never one in use.
    static func free(near file: URL) -> URL {
        guard FileManager.default.fileExists(atPath: file.path) else { return file }
        let folder = file.deletingLastPathComponent(), name = file.deletingPathExtension().lastPathComponent, ending = file.pathExtension
        for number in 2...999 {
            let other = folder.appendingPathComponent("\(name) \(number)" + (ending.isEmpty ? "" : ".\(ending)"))
            if !FileManager.default.fileExists(atPath: other.path) { return other }
        }
        return folder.appendingPathComponent("\(name) \(UUID().uuidString).\(ending)")
    }
}
