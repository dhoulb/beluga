import Foundation
@testable import VoiceAssistantLibrary

/// A runner that never starts a process or touches the network.
final class FakeRunner: ModelRunner {
    let kind: RunnerKind
    var installed: Bool
    var models: [RunnerModel]
    let client = OpenAICompatibleClient(baseURL: URL(string: "http://127.0.0.1:1")!, runnerName: "Fake")

    init(_ kind: RunnerKind, installed: Bool = true, models: [RunnerModel] = []) {
        self.kind = kind
        self.installed = installed
        self.models = models
    }

    func isInstalled() -> Bool { installed }
    func ensureRunning() async throws {
        if !installed { throw RunnerError.notInstalled(runner: kind.displayName) }
    }
    func listModels() async throws -> [RunnerModel] { models }
    var deleted: [String] = []

    func download(_ model: CatalogModel, progress: @escaping (TransferProgress) -> Void) async throws {
        models.append(RunnerModel(id: model.id, capabilities: [.chat]))
    }
    func canDelete(modelID: String) -> Bool { models.contains { $0.id == modelID } }
    func delete(modelID: String) async throws {
        deleted.append(modelID)
        models.removeAll { $0.id == modelID }
    }
    func shutdown() {}
}

/// Empty `UserDefaults` of its own, so one test's settings never leak into another.
func makeTestDefaults() -> UserDefaults {
    let suite = "beluga-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

extension ModelSetup {
    static func forTesting(defaults: UserDefaults = makeTestDefaults(), runners: [ModelRunner]? = nil) -> ModelSetup {
        ModelSetup(defaults: defaults, runners: runners ?? [FakeRunner(.llamaCpp), FakeRunner(.ollama)])
    }
}

extension VoiceAssistantModel {
    /// A model with its own empty `UserDefaults` and fake runners.
    static func forTesting(defaults: UserDefaults = makeTestDefaults(), runners: [ModelRunner]? = nil) -> VoiceAssistantModel {
        VoiceAssistantModel(defaults: defaults, modelSetup: .forTesting(defaults: defaults, runners: runners),
                            history: HistoryStore(file: nil), timers: TimerStore(file: nil))
    }
}
