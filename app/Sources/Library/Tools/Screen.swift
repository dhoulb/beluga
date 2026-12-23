import Foundation

// MARK: - Screen

/// A text box on screen.
public struct TextBox: Equatable {
    /// Its label or placeholder ("Subject", "Message Sam"), or "".
    public var label: String
    /// Its text. nil if the app does not say.
    public var text: String?
    /// Takes several lines (an email's body, a note).
    public var isLong: Bool
    public var isSearch: Bool

    public init(label: String = "", text: String? = "", isLong: Bool = false, isSearch: Bool = false) {
        self.label = label
        self.text = text
        self.isLong = isLong
        self.isSearch = isSearch
    }

    public var isEmpty: Bool { text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false }
}

/// What is on screen when a turn starts: facts code reads, never asking for
/// permission, for the Brain's Now line.
public struct Screen: Equatable {
    public struct Selection: Equatable {
        public var words: Int
        /// In a box, so it can be typed over.
        public var isInBox: Bool

        public init(words: Int, isInBox: Bool) {
            self.words = words
            self.isInBox = isInBox
        }
    }

    public var app: String?
    public var window = ""
    /// The labels of the front window's text boxes.
    public var boxes: [String] = []
    /// The box with the cursor.
    public var cursor: TextBox?
    public var selection: Selection?
    /// Finder: the names of the selected files.
    public var selectedFiles: [String] = []
    /// A terminal has no boxes worth naming.
    public var isTerminal = false
    /// Names of the open apps.
    public var openApps: [String] = []

    public init(app: String? = nil, window: String = "") {
        self.app = app
        self.window = window
    }
}

// MARK: - Now line

/// The "(Now: …)" line before the user's words (Dave, 2026-12-14): what is
/// on screen, the clipboard's size, the time and the timers, so the Brain
/// picks the right place without a lookup. The wording is the one the golden
/// suite tests (`app/eval/golden-app.ts`): change them together.
/// `situation.enabled` in the user defaults turns it off for A/B tests.
public enum NowLine {
    public static let enabledKey = "situation.enabled"

