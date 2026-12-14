import AppKit
import ApplicationServices
import PDFKit
import os

// MARK: - "This"

/// What "this" or "that" means in a turn: the selection, the focused text
/// box, the selected Finder files, the terminal's output, the front browser
/// tab, or Beluga's last answer, in that order (Dave, 2026-12-14). Code only
/// finds the text; the Brain decides what to do with it.
public struct ThisContext: Equatable {
    public enum Kind: String, Equatable {
        case selection, box, files, terminal, tab, window, lastAnswer
    }

    public var kind: Kind
    /// Where it came from, for the Brain and the spoken line ("Notes").
    public var app: String
    public var text: String
    /// Finder files: their paths, for "open this in…".
    public var paths: [String]

    public init(kind: Kind, app: String, text: String, paths: [String] = []) {
        self.kind = kind
        self.app = app
        self.text = text
        self.paths = paths
    }

    /// True if the words point at something: "this", "these", "the
    /// selection", or "that" as the last word or before a noun ("that
    /// email"). "I think that…" does not count.
    public static func mentioned(in text: String) -> Bool {
        let words = spokenWords(text)
        if !Set(words).isDisjoint(with: ["this", "these", "selection", "selected", "highlighted",
                                         "page", "article", "website", "webpage", "box", "field"]) { return true }
        // "Edit that to be…", "clear it": the thing on screen (2026-12-14:
        // "edit that to be more professional" read the clipboard instead).
        let verbs: Set<String> = ["edit", "rewrite", "fix", "clear", "erase", "empty", "translate", "rephrase", "reword",
                                  "shorten", "polish", "tidy", "correct", "improve", "select", "change"]
        for (index, word) in words.enumerated().dropLast() where verbs.contains(word) && ["that", "it"].contains(words[index + 1]) {
            return true
        }
        let nouns: Set<String> = ["text", "page", "file", "files", "email", "message", "tab", "link", "paragraph",
                                  "sentence", "code", "error", "output", "document", "article", "bit", "part"]
        for (index, word) in words.enumerated() where word == "that" {
            if index == words.count - 1 { return true }
            if nouns.contains(words[index + 1]) { return true }
        }
        return false
    }

    /// Words that ask to change the text in place, so the Brain may type
    /// over the selection or the box ("make this nicer").
    public static let editWords: Set<String> = [
        "edit", "rewrite", "change", "fix", "make", "improve", "shorten", "lengthen", "translate", "replace", "rephrase",
        "reword", "correct", "format", "tidy", "clean", "polish", "simplify", "expand", "summarise", "summarize",
        "clear", "erase", "empty"
    ]

    public static func asksToEdit(_ text: String) -> Bool {
        !Set(spokenWords(text)).isDisjoint(with: editWords)
    }

    /// Can be replaced in place by typing.
    public var isEditable: Bool { kind == .selection || kind == .box }

    /// A short label: "the selected text in Notes".
    public var label: String {
        switch kind {
        case .selection: return "the selected text in \(app)"
        case .box: return "the text box in \(app)"
        case .files: return "the selected files in Finder"
        case .terminal: return "the terminal's last output"
        case .tab: return "the front tab in \(app)"
        case .window: return "the front window of \(app)"
        case .lastAnswer: return "your last answer"
        }
    }

    /// The hint for the Brain. Long text is a card (`card`), read in slices.
    public func hint(card: String?) -> String {
        var line = "\"this\" is probably \(label)"
        if let card {
            let number = card.split(separator: " ").first.map(String.init)?.dropFirst() ?? "1"
            line += ", kept as text card \(card). To answer about it, first read the part you need: {\"t\":\"read\",\"b\":\(number),\"q\":\"search words\"}"
        } else {
            line += ": \"\(text)\"" + (isEditable ? ", not the clipboard" : "")
        }
        if isEditable {
            line += ". To change it in place: {\"t\":\"type\",\"s\":\"this\",\"c\":\"…\"} with their change in \"c\"; to clear it: {\"t\":\"type\",\"s\":\"none\",\"x\":\"clear\"}"
        }
        return ToolPrompts.hint(line + ".")
    }

