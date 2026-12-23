import SwiftUI
import VoiceAssistantLibrary

// Main application entry point
@main
struct BelugaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarExtraMenu(model: appDelegate.model)
        } label: {
            MenuBarIcon()
        }
        .menuBarExtraStyle(.menu)
    }
}

// Menu bar icon: uses the bundled `menubar.png` as a template image so macOS
// tints it correctly for light/dark menu bars. Falls back to an SF Symbol when
// the asset is not present in the bundle (e.g. running via `swift run`).
struct MenuBarIcon: View {
    var body: some View {
        if let image = Self.loadMenuBarImage() {
            Image(nsImage: image)
        } else {
            Image(systemName: "mic.circle")
        }
    }

    static func loadMenuBarImage() -> NSImage? {
        guard let url = Bundle.main.url(forResource: "menubar", withExtension: "png"),
              let image = NSImage(contentsOf: url) else {
            return nil
        }
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }
}

// Application delegate for handling app lifecycle. Owns the model, so the
// menu, the windows and the notch overlay share it for the whole app run.
class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Snapshot.directory() != nil ? Snapshot.makeModel()
        : TestHome.directory().map(TestHome.makeModel(in:)) ?? VoiceAssistantModel()
    private var notchOverlay: NotchOverlayController?
    private var timerOverlay: TimerOverlayController?
    private var hotKey: GlobalHotKey?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Run as an ambient menu bar agent (no Dock icon)
        NSApp.setActivationPolicy(.accessory)
        quitCleanlyOnSIGTERM()
        if let directory = Snapshot.directory() {
            Snapshot.run(model: model, into: directory)
            return
        }
        // The notch and the timer panel show in the test modes too, so a
        // live test looks like real use.
        notchOverlay = NotchOverlayController(model: model)
        timerOverlay = TimerOverlayController(timers: model.timers)
        model.timers.start()
        model.announceTimersWhenTheyRing()
        SystemPlaces.prepareBrowsers()
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "--turns-test"), index + 1 < args.count {
            model.errorPresenter = { message, heard in BelugaWindows.showError(message: message, heard: heard) }
            TestHome.runTurns(model: model, args: args, index: index)
            return
        }
        if let index = args.firstIndex(of: "--talk-test"), index + 1 < args.count {
            // One real turn: listen for 7 s (play speech at the Mac meanwhile),
            // end it like the hotkey, wait for the answer, quit. Timings go to
            // the latency log.
            let output = URL(fileURLWithPath: args[index + 1])
            Task { @MainActor in
                await model.modelSetup.refresh()
                model.hotkeyPressed()
                // An optional number after the file: seconds before the hotkey
                // ends the turn; 0 lets the turn end by itself.
                let seconds = index + 2 < args.count ? Double(args[index + 2]) ?? 7 : 7
                if seconds > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    model.hotkeyPressed()
                }
                for _ in 0..<60 where model.isConversationActive {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                try? "done \(model.lastErrorMessage ?? "no error")\n".write(to: output, atomically: true, encoding: .utf8)
                model.modelSetup.shutdown()
                NSApp.terminate(nil)
            }
            return
        }
        if let index = args.firstIndex(of: "--demo-test"), index + 1 < args.count {
            // Plays Learn demos out loud (one id, a comma list, or "all"),
            // like pressing "Demo it!", then quits. Writes what Beluga heard.
            let output = URL(fileURLWithPath: args[index + 1])
            let which = index + 2 < args.count ? args[index + 2] : "all"
            Task { @MainActor in
                await model.modelSetup.refresh()
                // As in real use: the Learn tab is open, so the "Try it here"
                // box exists for the edit and type demos.
                BelugaWindows.show(.learn, for: model)
                if let stack = try? await model.modelSetup.makeStack() {
                    await stack.warmUp(mainPrompt: SystemPrompts.brain(model.mainSystemPrompt))
                }
                let items: [DemoItem?] = which == "all" ? [nil]
                    : which.split(separator: ",").compactMap { id in DemoScript.items.first { $0.id == id } }
                var report = ""
                model.conversation.onScriptedTrace = { [model] step in
                    if step.hasPrefix("🧾") || step.hasPrefix("🧩") || step.hasPrefix("⚠️") || step.hasPrefix("🔧") {
                        model.demo.log.append("    " + step.prefix(300))
                    }
                }
                for item in items {
                    model.playDemo(item)
                    for _ in 0..<1200 where model.demo.isPlaying {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                    }
                    report += "\(item?.id ?? "all"): \(model.demo.errorText ?? "no error")\n"
                    report += model.demo.log.joined(separator: "\n") + "\n"
                }
                try? report.write(to: output, atomically: true, encoding: .utf8)
                model.modelSetup.shutdown()
                NSApp.terminate(nil)
            }
            return
        }
        if let index = args.firstIndex(of: "--wake-test"), index + 1 < args.count {
            // Listens for the wake word (without changing the setting), lets
            // one conversation run, then quits. Timings go to the latency log.
            let output = URL(fileURLWithPath: args[index + 1])
            Task { @MainActor in
                await model.modelSetup.refresh()
                model.allowsWakeListening = true
                model.wakeTestMode = true
                model.updateWakeListening()
                for _ in 0..<60 where !model.isConversationActive {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                let woke = model.isConversationActive
                for _ in 0..<60 where model.isConversationActive {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                let heard = model.conversation.heardText
                try? "woke \(woke) heard \"\(heard)\" \(model.lastErrorMessage ?? model.wakeWordProblem ?? "no error")\n"
                    .write(to: output, atomically: true, encoding: .utf8)
                model.modelSetup.shutdown()
                NSApp.terminate(nil)
            }
            return
        }
        if let index = args.firstIndex(of: "--listen-test"), index + 1 < args.count {
            // Listens with echo cancellation on, then off, writes a report, quits.
            let output = URL(fileURLWithPath: args[index + 1])
            Task { @MainActor in
                let on = await ListenDiagnostics.run(seconds: 8, voiceProcessing: true)
                let off = await ListenDiagnostics.run(seconds: 8, voiceProcessing: false)
                try? (on + "\n\n" + off + "\n").write(to: output, atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
            return
        }
        model.errorPresenter = { message, heard in BelugaWindows.showError(message: message, heard: heard) }
        let hotKey = GlobalHotKey(
            keyCode: model.hotkey.keyCode,
            modifiers: model.hotkey.modifiers,
            onPress: { [weak self] in self?.hotKeyPressed() },
            onRelease: { [weak self] in self?.model.hotkeyReleased() }
        )
        self.hotKey = hotKey
        model.hotkeyRegistrar = { [weak hotKey] shortcut in hotKey?.change(to: shortcut) ?? false }
        model.onRecordingHotkey = { [weak hotKey] recording in
            if recording { hotKey?.suspend() } else { hotKey?.resume() }
        }
        // First run: if Beluga cannot talk yet, show the Models window.
        Task { @MainActor in
            await model.modelSetup.pickReadyRunnerIfUnchosen()
            await model.modelSetup.refresh()
            model.warmUpModels()
            if !model.isReady {
                BelugaWindows.showModels(for: model)
            }
            model.needsSetupHandler = { [model] in BelugaWindows.showModels(for: model) }
            model.allowsWakeListening = true
            model.updateWakeListening()
        }
    }

    private func hotKeyPressed() {
        if !model.isConversationActive && !model.isReady {
            BelugaWindows.showModels(for: model)
        } else {
            model.hotkeyPressed()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.modelSetup.shutdown()
    }

    /// `kill` (SIGTERM) skips applicationWillTerminate, which would leave the
    /// llama-server running. Turn it into a normal quit.
    private var termSource: DispatchSourceSignal?

    func quitCleanlyOnSIGTERM() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApplication.shared.terminate(nil) }
        source.resume()
        termSource = source
    }
}

// Menu bar extra menu: exactly these five items.
struct MenuBarExtraMenu: View {
    @ObservedObject var model: VoiceAssistantModel

    var body: some View {
        Button(model.listenMenuTitle) {
            if model.needsSetup {
                BelugaWindows.showModels(for: model)
            } else {
                model.listenMenuSelected()
            }
        }
        Divider()
        Button("Models…") {
            BelugaWindows.showModels(for: model)
        }
        Button("Settings…") {
            BelugaWindows.showSettings(for: model)
        }
        Button("History…") {
            BelugaWindows.showHistory(for: model)
        }
        Divider()
        Button("Quit") {
            NSApplication.shared.terminate(nil)
        }
    }
}