    /// What is on screen and the time. Known when the turn starts, so it is
    /// read ahead (`ConversationEngine.takeSituation`).
    public static func text(_ screen: Screen, clipboard: ClipboardRead, timers: [TimerItem], ringing: [TimerItem], now: Date) -> String {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_GB")
        clock.dateFormat = "EEE HH:mm"
        var parts = [front(screen), spot(screen), "Clipboard: \(describe(clipboard)).", "It's \(clock.string(from: now))."]
        if !timers.isEmpty {
            parts.append("Timers: " + timers.map { describe($0, now: now) }.joined(separator: "; ") + ".")
        }
        parts += ringing.map { "The \($0.label == $0.kind.defaultLabel ? "" : lowerFirst($0.label) + " ")\($0.kind.rawValue) is ringing." }
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// What Beluga just said, so "copy that" and "yes" have something to
    /// point at. Emoji-only replies say nothing.
    public static func justSaid(_ last: String?, before: String?) -> String {
        let last = spoken(last), before = spoken(before)
        guard !last.isEmpty else { return "" }
        if last.hasSuffix("?") { return " You just asked \"\(last)\"." }
        if !before.isEmpty, !before.hasSuffix("?") { return " You said \"\(before)\", then \"\(last)\"." }
        return " You just said \"\(last)\"."
    }

    /// The open app the user's words name, when it is not in
    /// front. Only a named one: a full list pulled the Brain towards the
    /// listed apps (2026-12-23).
    public static func named(in words: String, screen: Screen) -> String {
        let said = " " + PlaceName.key(words) + " "
        let apps = screen.openApps.map(shortName).filter { app in
            let name = PlaceName.key(app)
            guard app != screen.app.map(shortName), !name.isEmpty else { return false }
            guard plainNames.contains(name) else { return said.contains(" \(name) ") }
            // Also an everyday word: it counts only after a word like "in".
            return ["in", "into", "to", "open", "with", "on"].contains { said.contains(" \($0) \(name) ") }
                && !["box", "field", "tab"].contains { said.contains(" \(name) \($0) ") }
        }
        return apps.map { " \($0) is open." }.joined()
    }

    // MARK: Parts

    static func front(_ screen: Screen) -> String {
        guard let app = screen.app.map(shortName) else { return "No app in front." }
        var text = app
        if !screen.window.isEmpty, screen.window != app { text += ", \"\(screen.window.prefix(80))\"" }
        // The boxes only when there is a choice, and few enough to name.
        let labels = screen.boxes.filter { !$0.isEmpty }
        if (2...8).contains(labels.count) { text += ", a form: " + labels.joined(separator: ", ") }
        return text + "."
    }

    static func spot(_ screen: Screen) -> String {
        if let selection = screen.selection {
            let words = "\(selection.words) \(selection.words == 1 ? "word" : "words") selected"
            return selection.isInBox ? words + " in a box." : words + " on the page, not in a box."
        }
        if screen.app == "Finder" {
            switch screen.selectedFiles.count {
            case 0: return "Nothing selected."
            case 1: return "A file \"\(screen.selectedFiles[0])\" selected."
            default: return "\(screen.selectedFiles.count) files selected: " + screen.selectedFiles.prefix(3).map { "\"\($0)\"" }.joined(separator: ", ") + "."
            }
        }
        if screen.isTerminal { return "Nothing selected." }
        guard let cursor = screen.cursor else { return "Nothing selected, no box has the cursor." }
        let labels = screen.boxes.filter { !$0.isEmpty }
        if cursor.label.isEmpty { return cursor.isEmpty ? "Cursor in an empty box." : "Cursor in a box with text." }
        if (2...8).contains(labels.count) { return "Cursor in \(cursor.label), which \(cursor.isEmpty ? "is empty" : "has text")." }
        return cursor.isEmpty ? "Cursor in the empty \"\(cursor.label)\" box." : "Cursor in the \"\(cursor.label)\" box, which has text."
    }

    static func describe(_ clipboard: ClipboardRead) -> String {
        switch clipboard {
        case .text(let text):
            let words = ToolText.wordCount(text)
            return "\(words) \(words == 1 ? "word" : "words")"
        case .files(let files): return files.count == 1 ? "a file \"\(files[0].lastPathComponent)\"" : "\(files.count) files"
        case .empty: return "empty"
        case .concealed: return "private"
        case .tooLarge: return "a very long text"
        }
    }

    static func describe(_ timer: TimerItem, now: Date) -> String {
        // An alarm or reminder is about a clock time; a timer about what is left.
        timer.kind == .timer ? "\(lowerFirst(timer.label)), \(TimerCommands.remaining(until: timer.fireDate, now: now)) left"
            : "\(lowerFirst(timer.label)), at \(TimerCommands.clock24(timer.fireDate))"
    }

    private static func spoken(_ text: String?) -> String {
        String(PauseWords.splitEmoji(text ?? "").text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
    }

    /// "Tea" → "tea", but "BBC" stays.
    static func lowerFirst(_ text: String) -> String {
        let start = text.prefix(2)
        return start.count == 2 && start == start.uppercased() ? text : text.prefix(1).lowercased() + text.dropFirst()
    }

    /// App names that are also everyday words.
    static let plainNames: Set<String> = ["calendar", "mail", "maps", "messages", "music", "notes", "numbers", "pages", "photos",
                                          "preview", "reminders", "signal", "word", "arc", "bear", "things", "contacts", "books",
                                          "home", "news", "clock", "cursor", "linear", "stocks", "tips"]

    /// An app's name as people say it, and as the examples do: "Google
    /// Chrome" is "Chrome".
    public static func shortName(_ app: String) -> String {
        if app == "Code" || app == "Visual Studio Code" { return "VS Code" }
        for maker in ["Google ", "Microsoft "] where app.hasPrefix(maker) { return String(app.dropFirst(maker.count)) }
        return app
    }
}

// MARK: - Text helpers

/// Small text helpers the tools share.
public enum ToolText {
    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    /// "3 words".
    public static func words(_ text: String) -> String {
        let count = wordCount(text)
        return count == 1 ? "1 word" : "\(count) words"
    }

    /// The first web link in a text, or the whole text if it is one.
    public static func link(in text: String) -> URL? {
        if let link = GoTargets.link(text) { return link }
        for word in text.split(whereSeparator: \.isWhitespace) {
            let word = word.trimmingCharacters(in: CharacterSet(charactersIn: "<>()[]\"',.;"))
            if word.lowercased().hasPrefix("http") || word.lowercased().hasPrefix("www."), let link = GoTargets.link(word) { return link }
        }
        return nil
    }

    /// What a lookup shows the Brain: short text whole; from a long one the
    /// start, and the lines that share words with the question.
    public static func excerpt(_ text: String, question: String, limit: Int = 4_000) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > limit else { return text }
        let start = String(text.prefix(limit / 2))
        let rest = String(text.dropFirst(limit / 2))
        let lines = rest.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let keys = HistorySearch.keywords(question).map(HistorySearch.stem).filter { $0.count > 2 && !["page", "article", "clipboard", "copied"].contains($0) }
        var keep = Set<Int>(), size = 0
        var scored: [(index: Int, score: Int)] = []
        for (index, line) in lines.enumerated() {
            let score = Set(spokenWords(line).map(HistorySearch.stem)).intersection(keys).count
            if score > 0 { scored.append((index, score)) }
        }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
        for hit in scored {
            let index = hit.index
            for near in [index, index - 1, index + 1] where lines.indices.contains(near) && !keep.contains(near) {
                guard size + lines[near].count < limit / 2 else { continue }
                keep.insert(near)
                size += lines[near].count
            }
        }
        let found = keep.sorted().map { lines[$0] }.joined(separator: "\n")
        return start + "…\n" + (found.isEmpty ? "" : found + "\n") + "(\(ToolText.words(text)) in all)"
    }
}

// MARK: - Go targets

/// Links and searches.
public enum GoTargets {
    /// A link from what the Brain wrote: "google.com" → https://google.com.
    /// nil if it is not a web address.
    public static func link(_ text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: \.isWhitespace) else { return nil }
        if !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://") { value = "https://" + value }
        guard let url = URL(string: value), let host = url.host, host.contains(".") else { return nil }
        return url
    }

    /// Sites Beluga can search, and the link for each (`{q}` is the words).
    /// The first is the default.
    public static let sites: [(name: String, link: String)] = [
        ("Google", "https://www.google.com/search?q={q}"),
        ("Wikipedia", "https://en.wikipedia.org/w/index.php?search={q}"),
        ("Amazon", "https://www.amazon.co.uk/s?k={q}"),
        ("eBay", "https://www.ebay.co.uk/sch/i.html?_nkw={q}"),
        ("YouTube", "https://www.youtube.com/results?search_query={q}"),
        ("GitHub", "https://github.com/search?q={q}"),
        ("Maps", "https://www.google.com/maps/search/?api=1&query={q}"),
        ("DuckDuckGo", "https://duckduckgo.com/?q={q}")
    ]

    /// The search link, or nil for a site that is not in the list.
    public static func search(_ query: String, site: String = "") -> URL? {
        let wanted = PlaceName.key(site).replacingOccurrences(of: "google maps", with: "maps")
        let found = wanted.isEmpty ? sites.first : sites.first { PlaceName.key($0.name) == wanted }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        guard let found, let words = query.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: found.link.replacingOccurrences(of: "{q}", with: words))
    }
}
