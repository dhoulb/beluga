import Foundation

// MARK: - Clipboard

/// What reading the clipboard gave.
public enum ClipboardRead: Equatable {
    case text(String)
    /// Files copied in Finder.
    case files([URL])
    case empty
    /// A password manager marked it secret: never read.
    case concealed
    case tooLarge
}

/// The clipboard, behind a protocol so tests use a fake.
public protocol Clipboard: AnyObject {
    var changeCount: Int { get }
    func read() -> ClipboardRead
    @discardableResult func write(_ text: String) -> Int
    /// Copies files, ready to paste into Finder or an email.
    @discardableResult func write(files: [URL]) -> Int
    /// Every item and type on the clipboard, to put back later.
    func snapshot() -> [[String: Data]]
    func restore(_ items: [[String: Data]])
}

// MARK: - Front app

/// The app in front when a turn started. Typing and keys only go to it.
public struct FrontApp: Equatable {
    public let pid: Int32
    public let bundleID: String?
    public let name: String

    public init(pid: Int32, bundleID: String?, name: String) {
        self.pid = pid
        self.bundleID = bundleID
        self.name = name
    }

    /// The lock screen's app, in front while the screen is locked.
    public static let lockScreen = "com.apple.loginwindow"

    /// Terminals run what is typed, so they get at most one key per turn.
    public var isTerminal: Bool {
        guard let bundleID else { return false }
        return ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
                "net.kovidgoyal.kitty", "io.alacritty", "com.github.wez.wezterm"].contains(bundleID)
    }
}

// MARK: - Keyboard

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

    /// The line Beluga says.
    public var line: String {
        switch self {
        case .noAccessibility: return "Beluga needs Accessibility permission for this. macOS is asking now."
        case .appChanged: return "The app in front changed, so I didn't do that."
        case .secureInput: return "That's a password box, so I left it alone."
        case .noApp: return "No app is in front."
        case .screenLocked: return "The screen is locked, so I didn't type."
        }
    }
}

/// Sends keys and text to the front app. A protocol so tests use a fake.
public protocol KeyboardActions: AnyObject {
    /// nil if it is safe to act on `app` now, else why not.
    func check(_ app: FrontApp?) -> ActionBlock?
    func press(_ chords: [KeyChord]) async
    /// Puts text at the cursor. Returns false if the box did not take it.
    func insert(_ text: String) async -> Bool
    /// True if the focused element takes text. Never prompts: false while
    /// Accessibility is off.
    func focusTakesText() -> Bool
}

// MARK: - Finding places

/// Why a step stopped.
public enum StepError: Error, Equatable {
    /// A place was not there. The Brain hears why, and asks or says so.
    case notFound(String)
    /// Beluga says this line and shows the error window.
    case failed(String)
}

/// What a place holds.
public struct PlaceContent: Equatable {
    /// "clipboard", "selection in Mail": for the Brain and the live log.
    public var label: String
    public var text: String
    public var files: [URL]

    public init(label: String, text: String = "", files: [URL] = []) {
        self.label = label
        self.text = text
        self.files = files
    }
}

/// A place to come back to.
public struct Bookmark {
    public var app: FrontApp?
    /// Brings the app, window and tab back to the front.
    public var restore: () async -> Void

    public init(app: FrontApp?, restore: @escaping () async -> Void) {
        self.app = app
        self.restore = restore
    }
}

/// Finds, reads and goes to places on the Mac: apps, windows, tabs, boxes and
/// files. A protocol so tests use a fake. Call from the main actor.
@MainActor
public protocol Places: AnyObject {
    /// The app in front now (nil when it is Beluga itself).
    func frontApp() -> FrontApp?
    /// What is on screen, for the Now line. Never asks for permission.
    func screen() async -> Screen
    /// Where the user is now, to come back to after reading somewhere else.
    func bookmark() -> Bookmark

    /// Brings an app to the front, opening it if needed. False if there is
    /// no such app.
    func goTo(app: String) async throws -> Bool
    func goTo(window: String) async throws
    /// Brings a browser tab to the front, in the named browser or any.
    func goTo(tab: Place.Tab, app: String) async throws
    /// Puts the cursor in the box with this label, in the front window.
    func goTo(box: String) async throws
    /// Puts the cursor in the front window's only text box, or its one clear
    /// main box. False if there is none, or several.
    func goToMainBox() async -> Bool
    /// Brings the browser to the front, unless one is there already.
    func goToBrowser() async throws

    /// The text boxes in the front window.
    func boxes() -> [TextBox]
    /// The box with the cursor.
    func focusedBox() -> TextBox?
    /// The selected text, the focused box's text, the page's words, or
    /// Finder's selected files (their paths; `text(of:)` reads one).
    func read(_ spot: Place.Spot) throws -> PlaceContent
    /// A file's words: plain text or a PDF. nil for anything else.
    func text(of file: URL) -> String?
    /// Selects all the text in the focused box, so typing replaces it.
    func selectAll() -> Bool
    /// Puts the cursor after the text in the focused box.
    func moveToEnd() -> Bool

    /// Hands text or files to an app: its Service, else opening with it.
    /// False if the app takes neither.
    func handOver(_ content: PlaceContent, to app: String) async throws -> Bool
    /// Opens a link, in the front tab or a new one.
    func open(_ link: URL, inFrontTab: Bool) async throws
    func open(files: [URL]) async throws
    /// Presses the Send button nearest the focused box. False if there is none.
    func pressSend() async -> Bool
    /// The file with this name: the front Finder window's, else a recent one.
    func file(named name: String) -> URL?
}
