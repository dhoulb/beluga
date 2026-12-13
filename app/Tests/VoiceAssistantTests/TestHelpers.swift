import Foundation
@testable import VoiceAssistantLibrary

extension VoiceAssistantModel {
    /// A model with its own empty `UserDefaults`, so settings saved by one
    /// test never leak into another.
    static func forTesting() -> VoiceAssistantModel {
        let suite = "beluga-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return VoiceAssistantModel(defaults: defaults)
    }
}
