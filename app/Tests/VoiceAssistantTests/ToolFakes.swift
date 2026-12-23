import Foundation
@testable import VoiceAssistantLibrary

/// A clipboard in memory. Never touches the real one.
final class FakeClipboard: Clipboard {
    var content = ClipboardRead.empty
    private(set) var changeCount = 0

    var text: String? {
        get { if case .text(let text) = content { return text } else { return nil } }
        set { content = newValue.map { .text($0) } ?? .empty }
    }

    func read() -> ClipboardRead { content }

    @discardableResult func write(_ text: String) -> Int {
        content = .text(text)
        changeCount += 1
        return changeCount
    }

    @discardableResult func write(files: [URL]) -> Int {
        content = .files(files)
        changeCount += 1
        return changeCount
    }

    func snapshot() -> [[String: Data]] { text.map { [["text": Data($0.utf8)]] } ?? [] }
    func restore(_ items: [[String: Data]]) { text = items.first?["text"].map { String(decoding: $0, as: UTF8.self) } }
}

/// A pretend Mac: apps, tabs, boxes and files, with one place in front.
/// Never touches the real screen or keyboard.
@MainActor
final class FakeMac: Places {
    struct Spot: Equatable {
        var app: String
        var tab = ""
        var box: Int?
    }

    var here = Spot(app: "Notes")
    /// Boxes by app, or by tab title.
    var screens: [String: [TextBox]] = [:]
    var pages: [String: String] = [:]
    var tabs: [String: [String]] = [:]
    var installed = ["Notes", "Slack", "Chrome", "Mail", "Terminal", "VS Code"]
    /// Apps that open files and text themselves.
    var opens: Set<String> = ["VS Code"]
    var selection: String?
    var allSelected = false
    var selectedFiles: [URL] = []
    var files: [String: URL] = [:]
    var hasSendButton = false
    /// What happened, in order.
    var log: [String] = []

    private var screenKey: String { here.tab.isEmpty ? here.app : here.tab }

    var typed: [String] { screens[screenKey]?.compactMap(\.text) ?? [] }

    func frontApp() -> FrontApp? {
        FrontApp(pid: 1, bundleID: here.app == "Terminal" ? "com.apple.Terminal" : "test.\(here.app)", name: here.app)
    }
    func screen() async -> Screen { Screen(app: here.app) }
    func bookmark() -> Bookmark {
        let spot = here
        return Bookmark(app: frontApp()) { @MainActor in
            self.here = spot
            self.log.append("back to \(spot.app)")
        }
    }

    func goTo(app: String) async throws -> Bool {
        guard let name = installed.first(where: { $0.lowercased() == app.lowercased() }) else { return false }
        here = Spot(app: name, tab: tabs[name]?.first ?? "", box: screens[name]?.isEmpty == false ? 0 : nil)
        log.append("app \(name)")
        return true
    }
    func goTo(window: String) async throws { throw StepError.notFound("no window called \(window).") }
    func goTo(tab: Place.Tab, app: String) async throws {
        guard case .named(let name) = tab else { return }
        for (browser, titles) in tabs {
            if let index = PlaceName.title(name, in: titles) {
                here = Spot(app: browser, tab: titles[index], box: nil)
                log.append("tab \(titles[index])")
                return
            }
        }
        throw StepError.notFound("no tab called \(name).")
    }
    func goTo(box: String) async throws {
        let labels = boxes().map(\.label)
        guard let index = PlaceName.box(box, in: labels) else {
            throw StepError.notFound("no box called \(box). Boxes here: \(labels.joined(separator: ", ")).")
        }
        here.box = index
        log.append("box \(labels[index])")
    }
    func goToMainBox() async -> Bool {
        guard boxes().count == 1 else { return false }
        here.box = 0
        return true
    }
    func goToBrowser() async throws { _ = try await goTo(app: "Chrome") }

    func boxes() -> [TextBox] { screens[screenKey] ?? [] }
    func focusedBox() -> TextBox? { here.box.map { boxes()[$0] } }
    func read(_ spot: Place.Spot) throws -> PlaceContent {
        switch spot {
        case .selection:
            guard let selection else { throw StepError.notFound("nothing is selected.") }
            return PlaceContent(label: "selection", text: selection)
        case .box:
            guard let text = focusedBox()?.text else { throw StepError.notFound("no box has the cursor.") }
            return PlaceContent(label: "box", text: text)
        case .files:
            guard !selectedFiles.isEmpty else { throw StepError.notFound("no files are selected.") }
            return PlaceContent(label: "files", files: selectedFiles)
        default:
            return PlaceContent(label: "page", text: pages[screenKey] ?? "")
        }
    }
    func text(of file: URL) -> String? { try? String(contentsOf: file, encoding: .utf8) }
    func selectAll() -> Bool { allSelected = true; return true }
    func moveToEnd() -> Bool { allSelected = false; return true }
    func handOver(_ content: PlaceContent, to app: String) async throws -> Bool {
        guard opens.contains(app) else { return false }
        log.append("handed \(content.files.isEmpty ? content.text : content.files.map(\.lastPathComponent).joined(separator: ",")) to \(app)")
        return true
    }
    func open(_ link: URL, inFrontTab: Bool) async throws { log.append("open \(link.absoluteString)") }
    func open(files: [URL]) async throws { log.append("open " + files.map(\.lastPathComponent).joined(separator: ",")) }
    func pressSend() async -> Bool {
        guard hasSendButton else { return false }
        log.append("send button")
        empty()
        return true
    }
    func file(named name: String) -> URL? { files[name] }

    // What the keyboard does.
    func type(_ text: String) {
        guard let box = here.box else { log.append("typed \(text) nowhere"); return }
        let old = selection != nil || allSelected ? "" : boxes()[box].text ?? ""
        screens[screenKey]?[box].text = old + text
        selection = nil
        allSelected = false
    }
    func empty() {
        if let box = here.box { screens[screenKey]?[box].text = "" }
        allSelected = false
    }
}

/// A keyboard that types into the pretend Mac.
final class FakeKeyboard: KeyboardActions {
    let mac: FakeMac
    var block: ActionBlock?
    /// The box ignores what is typed.
    var isBroken = false
    /// Return leaves the draft in the box.
    var returnSends = true
    private(set) var pressed: [String] = []

    init(_ mac: FakeMac) { self.mac = mac }

    func check(_ app: FrontApp?) -> ActionBlock? {
        MainActor.assumeIsolated { block ?? (app == mac.frontApp() ? nil : .appChanged) }
    }
    func focusTakesText() -> Bool { MainActor.assumeIsolated { mac.focusedBox() != nil } }
    func press(_ chords: [KeyChord]) async {
        pressed += chords.map(\.name)
        await MainActor.run {
            for chord in chords where chord.name == "delete" || (chord.name == "return" && returnSends) { mac.empty() }
        }
    }
    func insert(_ text: String) async -> Bool {
        if !isBroken { await MainActor.run { mac.type(text) } }
        return true
    }
}
