import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - Clipboard

/// What reading the clipboard gave.
public enum ClipboardRead: Equatable {
    case text(String)
    case empty
    /// A password manager marked it secret: never read.
    case concealed
    case tooLarge
}

/// The clipboard, behind a protocol so tests use a fake.
public protocol Clipboard: AnyObject {
    var changeCount: Int { get }
    func readText() -> ClipboardRead
    /// Writes plain text. `transient`: clipboard managers should not keep it.
    /// Returns the new change count.
    @discardableResult func write(_ text: String, transient: Bool) -> Int
    /// Every item and type on the clipboard, to put back later.
    func snapshot() -> [[String: Data]]
    func restore(_ items: [[String: Data]])
}

/// The system clipboard.
public final class SystemClipboard: Clipboard {
    /// Longest clipboard text read for a change (about 5,000 words).
    public static let maxRead = 20_000
    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private let pasteboard: NSPasteboard

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    public var changeCount: Int { pasteboard.changeCount }

    public func readText() -> ClipboardRead {
        let types = pasteboard.types ?? []
        if types.contains(Self.concealed) || types.contains(Self.transient) { return .concealed }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return .empty }
        return text.count > Self.maxRead ? .tooLarge : .text(text)
    }

    @discardableResult
    public func write(_ text: String, transient: Bool) -> Int {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if transient { pasteboard.setData(Data(), forType: Self.transient) }
        return pasteboard.changeCount
    }

    public func snapshot() -> [[String: Data]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            var types: [String: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { types[type.rawValue] = data }
            }
            return types
        }
    }

    public func restore(_ items: [[String: Data]]) {
        pasteboard.clearContents()
        let restored = items.map { types -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: NSPasteboard.PasteboardType(type)) }
            return item
        }
        if !restored.isEmpty { pasteboard.writeObjects(restored) }
    }
}

// MARK: - Front app

/// The app in front when a turn started. Typing and keys only go to it.
public struct FrontApp: Equatable {
    public let pid: pid_t
    public let bundleID: String?
    public let name: String

    /// The lock screen's app, in front while the screen is locked.
    public static let lockScreen = "com.apple.loginwindow"

    /// True while the screen is locked.
    public static var screenIsLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// The front app now. Beluga itself only counts while `belugaIsTarget`
    /// says so (the Learn tab's "Try it here" box has focus).
    public static func current() -> FrontApp? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            guard belugaIsTarget?() == true else { return nil }
            return FrontApp(pid: app.processIdentifier, bundleID: app.bundleIdentifier, name: "Beluga")
        }
        return FrontApp(pid: app.processIdentifier, bundleID: app.bundleIdentifier, name: app.localizedName ?? "the app")
    }

    /// Set by the model: true while Beluga's own playground box has focus.
    public static var belugaIsTarget: (() -> Bool)?

    /// Terminals run what is typed, so they get at most one key per turn.
    public var isTerminal: Bool {
        guard let bundleID else { return false }
        return ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
                "net.kovidgoyal.kitty", "io.alacritty", "com.github.wez.wezterm"].contains(bundleID)
    }
}

// MARK: - Keyboard and typing

/// Why Beluga would not type or press keys.
public enum ActionBlock: Equatable {
    /// Accessibility is off (Beluga asked macOS to show the prompt).
    case noAccessibility
    /// Another app is in front now, or Beluga is.
    case appChanged
    /// A password field or other secure input is active.
    case secureInput
    /// There was no app in front when the turn started.
    case noApp
    /// The screen is locked: keys would go to the lock screen.
    case screenLocked

    /// A short note for the Brain, which writes the spoken line.
    public var note: String {
        switch self {
        case .noAccessibility: return "Beluga needs Accessibility permission for this; macOS is asking now"
        case .appChanged: return "the app in front changed, so Beluga did not act"
        case .secureInput: return "a password field is active, so Beluga did not act"
        case .noApp: return "no app was in front"
        case .screenLocked: return "the screen is locked, so Beluga did not type"
        }
    }
}

