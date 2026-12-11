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

struct SettingsView: View {
    @ObservedObject var model: VoiceAssistantModel
    @Environment(\.presentationMode) var presentationMode
    
    var body: some View {
        NavigationView {
            Form {
                // STT Engine Section
                Section(header: Text("Speech-to-Text Engines")) {
                    ForEach(model.availableSTTEngines, id: \.self) { engine in
                        Button(action: {
                            model.setSTTEngine(engine)
                        }) {
                            HStack {
                                Text(engine)
                                Spacer()
                                if model.currentSTTEngine == engine {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                
                // LLM Engine Section
                Section(header: Text("Large Language Models")) {
                    ForEach(model.availableLLMEngines, id: \.self) { engine in
                        Button(action: {
                            model.setLLMEngine(engine)
                        }) {
                            HStack {
                                Text(engine)
                                Spacer()
                                if model.currentLLMEngine == engine {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                
                // TTS Engine Section
                Section(header: Text("Text-to-Speech Engines")) {
                    ForEach(model.availableTTSEngines, id: \.self) { engine in
                        Button(action: {
                            model.setTTSEngine(engine)
                        }) {
                            HStack {
                                Text(engine)
                                Spacer()
                                if model.currentTTSEngine == engine {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                
                // Hotkey Settings
                Section(header: Text("Hotkey")) {
                    Button("Set Hotkey") {
                        // In a real implementation, this would open the system hotkey dialog
                    }
                }
                
                // Pause Detection
                Section(header: Text("Pause Detection")) {
                    Picker("Sensitivity", selection: $model.pauseDetection) {
                        Text("Low").tag("low")
                        Text("Medium").tag("medium")
                        Text("High").tag("high")
                    }
                    .pickerStyle(MenuPickerStyle())
                }
                
                // Listening Mode
                Section(header: Text("Listening Mode")) {
                    Picker("Mode", selection: $model.listeningMode) {
                        Text("Manual").tag("manual")
                        Text("Interactive").tag("interactive")
                    }
                    .pickerStyle(MenuPickerStyle())
                }
            }
            .navigationTitle("Voice Assistant Settings")
            .navigationBarItems(trailing: Button("Done") {
                presentationMode.wrappedValue.dismiss()
            })
        }
    }
}

// MARK: - Preview

struct VoiceAssistantView_Previews: PreviewProvider {
    static var previews: some View {
        VoiceAssistantView()
    }
}