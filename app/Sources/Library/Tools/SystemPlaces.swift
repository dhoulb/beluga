import AppKit
import ApplicationServices
import PDFKit

// MARK: - System places

/// The real Mac: finds apps, windows, tabs, boxes and files by the names
/// people say. Accessibility for everything it can; AppleScript only for
/// Finder's selected files and for loading a link in the front tab (macOS
/// asks once per app).
@MainActor
public final class SystemPlaces: Places {
    /// Longest text read from a page, a box or a file.
    nonisolated static let maxRead = 200_000

    nonisolated public init() {}

    /// Call once at launch, so a browser's page can be read on the first
    /// turn there. Does nothing without the Accessibility permission, and
    /// never asks for it.
    nonisolated public static func prepareBrowsers() { Accessibility.switchOnBrowsersEarly() }

    public func frontApp() -> FrontApp? { FrontApp.current() }

    // MARK: The Now line

    public func screen() async -> Screen {
        let open = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        guard let app = FrontApp.current() else {
            var screen = Screen()
            screen.openApps = open
            return screen
        }
        // Off the main thread: a big page takes up to a third of a second.
        return await Task.detached(priority: .userInitiated) {
            var screen = Self.look(at: app)
            screen.openApps = open
            return screen
        }.value
    }

    nonisolated static func look(at app: FrontApp) -> Screen {
        var screen = Screen(app: app.name)
        guard Accessibility.isOn else { return screen }
        let focused = Accessibility.focused()
        // Files on the desktop are selected with no window open.
        let isFinder = app.bundleID == "com.apple.finder"
        if isFinder { screen.selectedFiles = finderNames(focused) }
        guard let window = Accessibility.frontWindow(of: Accessibility.app(app.pid)) else { return screen }
        screen.window = Accessibility.string(window, kAXTitleAttribute) ?? ""
        if isFinder { return screen }
        screen.isTerminal = app.isTerminal
        let isBrowser = Accessibility.isBrowser(app.bundleID)
        let role = focused.map(Accessibility.role) ?? ""
        let inBox = focused.map { Accessibility.isTextBox($0, role: role) } ?? false
        if let selected = focused.flatMap(Accessibility.selectedText) ?? (isBrowser ? Accessibility.webArea(in: window).flatMap(Accessibility.selectedText) : nil) {
            screen.selection = .init(words: ToolText.wordCount(selected), isInBox: inBox)
        }
        guard !app.isTerminal else { return screen }
        if inBox, let focused { screen.cursor = Accessibility.textBox(focused, role: role) }
        screen.boxes = Accessibility.boxes(in: window, isBrowser: isBrowser).map(\.box.label)
        return screen
    }

    /// The names of the selected files, from the focused list.
    nonisolated static func finderNames(_ focused: AXUIElement?) -> [String] {
        guard let focused else { return [] }
        let rows = Accessibility.elements(focused, kAXSelectedRowsAttribute)
        let picked = rows.isEmpty ? Accessibility.elements(focused, kAXSelectedChildrenAttribute) : rows
        return picked.compactMap { item in
            if let name = Accessibility.string(item, "AXFilename") ?? Accessibility.string(item, kAXTitleAttribute), !name.isEmpty { return name }
            let text = Accessibility.find(in: item, limit: 40, first: true) { element, role in
                (role == kAXTextFieldRole || role == kAXStaticTextRole) && Accessibility.string(element, kAXValueAttribute)?.isEmpty == false
            }.first
            return text.flatMap { Accessibility.string($0, kAXValueAttribute) }
        }
    }

    // MARK: Coming back