/// Sends keys and text to the front app. A protocol so tests use a fake.
public protocol KeyboardActions: AnyObject {
    /// nil if it is safe to act on `app` now, else why not.
    func check(_ app: FrontApp?) -> ActionBlock?
    func press(_ chords: [KeyChord]) async
    /// Puts text at the cursor. Returns false if it could not.
    func insert(_ text: String) async -> Bool
    /// True if the focused element takes text. Never prompts: false while
    /// Accessibility is off.
    func focusTakesText() -> Bool
}

/// The real keyboard: CGEvent keys and Accessibility text insert.
public final class SystemKeyboard: KeyboardActions {
    private let clipboard: Clipboard

    public init(clipboard: Clipboard) {
        self.clipboard = clipboard
    }

    public func check(_ app: FrontApp?) -> ActionBlock? {
        guard let app else { return .noApp }
        // Typing while locked would go to the lock screen's password box
        // (a test at night, 2026-12-14). Secure input is not on there
        // until the password box shows.
        if app.bundleID == FrontApp.lockScreen || FrontApp.screenIsLocked { return .screenLocked }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else { return .noAccessibility }
        guard FrontApp.current() == app else { return .appChanged }
        if IsSecureEventInputEnabled() { return .secureInput }
        return nil
    }

    /// Waits until the user has let go of ⇧⌘ (the hotkey), so a pasted ⌘V
    /// is not read as ⇧⌘V. Gives up after 2 s.
    func waitForModifiersUp() async {
        let modifiers: CGEventFlags = [.maskShift, .maskCommand, .maskAlternate, .maskControl]
        for _ in 0..<100 {
            if CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    public func press(_ chords: [KeyChord]) async {
        await waitForModifiersUp()
        for chord in chords {
            post(keyCode: chord.keyCode, command: chord.command)
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    private func post(keyCode: UInt16, command: Bool, shift: Bool = false) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: down) else { continue }
            var flags: CGEventFlags = []
            if command { flags.insert(.maskCommand) }
            if shift { flags.insert(.maskShift) }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }

    public func insert(_ text: String) async -> Bool {
        await waitForModifiersUp()
        if insertWithAccessibility(text) { return true }
        // Fallback (web boxes such as Google Docs): type the text as
        // keystrokes, so the clipboard is never touched.
        await typeKeystrokes(text)
        return true
    }

    /// Types text as Unicode key events, a few characters per event (the
    /// most macOS takes in one is 20 UTF-16 units). New lines are
    /// Shift-Return, a new line in chat boxes, never Return, which sends
    /// (Dave, 2026-12-14: 100 lines typed into the Claude app became 100
    /// messages). Only the send step presses Return.
    private func typeKeystrokes(_ text: String) async {
        let source = CGEventSource(stateID: .hidSystemState)
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if index > 0 {
                post(keyCode: UInt16(kVK_Return), command: false, shift: true)
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            let units = Array(line.utf16)
            var start = 0
            while start < units.count {
                var end = min(start + 16, units.count)
                // Do not split a surrogate pair (emoji).
                if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
                let chunk = Array(units[start..<end])
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                    event.flags = []
                    chunk.withUnsafeBufferPointer { event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: $0.baseAddress) }
                    event.post(tap: .cghidEventTap)
                }
                start = end
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
    }

    public func focusTakesText() -> Bool {
        guard AXIsProcessTrusted(), let field = Self.focusedElement() else { return false }
        // Text roles first: some browsers and Electron apps report a text box
        // whose selected text is not settable.
        var role: AnyObject?
        if AXUIElementCopyAttributeValue(field, kAXRoleAttribute as CFString, &role) == .success,
           let role = role as? String, Self.textRoles.contains(role) {
            return true
        }
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &settable) == .success && settable.boolValue
    }

    /// The focused element in the front app. Chrome and Electron apps hide
    /// their text boxes from Accessibility until a screen reader asks, and
    /// may still report a focused web area, so Beluga switches their
    /// Accessibility on first, once per app run: `AXManualAccessibility`
    /// (Electron; other apps ignore it) and, for a Chromium browser,
    /// `AXEnhancedUserInterface`. Never that one for other apps: it can
    /// break window animations.
    static func focusedElement() -> AXUIElement? {
        if let front = NSWorkspace.shared.frontmostApplication { switchOnAccessibility(front) }
        return systemFocus()
    }

    /// Process ids whose Accessibility Beluga has already switched on.
    private static var switchedOn: Set<pid_t> = []

    /// Turns on a Chromium or Electron app's Accessibility tree. The first
    /// time it waits a moment, while the app builds the tree.
    static func switchOnAccessibility(_ front: NSRunningApplication) {
        let pid = front.processIdentifier
        guard !switchedOn.contains(pid) else { return }
        let app = AXUIElementCreateApplication(pid)
        var changed = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
        if let bundleID = front.bundleIdentifier, chromiumBrowsers.contains(bundleID) {
            changed = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) == .success || changed
        }
        switchedOn.insert(pid)
        if changed { usleep(150_000) }
    }

