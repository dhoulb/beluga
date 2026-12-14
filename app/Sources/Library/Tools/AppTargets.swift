import AppKit

// MARK: - App targets

/// "Open this in VS Code", "write this in Claude Code", "send this to
/// Slack". The Brain names the app with `{"t":"app","a":"VS Code","x":"open|write|send"}`;
/// code finds it, brings it to the front and acts. Pure parts are tested.
public enum AppTargets {
    /// Spoken names of common apps, by bundle ID. Other apps are found by
    /// their name in the Applications folders.
    public static let aliases: [String: String] = [
        "vs code": "com.microsoft.VSCode", "vscode": "com.microsoft.VSCode", "visual studio code": "com.microsoft.VSCode",
        "claude code": "com.anthropic.claudefordesktop", "claude": "com.anthropic.claudefordesktop",
        "cursor": "com.todesktop.230313mzl4w4u92", "xcode": "com.apple.dt.Xcode",
        "notes": "com.apple.Notes", "textedit": "com.apple.TextEdit", "text edit": "com.apple.TextEdit",
        "terminal": "com.apple.Terminal", "iterm": "com.googlecode.iterm2", "ghostty": "com.mitchellh.ghostty",
        "slack": "com.tinyspeck.slackmacgap", "messages": "com.apple.MobileSMS", "mail": "com.apple.mail",
        "safari": "com.apple.Safari", "chrome": "com.google.Chrome", "obsidian": "md.obsidian", "notion": "notion.id",
        "pages": "com.apple.iWork.Pages", "reminders": "com.apple.reminders"
    ]

    /// The words of a name, lower case: "VS Code" → "vs code".
    public static func key(_ name: String) -> String {
        spokenWords(name).joined(separator: " ")
    }

    /// True if the user's words name the app (so the Brain cannot pick an
    /// app on its own).
    public static func isNamed(_ name: String, in transcript: String) -> Bool {
        let wanted = key(name)
        guard !wanted.isEmpty else { return false }
        let said = " " + spokenWords(transcript).joined(separator: " ") + " "
        if said.contains(" \(wanted) ") { return true }
        // "VS Code" may be heard as "vscode" or "visual studio code".
        if let bundle = aliases[wanted] {
            return aliases.contains { $0.value == bundle && said.contains(" \($0.key) ") }
        }
        return false
    }

    /// Action words that must be in the user's words for an app tool.
    public static let actionWords: Set<String> = ["open", "write", "send", "paste", "put", "type", "tell", "ask", "give", "show"]

    /// What to do in the app: open the thing, type it, or type and send it.
    public enum Action: String {
        case open, write, send
    }

    public static func action(_ value: String) -> Action {
        Action(rawValue: value.lowercased()) ?? .write
    }
}

// MARK: - Go

/// "Open Chrome", "go to google.com", "search for flights to Cyprus", "open
/// a new tab" (Dave, 2026-12-14). Links and searches use the default browser.
public enum GoTargets {
    /// Words that ask to go somewhere.
    public static let goWords: Set<String> = ["open", "go", "tab", "switch", "launch", "start", "show", "visit", "navigate",
                                              "search", "google", "look", "find", "bring"]

    /// A link from what the Brain wrote: "google.com" → https://google.com.
    /// nil if it is not a web address.
    public static func link(_ text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(" ") else { return nil }
        if !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://") { value = "https://" + value }
        guard let url = URL(string: value), let host = url.host, host.contains(".") else { return nil }
        return url
    }

    /// A Google search for the words.
    public static func search(_ query: String) -> URL? {
        var parts = URLComponents(string: "https://www.google.com/search")
        parts?.queryItems = [URLQueryItem(name: "q", value: query)]
        return parts?.url
    }

    /// True if the user's words name the link's site ("google" for
    /// google.com), so the Brain cannot open a site of its own choosing.
    public static func linkIsNamed(_ url: URL, in transcript: String) -> Bool {
        let said = Set(spokenWords(transcript))
        let joined = spokenWords(transcript).joined()
        let host = (url.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "")
        let name = host.split(separator: ".").first.map(String.init) ?? host
        return said.contains(name) || joined.contains(host.replacingOccurrences(of: ".", with: "")) || joined.contains(name)
    }
}

/// Finds and drives apps. Main queue only.
public enum AppLauncher {
    /// The app's location, from the alias list or its name.
    public static func url(for name: String) -> URL? {
        let key = AppTargets.key(name)
        if let bundle = AppTargets.aliases[key],
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            return url
        }
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                       NSHomeDirectory() + "/Applications"]
        for folder in folders {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: folder) else { continue }
            if let match = items.first(where: { $0.hasSuffix(".app") && AppTargets.key(String($0.dropLast(4))) == key }) {
                return URL(fileURLWithPath: folder).appendingPathComponent(match)
            }
        }
        return nil
    }

    /// Opens files (or nothing) with the app and brings it to the front.
    /// Returns once it is in front, or false after 3 s.
    /// `waitForFront` false (a link) only opens it: nothing is typed after,
    /// so the browser need not come to the front (it can't while the screen
    /// is locked).
    public static func open(_ app: URL, files: [URL], waitForFront: Bool = true) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let opened: Bool = await withCheckedContinuation { continuation in
            let done: (NSRunningApplication?, Error?) -> Void = { running, _ in continuation.resume(returning: running != nil) }
            if files.isEmpty {
                NSWorkspace.shared.openApplication(at: app, configuration: configuration, completionHandler: done)
            } else {
                NSWorkspace.shared.open(files, withApplicationAt: app, configuration: configuration, completionHandler: done)
            }
        }
        guard opened, waitForFront else { return opened }
        let bundle = Bundle(url: app)?.bundleIdentifier
        for _ in 0..<30 {
            if let bundle, await MainActor.run(body: { FrontApp.current()?.bundleID }) == bundle {
                // Give the window a moment to focus its text box.
                try? await Task.sleep(nanoseconds: 400_000_000)
                return true
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return bundle == nil
    }

    /// The default web browser.
    public static var defaultBrowser: URL? {
        URL(string: "https://example.com").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
    }

    /// Opens a link in the default browser.
    public static func openLink(_ url: URL) async -> Bool {
        guard let browser = defaultBrowser else { return NSWorkspace.shared.open(url) }
        return await open(browser, files: [url], waitForFront: false)
    }

    /// Saves text to a file for "open this in…", in Beluga's folder.
    public static func saveForOpening(_ text: String, name: String = "Beluga note") -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let folder = support.appendingPathComponent("Beluga/opened", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = folder.appendingPathComponent("\(name) \(stamp).txt")
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { return nil }
        return url
    }
}
