import AppKit

// MARK: - App launcher

/// Finds, opens and hands things to apps. Main queue only.
public enum AppLauncher {
    /// Spoken names that are not the app's own name, by bundle ID.
    static let aliases: [String: String] = [
        "vs code": "com.microsoft.VSCode", "vscode": "com.microsoft.VSCode", "visual studio code": "com.microsoft.VSCode",
        "claude": "com.anthropic.claudefordesktop", "claude code": "com.anthropic.claudefordesktop",
        "text edit": "com.apple.TextEdit", "iterm": "com.googlecode.iterm2", "finder": "com.apple.finder",
        "settings": "com.apple.systempreferences", "system settings": "com.apple.systempreferences"
    ]

    /// The app's location: a running app first, then the Applications
    /// folders. "Chrome" finds Google Chrome.
    public static func url(for name: String) -> URL? {
        let key = PlaceName.key(name)
        guard !key.isEmpty else { return nil }
        if let bundle = aliases[key], let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) { return url }
        var found: [(name: String, url: URL)] = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app in app.bundleURL.map { (app.localizedName ?? "", $0) } }
        for folder in ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            for item in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where item.hasSuffix(".app") {
                found.append((String(item.dropLast(4)), URL(fileURLWithPath: folder).appendingPathComponent(item)))
            }
        }
        let same = found.first { PlaceName.key($0.name) == key }
        return (same ?? found.first { PlaceName.key(NowLine.shortName($0.name)) == key })?.url
    }

    /// Opens files (or nothing) with the app and brings it to the front.
    /// Returns once it is in front, or false after 3 s.
    /// `waitForFront` false only opens it (a link can't bring the browser to
    /// the front while the screen is locked).
    public static func open(_ app: URL, files: [URL] = [], waitForFront: Bool = true) async -> Bool {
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
        guard let bundle = Bundle(url: app)?.bundleIdentifier else { return true }
        return await isInFront(bundle)
    }

    /// Waits up to `seconds` for an app to be in front.
    static func isInFront(_ bundle: String, seconds: Double = 3) async -> Bool {
        for _ in 0..<Int(seconds * 10) {
            if await MainActor.run(body: { FrontApp.current()?.bundleID }) == bundle {
                // Give the window a moment to focus its text box.
                try? await Task.sleep(nanoseconds: 300_000_000)
                return true
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    /// The default web browser.
    public static var defaultBrowser: URL? {
        URL(string: "https://example.com").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
    }

    // MARK: Handing things over

    /// The menu name of the app's own Service that takes this ("Send to
    /// Claude", TextEdit's "New Window Containing Selection"), if it has one
    /// that gives nothing back.
    static func service(of app: URL, takesFiles: Bool) -> String? {
        let services = Bundle(url: app)?.object(forInfoDictionaryKey: "NSServices") as? [[String: Any]] ?? []
        return services.first { service in
            let gives = service["NSReturnTypes"] as? [String] ?? []
            let types = service["NSSendTypes"] as? [String] ?? []
            let files = service["NSSendFileTypes"] as? [String] ?? []
            guard gives.isEmpty else { return false }
            return takesFiles ? !files.isEmpty || types.contains("NSFilenamesPboardType") || types.contains("public.file-url")
                : types.contains { ["NSStringPboardType", "public.utf8-plain-text", "public.plain-text", "public.text"].contains($0) }
        }.flatMap { ($0["NSMenuItem"] as? [String: String])?["default"] }
    }

    /// True if the app says it opens plain text files.
    static func opensText(_ app: URL) -> Bool {
        let types = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? []
        return types.contains { type in
            let kinds = type["LSItemContentTypes"] as? [String] ?? [], endings = type["CFBundleTypeExtensions"] as? [String] ?? []
            return !Set(kinds).isDisjoint(with: ["public.plain-text", "public.text", "public.utf8-plain-text"]) || endings.contains("txt")
        }
    }

    /// Saves text to a file for "open this in…", in Beluga's folder.
    static func saveForOpening(_ text: String) -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let folder = support.appendingPathComponent("Beluga/opened", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = FileNames.free(near: folder.appendingPathComponent("Beluga note.txt"))
        do { try text.write(to: file, atomically: true, encoding: .utf8) } catch { return nil }
        return file
    }
}
