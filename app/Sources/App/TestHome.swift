import AppKit
import VoiceAssistantLibrary

/// `--test-home <folder>`: the test modes run on a copy of the user's
/// settings (suite `ai.beluga.app.test`) with History and timers in that
/// folder, so a test never touches the user's own History or timers.
/// `--situation off` turns the situation line off in the copy (A/B tests).
enum TestHome {
    static func directory() -> URL? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--test-home"), index + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[index + 1], isDirectory: true)
    }

    static func makeModel(in folder: URL) -> VoiceAssistantModel {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = "ai.beluga.app.test"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        let domain = Bundle.main.bundleIdentifier ?? "ai.beluga.app"
        for (key, value) in UserDefaults.standard.persistentDomain(forName: domain) ?? [:] {
            defaults.set(value, forKey: key)
        }
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "--situation"), index + 1 < args.count {
            defaults.set(args[index + 1] != "off", forKey: Situation.enabledKey)
        }
        return VoiceAssistantModel(defaults: defaults, modelSetup: ModelSetup(defaults: defaults),
                                   history: HistoryStore(file: folder.appendingPathComponent("history.json")),
                                   timers: TimerStore(file: folder.appendingPathComponent("timers.json")))
    }

    /// `--turns-test <file> "first words" "next words" …`: runs each line as
    /// a real turn from text (no microphone; History, situation, tools and
    /// voice as usual), one after another in one conversation, then writes
    /// "done" and any error to the file and quits.
    static func runTurns(model: VoiceAssistantModel, args: [String], index: Int) {
        let output = URL(fileURLWithPath: args[index + 1])
        let turns = Array(args[(index + 2)...]).filter { !$0.hasPrefix("--") && $0 != directory()?.path }
        Task { @MainActor in
            await model.modelSetup.refresh()
            // Warm, like a Beluga that has been running a while.
            if let stack = try? await model.modelSetup.makeStack() {
                await stack.warmUp(mainPrompt: SystemPrompts.brain(model.mainSystemPrompt))
            }
            var report = ""
            for turn in turns {
                do {
                    try await model.conversation.runScripted(turn, live: true)
                } catch {
                    report += "error \(error.localizedDescription)\n"
                }
                // A timer's ring or a question back needs nothing more here.
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            report += "done \(model.lastErrorMessage ?? "no error")\n"
            try? report.write(to: output, atomically: true, encoding: .utf8)
            model.modelSetup.shutdown()
            NSApp.terminate(nil)
        }
    }
}
