import Foundation

// MARK: - Engine Errors

/// Errors surfaced by the voice pipeline engines.
public enum VoiceEngineError: LocalizedError {
    /// The user denied speech-recognition authorization.
    case speechAuthorizationDenied
    /// Speech recognition is not available on this system.
    case speechRecognitionUnavailable
    /// The user denied microphone access.
    case microphoneAccessDenied
    /// Audio recording could not be started or stopped.
    case recordingFailed

    public var errorDescription: String? {
        switch self {
        case .speechAuthorizationDenied:
            return "Speech recognition permission was denied. Enable it in System Settings → Privacy & Security → Speech Recognition."
        case .speechRecognitionUnavailable:
            return "Speech recognition is not available on this system right now."
        case .microphoneAccessDenied:
            return "Microphone access was denied. Enable it in System Settings → Privacy & Security → Microphone."
        case .recordingFailed:
            return "Audio recording failed to start or stop."
        }
    }
}
