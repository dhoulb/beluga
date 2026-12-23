import AppKit
import ApplicationServices

// MARK: - Accessibility

/// Reads and drives other apps' windows through Accessibility. Nothing here
/// asks for the permission: without it every read is empty.
enum Accessibility {
    static var isOn: Bool { AXIsProcessTrusted() }

    /// Roles of elements that take typed text.
    static let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]

    // MARK: Attributes

    static func value(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    static func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(parent, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func elements(_ parent: AXUIElement, _ attribute: String = kAXChildrenAttribute) -> [AXUIElement] {
        value(parent, attribute) as? [AXUIElement] ?? []
    }

    static func role(_ element: AXUIElement) -> String { string(element, kAXRoleAttribute) ?? "" }

    static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }

    /// Where it is on screen, or nil.
    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = value(element, kAXPositionAttribute), let size = value(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin), AXValueGetValue(size as! AXValue, .cgSize, &frame.size) else { return nil }
        return frame
    }

    // MARK: Apps and windows

    static func app(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        // A busy app must not hold Beluga up.
        AXUIElementSetMessagingTimeout(app, 1)
        return app
    }

    static func frontWindow(of app: AXUIElement) -> AXUIElement? {
        element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute)
    }

    /// An app's windows, the front one first. `AXWindows` leaves out windows
    /// in another Space, but the app still names its front one.
    static func windows(of app: AXUIElement) -> [AXUIElement] {
        let front = [element(app, kAXFocusedWindowAttribute), element(app, kAXMainWindowAttribute)].compactMap { $0 }
        return (front + elements(app, kAXWindowsAttribute)).reduce(into: []) { windows, window in
            if !windows.contains(where: { CFEqual($0, window) }) { windows.append(window) }
        }
    }

    /// The focused element in the front app. Chrome and Electron apps hide
    /// their text boxes from Accessibility until a screen reader asks, so
    /// Beluga switches theirs on first (`switchOn`). The Mac's own answer
    /// sometimes fails (`kAXErrorCannotComplete`, macOS 27.3), so then the
    /// front app is asked.
    static func focused() -> AXUIElement? {
        let front = NSWorkspace.shared.frontmostApplication
        if let front { switchOn(front) }
        return element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute)
            ?? front.flatMap { element(app($0.processIdentifier), kAXFocusedUIElementAttribute) }
    }

    /// Process ids whose Accessibility Beluga has already switched on, and
    /// those it has already waited for.
    private static var switchedOn: Set<pid_t> = [], waitedFor: Set<pid_t> = []
    private static let lock = NSLock()

    /// Turns on a Chromium or Electron app's Accessibility tree, once per
    /// app run: `AXManualAccessibility` (Electron; other apps ignore it)
    /// and, for a Chromium browser, `AXEnhancedUserInterface`. Never that
    /// one for other apps: it can break window animations. The first time
    /// with `seconds` it waits at most that long for the page (`waitForPage`).
    static func switchOn(_ running: NSRunningApplication, seconds: TimeInterval = 1) {
        let pid = running.processIdentifier
        guard isOn, pid != ProcessInfo.processInfo.processIdentifier else { return }
        let app = app(pid)
        if lock.withLock({ switchedOn.insert(pid).inserted }) {
            let isElectron = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
            let isChromium = isChromiumBrowser(running.bundleIdentifier)
            // Chrome says this failed (`kAXErrorNotImplemented`), but it works.
            if isChromium { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
            // Nothing to wait for in other apps.
            if !isElectron, !isChromium { lock.withLock { _ = waitedFor.insert(pid) } }
        }
        guard seconds > 0, lock.withLock({ waitedFor.insert(pid).inserted }) else { return }
        waitForPage(in: app, seconds: seconds)
    }

    /// Waits until the page shows a box, or 0.25 s after it shows anything
    /// (many pages have no box), or `seconds`.
    private static func waitForPage(in app: AXUIElement, seconds: TimeInterval) {
        var end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let window = frontWindow(of: app), let page = webArea(in: window), !elements(page).isEmpty {
                if !boxes(in: window, isBrowser: true).isEmpty { return }
                end = min(end, Date().addingTimeInterval(0.25))
            }
            usleep(50_000)
        }
    }

    static func isChromiumBrowser(_ bundleID: String?) -> Bool { bundleID.map(chromiumBrowsers.contains) ?? false }

    /// Switches a Chromium browser's Accessibility on as soon as it comes to
    /// the front: Chrome takes 1 to 3 s to build a page's tree, too long for
    /// the first turn to wait. Only browsers: VS Code, for example, goes into
    /// its screen reader mode, so other apps wait for the first turn there.
    static func switchOnBrowsersEarly() {
        func prepare(_ running: NSRunningApplication?) {
            guard let running, isChromiumBrowser(running.bundleIdentifier) else { return }
            DispatchQueue.global(qos: .utility).async { switchOn(running, seconds: 0) }
        }
        prepare(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
            prepare($0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
    }

    /// Chromium browsers, which also read `AXEnhancedUserInterface`.
    static let chromiumBrowsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "com.microsoft.edgemac",
        "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        "org.chromium.Chromium"
    ]

    static func isBrowser(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return isChromiumBrowser(bundleID) || ["com.apple.Safari", "org.mozilla.firefox"].contains(bundleID)
    }

    // MARK: Searching a window

    /// Elements that match, breadth first, within limits: big web pages have
    /// tens of thousands of elements. `inside`: false skips an element's
    /// children.
    static func find(in root: AXUIElement, limit: Int = 4_000, seconds: TimeInterval = 0.3, first: Bool = false,
                     inside: (String) -> Bool = { _ in true }, where matches: (AXUIElement, String) -> Bool) -> [AXUIElement] {
        let started = Date()
        var found: [AXUIElement] = [], queue = [root], index = 0
        while index < queue.count, index < limit {
            if index % 100 == 99, Date().timeIntervalSince(started) > seconds { break }
            let element = queue[index]
            index += 1
            let role = role(element)
            if matches(element, role) {
                found.append(element)
                if first { break }
            }
            if inside(role) { queue += elements(element) }
        }
        return found
    }

    /// The page in a window: a browser tab, an email, an Electron app.
    static func webArea(in window: AXUIElement) -> AXUIElement? {
        find(in: window, limit: 1_500, first: true) { _, role in role == "AXWebArea" }.first
    }

    // MARK: Text boxes

    /// True if typing goes into it: a text role, or a web editor (an email's
    /// body) whose selected text can be replaced.
    static func isTextBox(_ element: AXUIElement, role: String) -> Bool {
        if textRoles.contains(role) {
            return isSettable(element, kAXValueAttribute) || isSettable(element, kAXSelectedTextAttribute) || isSettable(element, kAXFocusedAttribute)
        }
        return role == "AXWebArea" && isSettable(element, kAXSelectedTextAttribute)
    }

    /// A box's label: its title, the label beside it, its description or its
    /// placeholder.
    static func label(of element: AXUIElement) -> String {
        let beside = self.element(element, kAXTitleUIElementAttribute).flatMap { string($0, kAXValueAttribute) ?? string($0, kAXTitleAttribute) }
        let names = [string(element, kAXTitleAttribute), beside, string(element, kAXDescriptionAttribute), string(element, "AXPlaceholderValue")]
        let name = names.compactMap { $0?.trimmingCharacters(in: CharacterSet(charactersIn: ": \n\t")) }.first { !$0.isEmpty } ?? ""
        return String((name.components(separatedBy: .newlines).first ?? "").prefix(50))
    }

    static func textBox(_ element: AXUIElement, role: String) -> TextBox {
        let label = label(of: element)
        var text = string(element, kAXValueAttribute)
        // Google Docs types into a hidden box: its text says nothing.
        if let size = frame(element)?.size, size.width < 6 || size.height < 6 { text = nil }
        if role == "AXWebArea" { text = nil }
        let isSearch = role == "AXSearchField" || string(element, kAXSubroleAttribute) == kAXSearchFieldSubrole || label.lowercased().contains("search")
        return TextBox(label: label, text: text, isLong: (role == kAXTextAreaRole || role == "AXWebArea") && !isSearch, isSearch: isSearch)
    }

    /// The text boxes in an app's front window that can be seen. In a browser
    /// only the page's own: with no page to read there are none, because the
    /// one box left would be the address bar.
    static func boxes(in window: AXUIElement, isBrowser: Bool) -> [(element: AXUIElement, box: TextBox)] {
        guard let root = isBrowser ? webArea(in: window) : window else { return [] }
        let visible = frame(window)
        return find(in: root, inside: { !textRoles.contains($0) && $0 != kAXMenuRole }, where: { element, role in
            guard isTextBox(element, role: role), value(element, kAXEnabledAttribute) as? Bool != false else { return false }
            guard let visible, let frame = frame(element) else { return true }
            return frame.width > 5 && frame.height > 5 && visible.intersects(frame)
        }).map { ($0, textBox($0, role: role($0))) }
    }

    // MARK: Selections

    static func selectedText(in element: AXUIElement) -> String? {
        if let text = string(element, kAXSelectedTextAttribute), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        // Web pages keep their selection as text markers.
        guard let range = value(element, "AXSelectedTextMarkerRange") else { return nil }
        var text: AnyObject?
        guard AXUIElementCopyParameterizedAttributeValue(element, "AXStringForTextMarkerRange" as CFString, range, &text) == .success,
              let text = text as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    /// Selects part of a box's text: all of it, or only the end (the cursor
    /// goes there).
    static func select(in element: AXUIElement, all: Bool) -> Bool {
        guard let text = string(element, kAXValueAttribute) else { return false }
        let length = (text as NSString).length
        var range = all ? CFRange(location: 0, length: length) : CFRange(location: length, length: 0)
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    // MARK: Words on a page

    /// The words in a window: its page if it has one, else all of it.
    static func words(in root: AXUIElement) -> String {
        WindowText.collect(root: root, children: { elements($0) }, role: { role($0) }, value: { element, role in
            switch role {
            case kAXStaticTextRole, kAXTextAreaRole, kAXTextFieldRole: return string(element, kAXValueAttribute)
            case "AXHeading": return string(element, kAXValueAttribute) ?? string(element, kAXTitleAttribute)
            default: return nil
            }
        })
    }

    // MARK: Tabs

    /// A window's tabs, left to right.
    static func tabs(in window: AXUIElement) -> [(element: AXUIElement, title: String, isFront: Bool)] {
        let groups = find(in: window, limit: 1_500, inside: { $0 != "AXWebArea" }, where: { _, role in role == kAXTabGroupRole })
        for group in groups {
            let tabs = find(in: group, limit: 1_000, inside: { $0 != "AXWebArea" }, where: { element, role in
                role == kAXRadioButtonRole || role == "AXTab" || string(element, kAXSubroleAttribute) == "AXTabButton"
            }).map { tab -> (element: AXUIElement, title: String, isFront: Bool) in
                let title = [string(tab, kAXTitleAttribute), string(tab, kAXDescriptionAttribute)].compactMap { $0 }.first { !$0.isEmpty } ?? ""
                return (tab, title, (value(tab, kAXValueAttribute) as? NSNumber)?.boolValue ?? false)
            }
            if !tabs.isEmpty { return tabs }
        }
        return []
    }
}
