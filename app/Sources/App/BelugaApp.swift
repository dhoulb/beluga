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
// menu and the notch overlay share it for the whole app run.
class AppDelegate: NSObject, NSApplicationDelegate {
    let model = VoiceAssistantModel()
    private var notchOverlay: NotchOverlayController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Run as an ambient menu bar agent (no Dock icon)
        NSApp.setActivationPolicy(.accessory)
        if let directory = Snapshot.directory() {
            Snapshot.run(model: model, into: directory)
            return
        }
        notchOverlay = NotchOverlayController(model: model)
        print("Beluga application started")
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Cleanup code
        print("Beluga application terminating")
    }
}

// Menu bar extra menu
struct MenuBarExtraMenu: View {
    @ObservedObject var model: VoiceAssistantModel

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                if let emoji = model.currentStatusEmoji, model.isConversationActive {
                    Text(emoji)
                        .font(.system(size: 22))
                }
                Image(systemName: statusIcon)
                    .foregroundColor(statusColor)
                    .font(.system(size: 24))

                Text(model.statusText)
                    .font(.headline)
            }

            Button(action: {
                model.performPrimaryAction()
            }) {
                Text(model.primaryActionTitle)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(model.isListening ? Color.red : Color.blue)
                    .foregroundColor(.white)
                    .cornerRadius(8)
            }
            .disabled(model.isPipelineBusy)

            if model.isConversationActive {
                Button("End Conversation") {
                    model.endConversation()
                }
            }

            if let errorMessage = model.lastErrorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Button("Settings") {
                presentBelugaSettings(for: model)
            }

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
        }
        .frame(width: 200)
    }

    // MARK: - Status presentation

    private var statusIcon: String {
        switch model.pipelineStatus {
        case .idle:
            return model.isListening ? "mic.circle.fill" : "mic.circle"
        case .recording:
            return "mic.circle.fill"
        case .transcribing:
            return "waveform"
        case .thinking:
            return "brain.head.profile"
        case .speaking:
            return "speaker.wave.2.circle.fill"
        case .error:
            return "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch model.pipelineStatus {
        case .recording:
            return .green
        case .transcribing, .thinking, .speaking:
            return .blue
        case .error:
            return .red
        case .idle:
            return model.isListening ? .green : .gray
        }
    }
}