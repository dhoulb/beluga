import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - System clipboard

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

    public func read() -> ClipboardRead {
        let types = pasteboard.types ?? []
        if types.contains(Self.concealed) || types.contains(Self.transient) { return .concealed }
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            return .files(files)
        }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return .empty }
        return text.count > Self.maxRead ? .tooLarge : .text(text)
    }

    @discardableResult
    public func write(_ text: String) -> Int {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        return pasteboard.changeCount
    }

    @discardableResult
    public func write(files: [URL]) -> Int {
        pasteboard.clearContents()
        pasteboard.writeObjects(files as [NSURL])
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

extension FrontApp {
    /// True while the screen is locked.
    static var screenIsLocked: Bool {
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
}

// MARK: - System keyboard

/// The real keyboard: CGEvent keys and Accessibility text insert.
public final class SystemKeyboard: KeyboardActions {
    public init() {}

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
            event.flags = command ? .maskCommand : shift ? .maskShift : []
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
    /// most macOS takes in one is 20 UTF-16 units). New lines are return.
    private func typeKeystrokes(_ text: String) async {
        let source = CGEventSource(stateID: .hidSystemState)
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if index > 0 {
                // With shift, so a chat box starts a new line and sends nothing.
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
        guard Accessibility.isOn, let field = Accessibility.focused() else { return false }
        // Text roles first: some browsers and Electron apps report a text box
        // whose selected text is not settable.
        return Accessibility.textRoles.contains(Accessibility.role(field)) || Accessibility.isSettable(field, kAXSelectedTextAttribute)
    }

    /// Sets the focused field's selected text, which types at the cursor
    /// without touching the clipboard. False if the field does not allow it.
    private func insertWithAccessibility(_ text: String) -> Bool {
        guard let field = Accessibility.focused() else { return false }
        guard Accessibility.isSettable(field, kAXSelectedTextAttribute) else { return false }
        let before = Accessibility.string(field, kAXValueAttribute)
        guard AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success else { return false }
        // Chrome can answer success and change nothing: check the box changed.
        if let before, let after = Accessibility.string(field, kAXValueAttribute), after == before { return false }
        return true
    }
}
