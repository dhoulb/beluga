import SwiftUI
import AppKit
import VoiceAssistantLibrary

/// Renders the Settings and Models windows and each notch overlay state to PNG files,
/// then quits. Lets the UI be checked without clicking or screen-recording
/// permission:
///
///     build/Beluga.app/Contents/MacOS/Beluga --snapshot /tmp/beluga-shots
///
/// Windows are drawn with `cacheDisplay`, which renders real AppKit controls
/// (SwiftUI's ImageRenderer draws Form controls as placeholders).
enum Snapshot {
    static func directory() -> URL? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--snapshot") else { return nil }
        let path = index + 1 < args.count ? args[index + 1] : NSTemporaryDirectory() + "beluga-snapshots"
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// A copy of the user's settings in a separate domain. The snapshot run
    /// switches runner for its second Models shot; doing that in the real
    /// settings briefly changed the running Beluga's runner, and showed the
    /// Ollama window on screen (2026-12-14).
    static func scratchDefaults() -> UserDefaults {
        let suite = "ai.beluga.app.snapshot"
        let scratch = UserDefaults(suiteName: suite) ?? .standard
        scratch.removePersistentDomain(forName: suite)
        let real = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "ai.beluga.app") ?? [:]
        for (key, value) in real { scratch.set(value, forKey: key) }
        return scratch
    }

    static func run(model: VoiceAssistantModel, into directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        BelugaWindows.showSettings(for: model)
        BelugaWindows.showModels(for: model)
        hideBelugaWindows()
        let setup = model.modelSetup
        let originalRunner = setup.runnerKind
        // Give the Models window time to find the runner and list models.
        after(4.0) {
            capture("Beluga Settings", "settings.png", height: 1100, into: directory)
            capture("Beluga Models", "models-\(originalRunner.rawValue).png", height: 1300, into: directory)
            // The other runner too, then put the user's choice back.
            let other: RunnerKind = originalRunner == .ollama ? .llamaCpp : .ollama
            setup.runnerKind = other
            after(4.0) {
                capture("Beluga Models", "models-\(other.rawValue).png", height: 1300, into: directory)
                setup.runnerKind = originalRunner
                NSApp.windows.filter { $0.title.hasPrefix("Beluga ") }.forEach { $0.close() }
                BelugaWindows.showError(
                    message: "The llama.cpp server isn't responding. Open Models… to check it.",
                    heard: "What fruit has its seeds on the outside"
                )
                hideBelugaWindows()
                capture("Beluga Error", "error.png", height: 190, into: directory)
                NSApp.windows.filter { $0.title == "Beluga Error" }.forEach { $0.close() }
                snapshotNotch(model: model, into: directory) {
                    print("Snapshots written to \(directory.path)")
                    setup.shutdown()
                    NSApp.terminate(nil)
                }
            }
        }
    }

    /// Draws the windows without showing them: a snapshot run must not pop
    /// up windows on the user's screen. `cacheDisplay` still renders them.
    private static func hideBelugaWindows() {
        for window in NSApp.windows where window.title.hasPrefix("Beluga ") {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
        }
    }

    /// Resizes a window so all of its form shows, then saves it.
    private static func capture(_ title: String, _ file: String, height: CGFloat, into directory: URL) {
        guard let window = NSApp.windows.first(where: { $0.title == title }) else { return }
        window.setContentSize(NSSize(width: window.frame.width, height: height))
        window.layoutIfNeeded()
        window.displayIfNeeded()
        save(window, to: directory.appendingPathComponent(file))
    }

    private static let notchStates: [(String, OverlayState)] = [
        ("notch-listening", OverlayState(isVisible: true, emoji: OverlayEmoji.listening, motion: .listening, popCount: 0)),
        ("notch-reaction", OverlayState(isVisible: true, emoji: "💀", motion: .reaction, popCount: 1)),
        ("notch-thinking", OverlayState(isVisible: true, emoji: OverlayEmoji.thinking, motion: .thinking, popCount: 1)),
        ("notch-speaking", OverlayState(isVisible: true, emoji: OverlayEmoji.speaking, motion: .speaking, popCount: 1)),
    ]

    private static func snapshotNotch(model: VoiceAssistantModel, into directory: URL, then done: @escaping () -> Void) {
        guard let screen = NotchGeometry.preferredScreen() else { return done() }
        let presentation = NotchPresentation()
        presentation.geometry = NotchGeometry(screen: screen)
        presentation.isExpanded = true

        let panel = NotchPanel()
        let hosting = NSHostingView(rootView: NotchView(model: model, presentation: presentation))
        panel.contentView = hosting
        panel.setFrame(presentation.geometry.panelFrame(on: screen), display: true)
        // Draw on grey so the black shape's edges show in the PNG.
        panel.backgroundColor = .systemGray
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        func step(_ index: Int) {
            guard index < notchStates.count else {
                panel.orderOut(nil)
                return done()
            }
            let (name, state) = notchStates[index]
            model.overlay = state
            after(0.8) {
                save(panel, to: directory.appendingPathComponent("\(name).png"))
                step(index + 1)
            }
        }
        step(0)
    }

    private static func save(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func after(_ seconds: Double, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