    public func bookmark() -> Bookmark {
        let app = FrontApp.current()
        guard let app, Accessibility.isOn else { return Bookmark(app: app) {} }
        let focused = Accessibility.focused()
        let window = Accessibility.frontWindow(of: Accessibility.app(app.pid))
        let tab = Accessibility.isBrowser(app.bundleID) ? window.flatMap { Accessibility.tabs(in: $0).first(where: \.isFront)?.element } : nil
        return Bookmark(app: app) { @MainActor in
            if let window { AXUIElementPerformAction(window, kAXRaiseAction as CFString) }
            NSRunningApplication(processIdentifier: app.pid)?.activate(options: [.activateIgnoringOtherApps])
            if let bundle = app.bundleID { _ = await AppLauncher.isInFront(bundle) }
            if let tab { AXUIElementPerformAction(tab, kAXPressAction as CFString) }
            if let focused { AXUIElementSetAttributeValue(focused, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
        }
    }

    // MARK: Going places

    public func goTo(app name: String) async throws -> Bool {
        guard let url = AppLauncher.url(for: name) else { return false }
        if let front = FrontApp.current()?.bundleID, front == Bundle(url: url)?.bundleIdentifier { return true }
        guard await AppLauncher.open(url) else { throw StepError.failed("I couldn't open \(name).") }
        return true
    }

    /// Open apps, the one in front first.
    private var openApps: [NSRunningApplication] {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let open = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        return open.filter { $0.processIdentifier == front } + open.filter { $0.processIdentifier != front }
    }

    public func goTo(window name: String) async throws {
        try needsAccessibility()
        for running in openApps {
            let windows = Accessibility.windows(of: Accessibility.app(running.processIdentifier))
            guard let index = PlaceName.title(name, in: windows.map { Accessibility.string($0, kAXTitleAttribute) ?? "" }) else { continue }
            return try await show(windows[index], of: running)
        }
        throw StepError.notFound("no window called \(name).")
    }

    private func show(_ window: AXUIElement, of running: NSRunningApplication) async throws {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        guard running.processIdentifier != NSWorkspace.shared.frontmostApplication?.processIdentifier else { return await settle() }
        running.activate(options: [.activateIgnoringOtherApps])
        guard let bundle = running.bundleIdentifier, await AppLauncher.isInFront(bundle) else {
            throw StepError.failed("I couldn't open \(running.localizedName ?? "that").")
        }
    }

    private func settle() async { try? await Task.sleep(nanoseconds: 300_000_000) }

    public func goTo(tab: Place.Tab, app name: String) async throws {
        try needsAccessibility()
        let bundle = name.isEmpty ? nil : AppLauncher.url(for: name).flatMap { Bundle(url: $0)?.bundleIdentifier }
        let browsers = openApps.filter { bundle == nil ? Accessibility.isBrowser($0.bundleIdentifier) : $0.bundleIdentifier == bundle }
        guard !browsers.isEmpty else { throw StepError.notFound("no browser is open.") }
        for running in browsers {
            // Tabs show at once: no long wait for the page's boxes.
            Accessibility.switchOn(running, seconds: 0.15)
            for window in Accessibility.windows(of: Accessibility.app(running.processIdentifier)) {
                let tabs = Accessibility.tabs(in: window)
                guard !tabs.isEmpty else { continue }
                let front = tabs.firstIndex(where: \.isFront) ?? 0
                let index: Int?
                switch tab {
                case .named(let title): index = PlaceName.title(title, in: tabs.map(\.title))
                case .number(let number): index = tabs.indices.contains(number - 1) ? number - 1 : nil
                case .next: index = (front + 1) % tabs.count
                case .previous: index = (front + tabs.count - 1) % tabs.count
                case .last: index = tabs.count - 1
                case .new: index = nil
                }
                if let index {
                    AXUIElementPerformAction(tabs[index].element, kAXPressAction as CFString)
                    return try await show(window, of: running)
                }
                // A position means the front window's tabs.
                if case .number(let number) = tab { throw StepError.notFound("no tab \(number). There are \(tabs.count).") }
            }
        }
        if case .named(let title) = tab { throw StepError.notFound("no tab called \(title).") }
        throw StepError.notFound("I can't see the tabs in \(browsers[0].localizedName ?? "that browser").")
    }

    public func goToBrowser() async throws {
        if Accessibility.isBrowser(FrontApp.current()?.bundleID) { return }
        guard let browser = AppLauncher.defaultBrowser, await AppLauncher.open(browser) else { throw StepError.failed("I couldn't open the browser.") }
    }

    // MARK: Boxes

    private func foundBoxes() -> [(element: AXUIElement, box: TextBox)] {
        guard Accessibility.isOn, let app = FrontApp.current() else { return [] }
        if let running = NSRunningApplication(processIdentifier: app.pid) { Accessibility.switchOn(running) }
        guard let window = Accessibility.frontWindow(of: Accessibility.app(app.pid)) else { return [] }
        return Accessibility.boxes(in: window, isBrowser: Accessibility.isBrowser(app.bundleID))
    }

    public func boxes() -> [TextBox] { foundBoxes().map(\.box) }

    public func goTo(box name: String) async throws {
        try needsAccessibility()
        // A page that has just opened may still be loading its boxes.
        for attempt in 0..<4 {
            let found = foundBoxes()
            if let index = PlaceName.box(name, in: found.map(\.box.label)) {
                guard await focus(found[index].element) else { throw StepError.failed("I couldn't get to the \(name) box.") }
                return
            }
            let labels = found.map(\.box.label).filter { !$0.isEmpty }
            if attempt == 3 || (attempt == 1 && !labels.isEmpty) {
                throw StepError.notFound("no box called \(name)." + (labels.isEmpty ? "" : " Boxes here: \(labels.joined(separator: ", "))."))
            }
            await settle()
        }
    }

    public func goToMainBox() async -> Bool {
        let found = foundBoxes()
        let long = found.filter(\.box.isLong)
        guard let box = found.count == 1 ? found[0] : long.count == 1 ? long[0] : nil else { return false }
        return await focus(box.element)
    }

    /// Puts the cursor in a box, and checks it got there.
    private func focus(_ element: AXUIElement) async -> Bool {
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        for attempt in 0..<8 {
            if let focused = Accessibility.focused(), CFEqual(focused, element) || Accessibility.value(element, kAXFocusedAttribute) as? Bool == true { return true }
            if attempt == 3 { AXUIElementPerformAction(element, kAXPressAction as CFString) }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
        return false
    }

    public func focusedBox() -> TextBox? {
        guard Accessibility.isOn, let focused = Accessibility.focused() else { return nil }
        let role = Accessibility.role(focused)
        return Accessibility.isTextBox(focused, role: role) ? Accessibility.textBox(focused, role: role) : nil
    }

    public func selectAll() -> Bool {
        Accessibility.isOn && Accessibility.focused().map { Accessibility.select(in: $0, all: true) } == true
    }

    public func moveToEnd() -> Bool {
        Accessibility.isOn && Accessibility.focused().map { Accessibility.select(in: $0, all: false) } == true
    }

    // MARK: Reading

    public func read(_ spot: Place.Spot) throws -> PlaceContent {
        guard let app = FrontApp.current() else { throw StepError.failed("No app is in front.") }
        if spot == .files { return try finderFiles() }
        try needsAccessibility()
        let focused = Accessibility.focused()
        let window = Accessibility.frontWindow(of: Accessibility.app(app.pid))
        switch spot {
        case .selection:
            if app.bundleID == "com.apple.finder" { return try finderFiles() }
            let page = window.flatMap(Accessibility.webArea)
            guard let text = focused.flatMap(Accessibility.selectedText) ?? page.flatMap(Accessibility.selectedText) else {
                throw StepError.notFound("nothing is selected.")
            }
            return PlaceContent(label: "selection", text: String(text.prefix(Self.maxRead)))
        case .box, .cursor, .end:
            guard let focused, Accessibility.isTextBox(focused, role: Accessibility.role(focused)) else { throw StepError.notFound("no box has the cursor.") }
            let text = Accessibility.string(focused, kAXValueAttribute) ?? Accessibility.words(in: focused)
            return PlaceContent(label: "box", text: String(text.prefix(Self.maxRead)))
        default:
            if app.isTerminal, let focused, let text = Accessibility.string(focused, kAXValueAttribute) {
                return PlaceContent(label: "page", text: WindowText.lastLines(text))
            }
            guard let window else { throw StepError.failed("I can't read this window.") }
            let area = Accessibility.webArea(in: window)
            var text = Accessibility.words(in: area ?? window)
            if Accessibility.isBrowser(app.bundleID) {
                // The title and link too, so "copy the link to this page" works.
                let link = area.flatMap { Accessibility.value($0, kAXURLAttribute) }.flatMap { ($0 as? URL)?.absoluteString ?? $0 as? String }
                text = [Accessibility.string(window, kAXTitleAttribute), link].compactMap { $0 }.joined(separator: "\n") + "\n\n" + text
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StepError.failed("I can't read this window.") }
            return PlaceContent(label: "page", text: text)
        }
    }

    public func text(of file: URL) -> String? {
        if file.pathExtension.lowercased() == "pdf" { return PDFDocument(url: file)?.string.map { String($0.prefix(Self.maxRead)) } }
        if ["docx", "doc", "rtf", "rtfd", "odt", "pages"].contains(file.pathExtension.lowercased()) {
            return (try? NSAttributedString(url: file, options: [:], documentAttributes: nil)).map { String($0.string.prefix(Self.maxRead)) }
        }
        guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 2_000_000 else { return nil }
        return (try? String(contentsOf: file, encoding: .utf8)).map { String($0.prefix(Self.maxRead)) }
    }

    /// Finder's selected files, with their paths.
    private func finderFiles() throws -> PlaceContent {
        let paths = Self.script("""
        tell application "Finder"
            set out to ""
            repeat with f in (get selection as alias list)
                set out to out & POSIX path of f & linefeed
            end repeat
            return out
        end tell
        """)?.components(separatedBy: .newlines).filter { !$0.isEmpty } ?? []
        guard !paths.isEmpty else { throw StepError.notFound("no files are selected in Finder.") }
        return PlaceContent(label: "files", files: paths.map { URL(fileURLWithPath: $0) })
    }

    private static func script(_ source: String) -> String? {
        var error: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error), error == nil else { return nil }
        return result.stringValue ?? ""
    }

    private func needsAccessibility() throws {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else { throw StepError.failed(ActionBlock.noAccessibility.line) }
    }

    // MARK: Opening

    public func open(_ link: URL, inFrontTab: Bool) async throws {
        if inFrontTab, let bundle = FrontApp.current()?.bundleID, Accessibility.isBrowser(bundle) {
            // The link is quoted for AppleScript: a URL holds no quotes.
            let link = link.absoluteString.replacingOccurrences(of: "\"", with: "%22").replacingOccurrences(of: "\\", with: "%5C")
            let tab = bundle == "com.apple.Safari" ? "front document" : "active tab of front window"
            if Self.script("tell application id \"\(bundle)\" to set URL of \(tab) to \"\(link)\"") != nil { return }
        }
        guard let browser = AppLauncher.defaultBrowser, await AppLauncher.open(browser, files: [link], waitForFront: false) else {
            throw StepError.failed("I couldn't open that.")
        }
        // So a next step types there. Never while the screen is locked.
        if let bundle = Bundle(url: browser)?.bundleIdentifier { _ = await AppLauncher.isInFront(bundle, seconds: 1.5) }
    }

    public func open(files: [URL]) async throws {
        for file in files where !NSWorkspace.shared.open(file) { throw StepError.failed("I couldn't open \(file.lastPathComponent).") }
        await settle()
    }

    public func handOver(_ content: PlaceContent, to name: String) async throws -> Bool {
        guard let app = AppLauncher.url(for: name) else {
            // People call a site an app: "Trello" may be a tab, which takes
            // nothing by itself, so it is typed there.
            throw StepError.notFound("no app called \(name).")
        }
        if let service = AppLauncher.service(of: app, takesFiles: !content.files.isEmpty) {
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("ai.beluga.handover"))
            pasteboard.clearContents()
            if content.files.isEmpty { pasteboard.setString(content.text, forType: .string) } else { pasteboard.writeObjects(content.files as [NSURL]) }
            if NSPerformService(service, pasteboard) {
                if let bundle = Bundle(url: app)?.bundleIdentifier { _ = await AppLauncher.isInFront(bundle, seconds: 2) }
                return true
            }
        }
        if !content.files.isEmpty {
            guard await AppLauncher.open(app, files: content.files) else { throw StepError.failed("I couldn't open that in \(name).") }
            return true
        }
        guard AppLauncher.opensText(app), let file = AppLauncher.saveForOpening(content.text) else { return false }
        guard await AppLauncher.open(app, files: [file]) else { throw StepError.failed("I couldn't open that in \(name).") }
        return true
    }

    public func pressSend() async -> Bool {
        guard Accessibility.isOn, let app = FrontApp.current(), let window = Accessibility.frontWindow(of: Accessibility.app(app.pid)) else { return false }
        let names: Set<String> = ["send", "send message", "send now", "send reply", "send email"]
        let buttons = Accessibility.find(in: window) { element, role in
            guard role == kAXButtonRole, Accessibility.value(element, kAXEnabledAttribute) as? Bool != false else { return false }
            return [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].contains { attribute in
                Accessibility.string(element, attribute).map { names.contains(PlaceName.key($0)) } == true
            }
        }
        // Several chats may be open: the one nearest the cursor's box.
        let box = Accessibility.focused().flatMap(Accessibility.frame)
        let nearest = buttons.min { distance($0, box) < distance($1, box) }
        return nearest.map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success } ?? false
    }