    /// The last `count` non-empty lines of terminal text.
    public static func lastLines(_ text: String, count: Int = 40) -> String {
        let lines = text.components(separatedBy: .newlines)
        var end = lines.count
        while end > 0, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
        return lines[max(0, end - count)..<end].joined(separator: "\n")
    }
}

// MARK: - Reader

/// Finds "this" on the Mac. A protocol so tests use a fake.
public protocol ContextReader: AnyObject {
    /// Main queue only (Accessibility and AppleScript).
    func read(app: FrontApp?) -> ThisContext?
    /// Selects all text in the focused box, so typing replaces it.
    func selectAllInFocus() -> Bool
    /// Selects the `length` characters before the cursor (text Beluga just
    /// typed), so typing replaces it.
    func selectBeforeCursor(length: Int) -> Bool
}

/// The real reader: Accessibility for the selection and the box,
/// AppleScript for Finder, terminals and browsers. Accessibility and
/// Automation permission are asked by macOS on first use.
public final class SystemContextReader: ContextReader {
    public init() {}

    /// Longest text read from a box, a terminal or a file.
    static let maxRead = 200_000

    public func read(app: FrontApp?) -> ThisContext? {
        guard let app else { return nil }
        let bundle = app.bundleID ?? ""
        if AXIsProcessTrusted(), let field = SystemKeyboard.focusedElement() {
            if let selected = Self.string(field, kAXSelectedTextAttribute), !selected.trimmed.isEmpty {
                return ThisContext(kind: .selection, app: app.name, text: selected)
            }
        }
        if bundle == "com.apple.finder", let files = finderFiles() { return files }
        if app.isTerminal, let output = terminalOutput(bundle: bundle) {
            return ThisContext(kind: .terminal, app: app.name, text: ThisContext.lastLines(output))
        }
        if bundle == "com.apple.Safari" || SystemKeyboard.chromiumBrowsers.contains(bundle) {
            // Title, link and words, all with Accessibility: no Automation
            // prompt, which blocked for 2 minutes in a test (2026-12-14).
            if let page = axPage(app: app) { return page }
            if let tab = browserTab(bundle: bundle, name: app.name) { return tab }
        }
        if AXIsProcessTrusted(), let field = SystemKeyboard.focusedElement(), Self.isTextBox(field),
           let value = Self.string(field, kAXValueAttribute), !value.trimmed.isEmpty {
            return ThisContext(kind: .box, app: app.name, text: String(value.prefix(Self.maxRead)))
        }
        // Mail, Notes, Slack, VS Code…: the words in the front window.
        if app.name != "Beluga", let text = windowText(app: app), !text.trimmed.isEmpty {
            return ThisContext(kind: .window, app: app.name, text: text)
        }
        return nil
    }

    /// A browser's front page with Accessibility: the window title, the web
    /// area's link (`AXURL`) and its words. nil if it has no web area.
    func axPage(app: FrontApp) -> ThisContext? {
        guard AXIsProcessTrusted() else { return nil }
        if let running = NSRunningApplication(processIdentifier: app.pid) { SystemKeyboard.switchOnAccessibility(running) }
        let element = AXUIElementCreateApplication(app.pid)
        guard let window = Self.element(element, kAXFocusedWindowAttribute) ?? Self.element(element, kAXMainWindowAttribute),
              let area = Self.findWebArea(in: window) else { return nil }
        var url: AnyObject?
        AXUIElementCopyAttributeValue(area, kAXURLAttribute as CFString, &url)
        let link = (url as? URL)?.absoluteString ?? (url as? String) ?? ""
        let title = Self.string(window, kAXTitleAttribute) ?? ""
        let words = WindowText.collect(root: area, children: Self.children, role: { Self.string($0, kAXRoleAttribute) ?? "" },
                                       value: Self.visibleText)
        guard !(title + link + words).trimmed.isEmpty else { return nil }
        return ThisContext(kind: .tab, app: app.name, text: [title, link].filter { !$0.isEmpty }.joined(separator: "\n") + "\n\n" + words)
    }