    /// Chromium browsers, which also read `AXEnhancedUserInterface`.
    static let chromiumBrowsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "com.microsoft.edgemac",
        "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        "org.chromium.Chromium"
    ]

    private static func systemFocus() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var focused: AnyObject?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        return (element as! AXUIElement)
    }

    /// Accessibility roles of elements that take typed text.
    static let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]

    /// Sets the focused field's selected text, which types at the cursor
    /// without touching the clipboard. False if the field does not allow it.
    private func insertWithAccessibility(_ text: String) -> Bool {
        guard let field = Self.focusedElement() else { return false }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else { return false }
        let before = Self.value(of: field)
        guard AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success else { return false }
        // Chrome can answer success and change nothing: check the box changed.
        if let before, let after = Self.value(of: field), after == before { return false }
        return true
    }

    /// A text box's whole text, or nil if it has none to read.
    private static func value(of field: AXUIElement) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(field, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}


// MARK: - Situation

/// A short line of facts added after the user's words each turn (Dave,
/// 2026-12-14), so the Brain can answer "how long is left", "what time is
/// it" or "make this nicer" without a lookup: the time, the front app and
/// its window title, whether text is selected, and the timers. It goes at
/// the end, so the cached prompt is untouched; it is not kept in history.
/// `situation.enabled` in the user defaults (default true) turns it off
/// for A/B tests.
public enum Situation {
    public static let enabledKey = "situation.enabled"

    /// The line, from facts code already has. Pure, for tests.
    public static func text(now: Date, appName: String?, window: String?, selected: Bool, clipboardWords: Int? = nil, timers: String) -> String {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_GB")
        clock.dateFormat = "EEE HH:mm"
        var parts = ["Now \(clock.string(from: now))"]
        if let appName {
            var front = "front app \(appName)"
            if let window, !window.isEmpty, window != appName { front += " (\"\(window.prefix(80))\")" }
            parts.append(front)
        }
        if selected { parts.append("text is selected") }
        if let clipboardWords { parts.append("clipboard has text (\(clipboardWords) \(clipboardWords == 1 ? "word" : "words"))") }
        parts.append(timers.isEmpty ? "no timers" : "timers: \(timers)")
        return "(" + parts.joined(separator: "; ") + ".)"
    }

    /// The front window's title, read with Accessibility. Never prompts.
    public static func windowTitle(of app: FrontApp?) -> String? {
        guard let app, AXIsProcessTrusted(), app.name != "Beluga" else { return nil }
        let element = AXUIElementCreateApplication(app.pid)
        var window: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        var title: AnyObject?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success else { return nil }
        return title as? String
    }

    /// True if the focused element has selected text. Never prompts.
    public static func hasSelection() -> Bool {
        guard AXIsProcessTrusted(), let field = SystemKeyboard.focusedElement() else { return false }
        var selected: AnyObject?
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextAttribute as CFString, &selected) == .success,
              let text = selected as? String else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