    private func distance(_ element: AXUIElement, _ box: CGRect?) -> CGFloat {
        guard let box, let frame = Accessibility.frame(element) else { return .greatestFiniteMagnitude }
        return hypot(frame.midX - box.midX, frame.midY - box.midY)
    }

    // MARK: Files

    /// A path in the home folder, or the newest file with this name on the
    /// Desktop, in Downloads, Documents or the home folder, else anywhere
    /// Spotlight finds it. "todo" finds todo.txt. Never hidden files.
    public func file(named name: String) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("..") else { return nil }
        if name.contains("/") {
            let path = (name as NSString).expandingTildeInPath
            let file = path.hasPrefix("/") ? URL(fileURLWithPath: path) : home.appendingPathComponent(path)
            guard file.path.hasPrefix(home.path + "/"), !file.path.contains("/."), FileManager.default.fileExists(atPath: file.path) else { return nil }
            return file
        }
        let folders = ["Desktop", "Downloads", "Documents", ""].map { $0.isEmpty ? home : home.appendingPathComponent($0) }
        let files = folders.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? [] }
        return newest(files, named: name) ?? newest(spotlight(name, in: home), named: name)
    }

    private func newest(_ files: [URL], named name: String) -> URL? {
        let wanted = PlaceName.key(name)
        let same = files.filter { PlaceName.key($0.lastPathComponent) == wanted }
        let found = same.isEmpty ? files.filter { PlaceName.key($0.deletingPathExtension().lastPathComponent) == wanted } : same
        func date(_ file: URL) -> Date { (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        return found.max { date($0) < date($1) }
    }

    private func spotlight(_ name: String, in home: URL) -> [URL] {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = ["-onlyin", home.path, "-name", name]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { if process.isRunning { process.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
            .filter { !$0.path.contains("/.") && !$0.path.contains("/Library/") }
    }
}