    /// The words in the app's front window, read with Accessibility: its web
    /// area if it has one (a browser page, a Mail message, an Electron app),
    /// else the whole window. Never prompts. Capped (`WindowText.Limits`).
    func windowText(app: FrontApp) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        if let running = NSRunningApplication(processIdentifier: app.pid) { SystemKeyboard.switchOnAccessibility(running) }
        let element = AXUIElementCreateApplication(app.pid)
        guard let window = Self.element(element, kAXFocusedWindowAttribute) ?? Self.element(element, kAXMainWindowAttribute) else { return nil }
        let started = Date()
        let root = Self.findWebArea(in: window) ?? window
        let text = WindowText.collect(root: root, children: Self.children, role: { Self.string($0, kAXRoleAttribute) ?? "" },
                                      value: Self.visibleText)
        latencyLog.log("Window text: \(text.count) characters in \(Date().timeIntervalSince(started) * 1000, format: .fixed(precision: 0)) ms")
        return text
    }

    static func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else { return [] }
        return list
    }

    /// Text a person sees: static text, and the value of text areas.
    static func visibleText(_ element: AXUIElement, role: String) -> String? {
        switch role {
        case kAXStaticTextRole, kAXTextAreaRole, kAXTextFieldRole, "AXHeading":
            return string(element, kAXValueAttribute) ?? (role == "AXHeading" ? string(element, kAXTitleAttribute) : nil)
        default:
            return nil
        }
    }

    /// The first AXWebArea, breadth first, a few levels down.
    static func findWebArea(in window: AXUIElement) -> AXUIElement? {
        var level = [window]
        for _ in 0..<12 {
            var next: [AXUIElement] = []
            for element in level {
                if string(element, kAXRoleAttribute) == "AXWebArea" { return element }
                next += children(element)
            }
            if next.isEmpty || next.count > 400 { return nil }
            level = next
        }
        return nil
    }

    public func selectAllInFocus() -> Bool {
        guard AXIsProcessTrusted(), let field = SystemKeyboard.focusedElement(),
              let value = Self.string(field, kAXValueAttribute) else { return false }
        var range = CFRange(location: 0, length: (value as NSString).length)
        guard let axRange = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, axRange) == .success
    }

    public func selectBeforeCursor(length: Int) -> Bool {
        guard AXIsProcessTrusted(), length > 0, let field = SystemKeyboard.focusedElement() else { return false }
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let current = value, CFGetTypeID(current) == AXValueGetTypeID() else { return false }
        var range = CFRange()
        guard AXValueGetValue(current as! AXValue, .cfRange, &range), range.length == 0, range.location >= length else { return false }
        var back = CFRange(location: range.location - length, length: length)
        guard let axRange = AXValueCreate(.cfRange, &back) else { return false }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, axRange) == .success
    }

    // MARK: Accessibility

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func isTextBox(_ element: AXUIElement) -> Bool {
        guard let role = string(element, kAXRoleAttribute) else { return false }
        return SystemKeyboard.textRoles.contains(role)
    }

    // MARK: AppleScript

    static func run(_ source: String) -> String? {
        var error: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error), error == nil else { return nil }
        return result.stringValue
    }

    private func finderFiles() -> ThisContext? {
        let script = """
        tell application "Finder"
            set out to ""
            repeat with f in (get selection as alias list)
                set out to out & POSIX path of f & linefeed
            end repeat
            return out
        end tell
        """
        guard let output = Self.run(script) else { return nil }
        let paths = output.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard !paths.isEmpty else { return nil }
        var parts: [String] = []
        for path in paths.prefix(3) {
            let url = URL(fileURLWithPath: path)
            let body = Self.fileText(url) ?? "(not text)"
            parts.append("File \(url.lastPathComponent):\n\(body)")
        }
        if paths.count > 3 { parts.append("And \(paths.count - 3) more: " + paths.dropFirst(3).map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")) }
        return ThisContext(kind: .files, app: "Finder", text: parts.joined(separator: "\n\n"), paths: paths)
    }

    /// A file's text: plain text, or a PDF's text. nil for folders and other files.
    static func fileText(_ url: URL) -> String? {
        if url.pathExtension.lowercased() == "pdf" {
            return PDFDocument(url: url)?.string.map { String($0.prefix(maxRead)) }
        }
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 2_000_000,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return String(text.prefix(maxRead))
    }

    private func terminalOutput(bundle: String) -> String? {
        switch bundle {
        case "com.apple.Terminal":
            return Self.run("tell application \"Terminal\" to get contents of selected tab of front window")
        case "com.googlecode.iterm2":
            return Self.run("tell application \"iTerm2\" to tell current session of current window to get contents")
        default:
            return nil
        }
    }

    /// The front tab's title and URL. Page text needs a browser setting
    /// ("Allow JavaScript from Apple Events"), so it is not read.
    private func browserTab(bundle: String, name: String) -> ThisContext? {
        let script: String
        switch bundle {
        case "com.apple.Safari":
            script = "tell application \"Safari\" to get (name of front document) & linefeed & (URL of front document)"
        case _ where SystemKeyboard.chromiumBrowsers.contains(bundle):
            script = "tell application id \"\(bundle)\" to get (title of active tab of front window) & linefeed & (URL of active tab of front window)"
        default:
            return nil
        }
        guard let output = Self.run(script), !output.trimmed.isEmpty else { return nil }
        return ThisContext(kind: .tab, app: name, text: output)
    }
}

// MARK: - Window text

/// Collects the words of an Accessibility tree, depth first, within limits
/// (Dave, 2026-12-14: about 200,000 characters, 20,000 elements, 300 ms).
/// Generic over the element, so tests use a fake tree.
public enum WindowText {
    public struct Limits {
        public var characters = 200_000
        public var elements = 20_000
        public var seconds: TimeInterval = 0.3
        public init() {}
    }

    /// Roles after which a new line starts.
    static let blockRoles: Set<String> = ["AXGroup", "AXHeading", "AXParagraph", "AXRow", "AXCell", "AXList",
                                          "AXListItem", "AXTextArea", "AXScrollArea", "AXSplitGroup", "AXLayoutArea"]

    public static func collect<Node>(root: Node, children: (Node) -> [Node], role: (Node) -> String,
                                     value: (Node, String) -> String?, limits: Limits = Limits(),
                                     clock: () -> Date = Date.init) -> String {
        let started = clock()
        var out = ""
        var visited = 0
        // A stack of (node, leaving): leaving marks the end of a block.
        var stack: [(Node, Bool, String)] = [(root, false, "")]
        while let (node, leaving, nodeRole) = stack.popLast() {
            if leaving {
                if blockRoles.contains(nodeRole), !out.hasSuffix("\n") { out += "\n" }
                continue
            }
            visited += 1
            if visited > limits.elements || out.count > limits.characters { break }
            if visited % 200 == 0, clock().timeIntervalSince(started) > limits.seconds { break }
            let kind = role(node)
            if let text = value(node, kind)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                if !out.isEmpty, !out.hasSuffix("\n") { out += " " }
                out += text
                // A text area's value is its whole text: no need to look inside.
                if kind == "AXTextArea" || kind == "AXTextField" { out += "\n"; continue }
            }
            stack.append((node, true, kind))
            for child in children(node).reversed() { stack.append((child, false, "")) }
        }
        let lines = out.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return String(lines.joined(separator: "\n").prefix(limits.characters))
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
