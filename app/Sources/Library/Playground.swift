import AppKit
import SwiftUI

// MARK: - Playground

/// The "Try it here" text box in the Learn tab (Dave, 2026-12-14). When it
/// has focus, Beluga's own window is a target like any other app: "make
/// this nicer", "write this…", "copy this text" and "a bit more" act on it.
/// Beluga cannot drive its own window through Accessibility (it would wait
/// on itself), so the tools edit the box directly. Main queue only.
public final class Playground: ObservableObject {
    public static let sample = "hey can u send me the report by friday?? thx"

    /// The text view, while the Learn tab shows it.
    weak var textView: NSTextView?

    public init() {}

    /// True while the box has focus in the key window.
    public var isFocused: Bool {
        guard let textView, let window = textView.window else { return false }
        return window.isKeyWindow && window.firstResponder === textView
    }

    public var text: String { textView?.string ?? "" }

    public var selectedText: String {
        guard let textView else { return "" }
        let range = textView.selectedRange()
        return (textView.string as NSString).substring(with: range)
    }

    /// Puts text in the box, focuses it and selects all of it (or puts the
    /// cursor at the end).
    public func prepare(_ text: String, selectAll: Bool) {
        guard let textView else { return }
        NSApp.activate(ignoringOtherApps: true)
        textView.window?.makeKeyAndOrderFront(nil)
        textView.window?.makeFirstResponder(textView)
        textView.string = text
        let length = (text as NSString).length
        textView.setSelectedRange(selectAll ? NSRange(location: 0, length: length) : NSRange(location: length, length: 0))
    }

    /// Types over the selection, like typing at the cursor. Undo works.
    public func insert(_ text: String) {
        guard let textView else { return }
        textView.insertText(text, replacementRange: textView.selectedRange())
    }

    public func selectAll() {
        textView?.selectAll(nil)
    }

    /// Selects the `length` characters before the cursor.
    public func selectBeforeCursor(length: Int) -> Bool {
        guard let textView else { return false }
        let range = textView.selectedRange()
        guard range.length == 0, range.location >= length else { return false }
        textView.setSelectedRange(NSRange(location: range.location - length, length: length))
        return true
    }
}

/// The playground's text view for SwiftUI.
struct PlaygroundTextView: NSViewRepresentable {
    let playground: Playground

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let textView = scroll.documentView as? NSTextView {
            textView.string = Playground.sample
            textView.font = .systemFont(ofSize: NSFont.systemFontSize)
            textView.isRichText = false
            textView.allowsUndo = true
            textView.textContainerInset = NSSize(width: 4, height: 6)
            playground.textView = textView
        }
        scroll.borderType = .bezelBorder
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        if let textView = view.documentView as? NSTextView { playground.textView = textView }
    }
}

// MARK: - Tools that know the playground

/// Types into the playground when Beluga's own window is the target, else
/// into other apps as usual.
public final class PlaygroundKeyboard: KeyboardActions {
    private let base: KeyboardActions
    private let playground: Playground

    public init(base: KeyboardActions, playground: Playground) {
        self.base = base
        self.playground = playground
    }

    private func isBeluga(_ app: FrontApp?) -> Bool {
        app?.pid == ProcessInfo.processInfo.processIdentifier
    }

    private var targetIsBeluga: Bool {
        isBeluga(FrontApp.current())
    }

    public func check(_ app: FrontApp?) -> ActionBlock? {
        guard isBeluga(app) else { return base.check(app) }
        if FrontApp.screenIsLocked { return .screenLocked }
        return playground.isFocused ? nil : .appChanged
    }

    public func press(_ chords: [KeyChord]) async {
        let own = await MainActor.run { targetIsBeluga }
        guard own else { return await base.press(chords) }
        await MainActor.run {
            for chord in chords {
                switch chord.name {
                case "cmd+a": playground.selectAll()
                case "return": playground.insert("\n")
                case "tab": playground.insert("\t")
                case "cmd+z": playground.textView?.undoManager?.undo()
                default: break
                }
            }
        }
    }

    public func insert(_ text: String) async -> Bool {
        let own = await MainActor.run { targetIsBeluga }
        guard own else { return await base.insert(text) }
        await MainActor.run { playground.insert(text) }
        return true
    }

    public func focusTakesText() -> Bool {
        if Thread.isMainThread, playground.isFocused { return true }
        return base.focusTakesText()
    }
}

/// Reads "this" from the playground when it has focus.
public final class PlaygroundContextReader: ContextReader {
    private let base: ContextReader
    private let playground: Playground

    public init(base: ContextReader, playground: Playground) {
        self.base = base
        self.playground = playground
    }

    public func read(app: FrontApp?) -> ThisContext? {
        guard app?.pid == ProcessInfo.processInfo.processIdentifier else { return base.read(app: app) }
        guard playground.isFocused else { return nil }
        let selected = playground.selectedText
        if !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ThisContext(kind: .selection, app: "Beluga's Learn tab", text: selected)
        }
        let text = playground.text
        return text.isEmpty ? nil : ThisContext(kind: .box, app: "Beluga's Learn tab", text: text)
    }

    public func selectAllInFocus() -> Bool {
        guard playground.isFocused else { return base.selectAllInFocus() }
        playground.selectAll()
        return true
    }

    public func selectBeforeCursor(length: Int) -> Bool {
        guard playground.isFocused else { return base.selectBeforeCursor(length: length) }
        return playground.selectBeforeCursor(length: length)
    }
}
