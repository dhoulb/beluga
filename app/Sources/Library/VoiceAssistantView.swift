import SwiftUI

// MARK: - Main Voice Assistant View

struct VoiceAssistantView: View {
    @StateObject private var model = VoiceAssistantModel()
    @State private var showingSettings = false
    
    var body: some View {
        VStack(spacing: 10) {
            // Status indicator
            HStack {
                Image(systemName: model.isListening ? "mic.circle.fill" : "mic.circle")
                    .foregroundColor(model.isListening ? .green : .gray)
                    .font(.system(size: 24))
                
                Text(model.isListening ? "Listening" : "Not Listening")
                    .font(.headline)
            }
            
            // Toggle button
            Button(action: {
                model.toggleListening()
            }) {
                Text(model.isListening ? "Stop Listening" : "Start Listening")
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(model.isListening ? Color.red : Color.blue)
                    .foregroundColor(.white)
                    .cornerRadius(8)
            }
            
            // Settings button
            Button("Settings") {
                showingSettings = true
            }
            .padding(.top, 5)
        }
        .frame(width: 200)
        .sheet(isPresented: $showingSettings) {
            SettingsView(model: model)
        }
    }
}

// MARK: - Settings View

/// Settings form. A single grouped `Form` (not a `NavigationView`, which on
/// macOS adds a thin sidebar column and leaves the rest of the window empty).
struct SettingsView: View {
    @ObservedObject var model: VoiceAssistantModel
    @Environment(\.presentationMode) var presentationMode
    /// Invoked after "Done". Used when the view is hosted outside a sheet
    /// (e.g. in the standalone settings window opened from the menu).
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Models") {
                    Picker("Main model", selection: Binding(
                        get: { model.currentLLMEngine },
                        set: { model.setLLMEngine($0) }
                    )) {
                        ForEach(model.availableLLMEngines, id: \.self) { engine in
                            Text(engine).tag(engine)
                        }
                    }
                    Button("Refresh models from Ollama") {
                        Task {
                            await model.refreshLLMEngines()
                        }
                    }
                }

                Section("Speech") {
                    Picker("Speech to text", selection: Binding(
                        get: { model.currentSTTEngine },
                        set: { model.setSTTEngine($0) }
                    )) {
                        ForEach(model.availableSTTEngines, id: \.self) { engine in
                            Text(model.sttCapabilities[engine] ?? engine).tag(engine)
                        }
                    }
                    Picker("Text to speech", selection: Binding(
                        get: { model.currentTTSEngine },
                        set: { model.setTTSEngine($0) }
                    )) {
                        ForEach(model.availableTTSEngines, id: \.self) { engine in
                            Text(model.ttsCapabilities[engine] ?? engine).tag(engine)
                        }
                    }
                }

                Section("Listening") {
                    Picker("Pause detection", selection: $model.pauseDetection) {
                        Text("Low").tag("low")
                        Text("Medium").tag("medium")
                        Text("High").tag("high")
                    }
                    Picker("Mode", selection: $model.listeningMode) {
                        Text("Manual").tag("manual")
                        Text("Interactive").tag("interactive")
                    }
                    LabeledContent("Hotkey", value: model.hotkey)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Done") {
                    presentationMode.wrappedValue.dismiss()
                    onDismiss?()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(minWidth: 480, minHeight: 520)
    }
}

// MARK: - Settings window presentation

/// Presents the settings view in a standalone window. (A SwiftUI sheet does
/// not present reliably from inside a `MenuBarExtra` menu, so the settings
/// get their own window instead.)
public func presentBelugaSettings(for model: VoiceAssistantModel) {
    var settingsWindow: NSWindow?
    let controller = NSHostingController(
        rootView: SettingsView(model: model, onDismiss: { settingsWindow?.close() })
    )
    let window = NSWindow(contentViewController: controller)
    window.title = "Beluga Settings"
    window.setContentSize(NSSize(width: 520, height: 640))
    window.isReleasedWhenClosed = false
    settingsWindow = window
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
}

// MARK: - Preview

struct VoiceAssistantView_Previews: PreviewProvider {
    static var previews: some View {
        VoiceAssistantView()
    }
}