import AppKit
import ApplicationServices
import PDFKit

// MARK: - "This"

/// What "this" or "that" means in a turn: the selection, the focused text
/// box, the selected Finder files, the terminal's output, the front browser
/// tab, or Beluga's last answer, in that order (Dave, 2026-12-14). Code only
/// finds the text; the Brain decides what to do with it.
public struct ThisContext: Equatable {
    public enum Kind: String, Equatable {
        case selection, box, files, terminal, tab, lastAnswer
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
        if !Set(words).isDisjoint(with: ["this", "these", "selection", "selected", "highlighted"]) { return true }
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
        "reword", "correct", "format", "tidy", "clean", "polish", "simplify", "expand", "summarise", "summarize"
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
        case .lastAnswer: return "your last answer"
        }
    }

    /// The hint for the Brain. Long text is a card (`card`), read in slices.
    public func hint(card: String?) -> String {
        var line = "\"this\" is probably \(label)"
        if let card {
            line += ", kept as text card \(card). Read it only if you need to"
        } else {
            line += ": \"\(text)\""
        }
        if isEditable {
            line += ". To change it in place, use {\"t\":\"type\",\"s\":\"none\",\"x\":\"replace\"}, one word like \"Edited.\", then --- and the new text"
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
        if let tab = browserTab(bundle: bundle, name: app.name) { return tab }
        if AXIsProcessTrusted(), let field = SystemKeyboard.focusedElement(), Self.isTextBox(field),
           let value = Self.string(field, kAXValueAttribute), !value.trimmed.isEmpty {
            return ThisContext(kind: .box, app: app.name, text: String(value.prefix(Self.maxRead)))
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

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
