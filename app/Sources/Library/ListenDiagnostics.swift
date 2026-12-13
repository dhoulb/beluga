import Foundation

// MARK: - Listen diagnostics

/// Listens for a few seconds and reports what the microphone and speech
/// recognition saw. Run by `Beluga --listen-test <file>` to check the
/// microphone path without a conversation.
public enum ListenDiagnostics {
    @MainActor
    public static func run(seconds: Double, voiceProcessing: Bool) async -> String {
        var lines = ["Voice processing requested: \(voiceProcessing)"]
        do {
            try await LiveTranscriber.requestPermissions()
        } catch {
            return (lines + ["Permissions: \(error.localizedDescription)"]).joined(separator: "\n")
        }
        let transcriber = LiveTranscriber()
        transcriber.voiceProcessing = voiceProcessing
        var peak: Float = 0
        var buffers = 0
        var partials = 0
        var lastText = ""
        var errors: [String] = []
        transcriber.onLevel = { level in buffers += 1; peak = max(peak, level) }
        transcriber.onPartial = { text in partials += 1; lastText = text }
        transcriber.onRecognitionError = { error in errors.append("\(error)") }
        do {
            try transcriber.start()
        } catch {
            return (lines + ["Start: \(error.localizedDescription)"]).joined(separator: "\n")
        }
        transcriber.beginRecognition()
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        transcriber.stop()
        try? await Task.sleep(nanoseconds: 300_000_000)
        lines += [
            "Input: \(transcriber.inputFormatDescription)",
            "Buffers: \(buffers), peak level: \(String(format: "%.4f", peak))",
            "Partial results: \(partials)",
            "Text: \(lastText)",
            "Errors: \(errors.isEmpty ? "none" : errors.joined(separator: " | "))"
        ]
        return lines.joined(separator: "\n")
    }
}
