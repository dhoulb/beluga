import AppKit
import VoiceAssistantLibrary

// Main application entry point
@main
struct VoiceAssistantApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    var body: some Scene {
        MenuBarExtra("Voice Assistant", image: "bubbles", menu: {
            MenuBarExtraMenu()
        })
    }
}

// Application delegate for handling app lifecycle
class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Application initialization code
        print("Voice Assistant application started")
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        // Cleanup code
        print("Voice Assistant application terminating")
    }
}

// Menu bar extra menu
struct MenuBarExtraMenu: View {
    @StateObject private var model = VoiceAssistantModel()
    
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: model.isListening ? "mic.circle.fill" : "mic.circle")
                    .foregroundColor(model.isListening ? .green : .gray)
                    .font(.system(size: 24))
                
                Text(model.isListening ? "Listening" : "Not Listening")
                    .font(.headline)
            }
            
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
            
            Divider()
            
            Button("Settings") {
                // Show settings in a separate window
                print("Opening settings...")
            }
            .disabled(true) // Placeholder - would open actual settings
            
            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
        }
        .frame(width: 200)
    }
}