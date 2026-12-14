import SwiftUI
import AppKit

// MARK: - Settings View

/// Settings: listening mode, detection, hotkey and system instructions.
/// Models live in their own window (`ModelsView`). A single grouped `Form`,
/// not a `NavigationView` (which on macOS adds a thin sidebar column).
struct SettingsView: View {
    @ObservedObject var model: VoiceAssistantModel
    @ObservedObject var setup: ModelSetup
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Listening") {
                    Picker("Listening mode", selection: $model.listeningMode) {
                        Text("Toggle").tag(ListeningMode.toggle)
                        Text("Push to talk").tag(ListeningMode.pushToTalk)
                    }
                    .pickerStyle(.radioGroup)
                    Text(model.listeningMode == .toggle
                         ? "Press the hotkey to start, press again to send."
                         : "Hold the hotkey while you speak, release to send.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    HotKeyRecorder(model: model)

                    Toggle(isOn: Binding(
                        get: { model.isDetectionActive },
                        set: { model.detectEndOfTurn = $0 }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Respond automatically")
                            Text(setup.emotionSelected
                                 ? "Respond when the emotion model hears a question (\u{201C}What fruit has its seeds on the outside?\u{201D}) or a request (\u{201C}Tell me how to prepare an avocado\u{201D}). Off: Beluga only responds when listening stops."
                                 : "Choose an Emotion model to use this.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .disabled(!setup.emotionSelected)

                    VStack(alignment: .leading, spacing: 2) {
                        Picker("Respond after pauses", selection: $model.respondAfterPauses) {
                            ForEach(PauseTimings.pauseChoices, id: \.self) { seconds in
                                Text(PauseTimings.pauseLabel(seconds: seconds)).tag(seconds)
                            }
                        }
                        Text("A backup for when the emotion model doesn't spot a question or request: after this much silence, Beluga responds anyway. Off: only the emotion model, the hotkey or Stop listening ends your turn.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Picker("Remember conversation", selection: $model.memoryMinutes) {
                            ForEach(ConversationMemory.memoryChoices, id: \.self) { minutes in
                                Text(ConversationMemory.memoryLabel(minutes: minutes)).tag(minutes)
                            }
                        }
                        Text("Start listening again within this time and Beluga carries on the conversation. Quit always forgets it.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Section("Wake word") {
                    Toggle(isOn: $model.wakeWordEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Listen for wake word")
                            Text(model.wakeWordProblem ?? "Say the word, then your question. The microphone stays on while Beluga waits for it.")
                                .font(.caption)
                                .foregroundColor(model.wakeWordProblem == nil ? .secondary : .orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    TextField("Wake word", text: $model.wakeWord, prompt: Text(WakeWord.defaultWord))
                        .disabled(!model.wakeWordEnabled)
                    Toggle(isOn: $model.keepListening) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Keep listening")
                            Text("If off, Beluga stops after every answer.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Section {
                    SystemPromptEditor(title: "Brain", text: $model.mainSystemPrompt, onReset: model.resetMainSystemPrompt)
                    SystemPromptEditor(title: "Emotion", text: $model.emotionSystemPrompt, onReset: model.resetEmotionSystemPrompt)
                } header: {
                    Text("System instructions")
                } footer: {
                    Text("Instructions each model follows. Edit or add to them; Reset restores the default.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Spacer()
                Button("Done") { onDismiss?() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(minWidth: 480, minHeight: 520)
    }
}

// MARK: - System Prompt Editor

/// A labelled, editable system instruction with a Reset button.
struct SystemPromptEditor: View {
    let title: String
    @Binding var text: String
    let onReset: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button("Reset to default", action: onReset)
                    .controlSize(.small)
            }
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 140)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Error window

/// A plain error, what Beluga heard, and "Copy input to clipboard".
struct ErrorView: View {
    let message: String
    let heard: String
    let onDismiss: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Something went wrong", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundColor(.orange)
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            VStack(alignment: .leading, spacing: 4) {
                Text("What Beluga heard")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(heard.isEmpty ? "Nothing" : heard)
                    .foregroundColor(heard.isEmpty ? .secondary : .primary)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)))
                    .textSelection(.enabled)
            }
            HStack {
                Button(copied ? "Copied" : "Copy input to clipboard") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(heard, forType: .string)
                    copied = true
                }
                .disabled(heard.isEmpty)
                Spacer()
                Button("OK", action: onDismiss)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

// MARK: - Hotkey recorder

/// Shows the hotkey; click it, then press a new combination. Esc cancels.
struct HotKeyRecorder: View {
    @ObservedObject var model: VoiceAssistantModel
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent("Hotkey") {
                HStack {
                    Button(isRecording ? "Type a shortcut…" : model.hotkey.displayString) {
                        isRecording ? stop() : start()
                    }
                    .frame(minWidth: 120)
                    Button("Reset") {
                        stop()
                        model.resetHotkey()
                    }
                    .disabled(model.hotkey == .standard && model.hotkeyError == nil)
                }
            }
            if let error = model.hotkeyError {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
            } else if isRecording {
                Text("Press the new shortcut with ⌘, ⌥ or ⌃. Esc cancels.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        model.hotkeyError = nil
        isRecording = true
        model.onRecordingHotkey?(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc
                stop()
                return nil
            }
            let shortcut = HotKeyShortcut(
                keyCode: UInt32(event.keyCode),
                modifiers: HotKeyShortcut.carbonModifiers(from: event.modifierFlags)
            )
            guard shortcut.isValid else {
                model.hotkeyError = "Use ⌘, ⌥ or ⌃ with a key."
                return nil
            }
            stop()
            model.setHotkey(shortcut)
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if isRecording {
            isRecording = false
            model.onRecordingHotkey?(false)
        }
    }
}

// MARK: - Models View

/// The Models window: runner, then the model for each role.
struct ModelsView: View {
    @ObservedObject var setup: ModelSetup
    var onDismiss: (() -> Void)? = nil
    @State private var pendingDelete: ModelChoice?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if !setup.isReady {
                    Section {
                        Label("Beluga needs a runner and a Brain model before it can talk. Set them up below.",
                              systemImage: "exclamationmark.circle.fill")
                            .foregroundColor(.orange)
                    }
                }
                if let problem = setup.problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                    }
                }

                runnerSection

                roleSection(.listening, title: "Listening",
                            detail: "Turns your speech into text. Your Mac's built-in recognition works, but a local speech model is more accurate.")
                roleSection(.emotion, title: "Emotion",
                            detail: "A small, fast model that reacts while you speak and decides when you've finished.")
                roleSection(.brain, title: "Brain",
                            detail: "A smarter model that reads everything you said and writes the spoken answer.")
                roleSection(.voice, title: "Voice",
                            detail: "Speaks the answer. Your Mac's built-in voice works, but a local voice model sounds more natural.")
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Button("Refresh") { Task { await setup.refresh() } }
                if setup.isRefreshing {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("Done") { onDismiss?() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(minWidth: 520, minHeight: 600)
        .alert(
            "Delete \(pendingDelete?.label.replacingOccurrences(of: " (local, downloaded)", with: "") ?? "model")?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { choice in
            Button("Delete", role: .destructive) { setup.delete(choice) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This removes the model from your Mac. You can download it again later.")
        }
    }

    // MARK: Runner

    private var runnerSection: some View {
        Section {
            Picker("Runner", selection: $setup.runnerKind) {
                Text("llama.cpp (local)").tag(RunnerKind.llamaCpp)
                Text("Ollama (local)").tag(RunnerKind.ollama)
            }
            .pickerStyle(.radioGroup)
            Text("OpenAI and other cloud services, coming soon (needs internet)")
                .foregroundColor(.secondary)
            HStack {
                Text(setup.isRunnerInstalled ? "\(setup.runnerKind.displayName) is installed." : "\(setup.runnerKind.displayName) is not installed.")
                    .foregroundColor(.secondary)
                Spacer()
                if let transfer = setup.transfers[ModelSetup.runnerTransferKey] {
                    TransferView(progress: transfer)
                } else if setup.isRunnerInstalled {
                    Label("Installed", systemImage: "checkmark.circle.fill").foregroundColor(.green)
                } else {
                    Button(setup.runnerKind == .ollama ? "Install…" : "Install") { setup.installRunner() }
                }
            }
        } header: {
            Text("Runner")
        } footer: {
            Text("Apps that run AI models on your Mac. Install one to get started.")
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Roles

    private func roleSection(_ role: ModelRole, title: String, detail: String) -> some View {
        let choices = setup.choices(for: role)
        let selected = setup.selectedChoice(for: role)
        return Section {
            Picker(role == .voice ? "Provider" : title, selection: Binding(
                get: { selected?.id ?? setup.selection(for: role) },
                set: { setup.select($0, for: role) }
            )) {
                ForEach(choices) { choice in
                    Text(choice.label).tag(choice.id)
                }
            }
            if let selected {
                statusRow(for: selected)
                if let builtIn = selected.builtIn, let problem = setup.builtInProblem(builtIn) {
                    Text(problem)
                        .font(.caption)
                        .foregroundColor(.orange)
                        .textSelection(.enabled)
                }
            }
            if role == .voice {
                voiceRows
            }
        } header: {
            Text(title)
        } footer: {
            Text(detail)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// "Not downloaded yet" with Download, or "Downloaded" with Delete.
    @ViewBuilder
    private func statusRow(for selected: ModelChoice) -> some View {
        let canRun = selected.builtIn != nil || setup.isRunnerInstalled
        if !selected.isInstalled, let size = selected.downloadSize {
            HStack {
                Text(canRun ? "Not downloaded yet." : "Install a runner first.")
                    .foregroundColor(.secondary)
                Spacer()
                if let transfer = setup.transfers[selected.builtIn?.id ?? selected.catalog?.id ?? selected.id] {
                    TransferView(progress: transfer)
                } else {
                    Button("Download (\(ModelCatalog.formatSize(size)))") { setup.download(selected) }
                        .disabled(!canRun)
                }
            }
        } else if selected.catalog != nil || selected.builtIn != nil || !isFixed(selected) {
            HStack {
                Label("Downloaded", systemImage: "checkmark.circle.fill").foregroundColor(.green)
                Spacer()
                if let transfer = setup.transfers[selected.id] {
                    TransferView(progress: transfer)
                } else if setup.canDelete(selected) {
                    Button("Delete", role: .destructive) { pendingDelete = selected }
                }
            }
        }
    }

    /// Voice and speed for the selected provider, and a sample.
    @ViewBuilder
    private var voiceRows: some View {
        let options = setup.voiceOptions
        if !options.isEmpty {
            Picker("Voice", selection: Binding(get: { setup.voiceID }, set: { setup.voiceID = $0 })) {
                ForEach(options) { Text($0.label).tag($0.id) }
            }
        }
        HStack {
            Text("Speed")
            Slider(value: $setup.speed, in: VoiceSpeed.range, step: 0.05)
            Text(VoiceSpeed.label(setup.speed))
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)
        }
        HStack {
            Spacer()
            Button("Play sample") { setup.playSample() }
        }
    }

    private func isFixed(_ choice: ModelChoice) -> Bool {
        choice.id == ModelCatalog.macID || choice.id == ModelCatalog.noneID
    }
}

/// "Downloading… 42%" with a small bar.
struct TransferView: View {
    let progress: TransferProgress

    var body: some View {
        HStack(spacing: 8) {
            if let fraction = progress.fraction {
                ProgressView(value: fraction).frame(width: 120)
                Text("Downloading… \(Int(fraction * 100))%").monospacedDigit()
            } else {
                ProgressView().controlSize(.small)
                Text(progress.status.isEmpty ? "Working…" : progress.status)
            }
        }
        .foregroundColor(.secondary)
    }
}

// MARK: - Windows

/// The tabs of the Beluga window.
public enum BelugaTab: String, CaseIterable {
    case settings, models, history, learn

    var title: String {
        switch self {
        case .settings: return "Settings"
        case .models: return "Models"
        case .history: return "History"
        case .learn: return "Learn"
        }
    }
}

/// Which tab the Beluga window shows.
final class BelugaTabSelection: ObservableObject {
    @Published var tab: BelugaTab = .settings
}

/// One window with Settings, Models, History and Learn as tabs. The menu
/// items open it on their tab.
struct BelugaMainView: View {
    @ObservedObject var model: VoiceAssistantModel
    @ObservedObject var selection: BelugaTabSelection
    let close: () -> Void

    var body: some View {
        TabView(selection: $selection.tab) {
            SettingsView(model: model, setup: model.modelSetup, onDismiss: close)
                .tabItem { Text(BelugaTab.settings.title) }
                .tag(BelugaTab.settings)
            ModelsView(setup: model.modelSetup, onDismiss: close)
                .tabItem { Text(BelugaTab.models.title) }
                .tag(BelugaTab.models)
            HistoryView(history: model.history)
                .tabItem { Text(BelugaTab.history.title) }
                .tag(BelugaTab.history)
            LearnView(model: model, demo: model.demo)
                .tabItem { Text(BelugaTab.learn.title) }
                .tag(BelugaTab.learn)
        }
        .padding(.top, 6)
        .frame(minWidth: 600, minHeight: 640)
        .onChange(of: selection.tab) { tab in
            if tab == .models { Task { await model.modelSetup.refresh() } }
        }
    }
}

/// Opens the Beluga window (and the error window). Each window is made once
/// and reused. (A SwiftUI sheet does not show reliably from a `MenuBarExtra`.)
public enum BelugaWindows {
    private static var windows: [String: NSWindow] = [:]
    private static let selection = BelugaTabSelection()
    /// The Beluga window's title.
    public static let mainTitle = "Beluga"

    /// Opens the Beluga window on a tab.
    public static func show(_ tab: BelugaTab, for model: VoiceAssistantModel) {
        selection.tab = tab
        show(title: mainTitle, size: NSSize(width: 620, height: 760)) { close in
            AnyView(BelugaMainView(model: model, selection: selection, close: close))
        }
        if tab == .models { Task { await model.modelSetup.refresh() } }
    }

    public static func showSettings(for model: VoiceAssistantModel) { show(.settings, for: model) }
    public static func showModels(for model: VoiceAssistantModel) { show(.models, for: model) }
    /// Past turns: what Beluga heard and answered.
    public static func showHistory(for model: VoiceAssistantModel) { show(.history, for: model) }
    public static func showLearn(for model: VoiceAssistantModel) { show(.learn, for: model) }

    /// Shows what went wrong, with a button that copies what Beluga heard.
    /// Each error replaces the last one.
    public static func showError(message: String, heard: String) {
        let title = "Beluga Error"
        windows[title]?.close()
        windows[title] = nil
        show(title: title, size: NSSize(width: 440, height: 190)) { close in
            AnyView(ErrorView(message: message, heard: heard, onDismiss: close))
        }
    }

    private static func show(title: String, size: NSSize, content: (@escaping () -> Void) -> AnyView) {
        if let existing = windows[title] {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let close: () -> Void = { windows[title]?.close() }
        let window = NSWindow(contentViewController: NSHostingController(rootView: content(close)))
        window.title = title
        window.setContentSize(size)
        window.isReleasedWhenClosed = false
        window.center()
        windows[title] = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
