import AppKit
import SwiftUI

// MARK: - Playground

/// The "Try it here" text box in the Learn tab (Dave, 2026-12-14). When it
/// has focus, Beluga's own window is a target like any other app: "make
/// this nicer", "write this…" and "copy this" act on it.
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

    public func moveToEnd() {
        textView?.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
    }

    /// Puts the cursor back in the box.
    public func focus() {
        guard let textView else { return }
        NSApp.activate(ignoringOtherApps: true)
        textView.window?.makeFirstResponder(textView)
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

/// Types into the playground when it has focus, else into other apps.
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

    public func check(_ app: FrontApp?) -> ActionBlock? {
        guard isBeluga(app) else { return base.check(app) }
        if FrontApp.screenIsLocked { return .screenLocked }
        return playground.isFocused ? nil : .appChanged
    }

    public func press(_ chords: [KeyChord]) async {
        guard await MainActor.run(body: { isBeluga(FrontApp.current()) }) else { return await base.press(chords) }
        await MainActor.run {
            for chord in chords {
                switch chord.name {
                case "cmd+a": playground.selectAll()
                case "return": playground.insert("\n")
                case "tab": playground.insert("\t")
                case "delete": playground.textView?.deleteBackward(nil)
                case "cmd+z": playground.textView?.undoManager?.undo()
                default: break
                }
            }
        }
    }

    public func insert(_ text: String) async -> Bool {
        guard await MainActor.run(body: { isBeluga(FrontApp.current()) }) else { return await base.insert(text) }
        await MainActor.run { playground.insert(text) }
        return true
    }

    public func focusTakesText() -> Bool {
        if Thread.isMainThread, playground.isFocused { return true }
        return base.focusTakesText()
    }
}

/// The playground is the box in front when it has focus: Beluga cannot read
/// its own window through Accessibility. Everything else is the real Mac.
@MainActor
public final class PlaygroundPlaces: Places {
    private let base: Places
    private let playground: Playground

    nonisolated public init(base: Places, playground: Playground) {
        self.base = base
        self.playground = playground
    }

    private var box: TextBox { TextBox(label: "", text: playground.text, isLong: true) }

    public func frontApp() -> FrontApp? { base.frontApp() }

    public func screen() async -> Screen {
        guard playground.isFocused else { return await base.screen() }
        var screen = Screen(app: "Beluga", window: "Learn")
        screen.cursor = box
        let words = ToolText.wordCount(playground.selectedText)
        if words > 0 { screen.selection = .init(words: words, isInBox: true) }
        return screen
    }

    public func bookmark() -> Bookmark {
        guard playground.isFocused else { return base.bookmark() }
        return Bookmark(app: base.frontApp()) { @MainActor [playground] in playground.focus() }
    }

    public func boxes() -> [TextBox] { playground.isFocused ? [box] : base.boxes() }
    public func focusedBox() -> TextBox? { playground.isFocused ? box : base.focusedBox() }

    public func read(_ spot: Place.Spot) throws -> PlaceContent {
        guard playground.isFocused, spot != .files else { return try base.read(spot) }
        guard spot == .selection else { return PlaceContent(label: spot == .page ? "page" : "box", text: playground.text) }
        guard !playground.selectedText.isEmpty else { throw StepError.notFound("nothing is selected.") }
        return PlaceContent(label: "selection", text: playground.selectedText)
    }

    public func selectAll() -> Bool {
        guard playground.isFocused else { return base.selectAll() }
        playground.selectAll()
        return true
    }

    public func moveToEnd() -> Bool {
        guard playground.isFocused else { return base.moveToEnd() }
        playground.moveToEnd()
        return true
    }

    public func goTo(app: String) async throws -> Bool { try await base.goTo(app: app) }
    public func goTo(window: String) async throws { try await base.goTo(window: window) }
    public func goTo(tab: Place.Tab, app: String) async throws { try await base.goTo(tab: tab, app: app) }
    public func goTo(box name: String) async throws {
        guard playground.isFocused else { return try await base.goTo(box: name) }
        throw StepError.notFound("no box called \(name).")
    }
    public func goToMainBox() async -> Bool { playground.isFocused ? true : await base.goToMainBox() }
    public func goToBrowser() async throws { try await base.goToBrowser() }
    public func text(of file: URL) -> String? { base.text(of: file) }
    public func handOver(_ content: PlaceContent, to app: String) async throws -> Bool { try await base.handOver(content, to: app) }
    public func open(_ link: URL, inFrontTab: Bool) async throws { try await base.open(link, inFrontTab: inFrontTab) }
    public func open(files: [URL]) async throws { try await base.open(files: files) }
    public func pressSend() async -> Bool { playground.isFocused ? false : await base.pressSend() }
    public func file(named name: String) -> URL? { base.file(named: name) }
}
