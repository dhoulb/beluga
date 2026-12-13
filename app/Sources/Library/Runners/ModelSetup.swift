import Foundation
import AppKit

// MARK: - Model stack

/// The resolved models for one conversation.
public struct ModelStack {
    public let client: OpenAICompatibleClient
    public let brain: String
    /// nil: no emotion model (no reactions, no detection).
    public let emotion: String?
    /// nil: Mac speech recognition only.
    public let listening: String?
    /// nil: Mac voice.
    public let voice: String?
    public let voiceName: String?
}

// MARK: - Model setup

/// The Models window's state: which runner, which model for each role,
/// what is installed, and downloads in progress. Use from the main thread.
public final class ModelSetup: ObservableObject {
    enum Key {
        static let runner = "runner"
        static func selection(_ role: ModelRole, _ runner: RunnerKind) -> String { "model.\(runner.rawValue).\(role.rawValue)" }
        static func voiceName(_ runner: RunnerKind) -> String { "voiceName.\(runner.rawValue)" }
    }

    /// The key for runner installs in `transfers`.
    public static let runnerTransferKey = "runner"

    private let defaults: UserDefaults
    private let runners: [RunnerKind: ModelRunner]

    @Published public var runnerKind: RunnerKind {
        didSet {
            defaults.set(runnerKind.rawValue, forKey: Key.runner)
            loadSelections()
            installedModels = []
            Task { await refresh() }
        }
    }
    /// Selected choice id per role, for the current runner.
    @Published public private(set) var selections: [ModelRole: String] = [:]
    /// Voice name for a TTS model that has voices (Phonon).
    @Published public var voiceName: String {
        didSet { defaults.set(voiceName, forKey: Key.voiceName(runnerKind)) }
    }
    @Published public private(set) var installedRunners: Set<RunnerKind> = []
    @Published public private(set) var installedModels: [RunnerModel] = []
    /// Downloads and installs in progress, by model id or `runnerTransferKey`.
    @Published public private(set) var transfers: [String: TransferProgress] = [:]
    /// A problem to show in the Models window (runner not starting, failed download).
    @Published public private(set) var problem: String?
    /// True until the first refresh has finished.
    @Published public private(set) var isRefreshing = false

    public init(defaults: UserDefaults = .standard, runners: [ModelRunner]? = nil) {
        self.defaults = defaults
        let list = runners ?? [LlamaCppRunner(), OllamaRunner()]
        self.runners = Dictionary(uniqueKeysWithValues: list.map { ($0.kind, $0) })
        let found = Set(list.filter { $0.isInstalled() }.map(\.kind))
        installedRunners = found
        let kind = defaults.string(forKey: Key.runner).flatMap(RunnerKind.init(rawValue:))
            ?? RunnerKind.defaultKind(llamaCppFound: found.contains(.llamaCpp), ollamaFound: found.contains(.ollama))
        runnerKind = kind
        voiceName = defaults.string(forKey: Key.voiceName(kind)) ?? "default"
        loadSelections()
    }

    private var runner: ModelRunner? { runners[runnerKind] }

    private func loadSelections() {
        var loaded: [ModelRole: String] = [:]
        for role in ModelRole.allCases {
            loaded[role] = defaults.string(forKey: Key.selection(role, runnerKind))
                ?? ModelCatalog.defaultChoiceID(for: role, runner: runnerKind)
        }
        selections = loaded
        voiceName = defaults.string(forKey: Key.voiceName(runnerKind)) ?? "default"
    }

    public func selection(for role: ModelRole) -> String {
        selections[role] ?? ModelCatalog.defaultChoiceID(for: role, runner: runnerKind)
    }

    public func select(_ choiceID: String, for role: ModelRole) {
        selections[role] = choiceID
        defaults.set(choiceID, forKey: Key.selection(role, runnerKind))
    }

    public func choices(for role: ModelRole) -> [ModelChoice] {
        ModelCatalog.choices(for: role, runner: runnerKind, installed: installedModels)
    }

    /// The choice currently selected for a role (it may not be installed).
    public func selectedChoice(for role: ModelRole) -> ModelChoice? {
        let id = selection(for: role)
        let all = choices(for: role)
        return all.first { $0.id == id } ?? all.first { $0.catalog?.matches(id) ?? false }
    }

    /// Voices of the selected voice model (empty for the Mac voice).
    public var availableVoices: [String] {
        guard let ollama = runner as? OllamaRunner,
              let model = Self.resolve(selection: selection(for: .voice), role: .voice, installed: installedModels) else { return [] }
        return ollama.voices[model] ?? []
    }

    // MARK: Readiness

    public var isRunnerInstalled: Bool { installedRunners.contains(runnerKind) }

    /// True when a conversation can start: the runner is installed and the
    /// Brain model is downloaded.
    public var isReady: Bool {
        isRunnerInstalled && Self.resolve(selection: selection(for: .brain), role: .brain, installed: installedModels) != nil
    }

    /// True when an emotion model is selected and installed.
    public var hasEmotionModel: Bool {
        Self.resolve(selection: selection(for: .emotion), role: .emotion, installed: installedModels) != nil
    }

    /// True when Emotion is set to something other than None.
    public var emotionSelected: Bool { selection(for: .emotion) != ModelCatalog.noneID }

    /// Maps a selection to an installed model id. nil for Mac, None or a
    /// model that is not installed.
    public static func resolve(selection: String, role: ModelRole, installed: [RunnerModel]) -> String? {
        if selection == ModelCatalog.macID || selection == ModelCatalog.noneID { return nil }
        let suitable = installed.filter { $0.capabilities.contains(role.capability) }
        if let exact = suitable.first(where: { $0.id == selection }) { return exact.id }
        // A recommended id like "gemma4" matches the installed "gemma4:latest".
        if !selection.contains(":"), let tagged = suitable.first(where: { $0.id == selection + ":latest" }) {
            return tagged.id
        }
        return nil
    }

    // MARK: Actions

    /// Checks which runners are installed and lists the selected runner's models.
    public func refresh() async {
        await MainActor.run {
            self.installedRunners = Set(self.runners.values.filter { $0.isInstalled() }.map(\.kind))
            self.isRefreshing = true
        }
        guard let runner, runner.isInstalled() else {
            await MainActor.run {
                self.installedModels = []
                self.isRefreshing = false
            }
            return
        }
        let kind = runner.kind
        do {
            try await runner.ensureRunning()
            let models = try await runner.listModels()
            await MainActor.run {
                guard self.runnerKind == kind else { return }
                self.installedModels = models
                self.problem = nil
                self.isRefreshing = false
            }
        } catch {
            await MainActor.run {
                guard self.runnerKind == kind else { return }
                self.problem = error.localizedDescription
                self.isRefreshing = false
            }
        }
    }

    /// Downloads the catalog model behind a choice.
    public func download(_ model: CatalogModel) {
        guard let runner, transfers[model.id] == nil else { return }
        transfers[model.id] = TransferProgress(fraction: 0, status: "Starting")
        problem = nil
        Task {
            do {
                try await runner.download(model) { update in
                    DispatchQueue.main.async { self.transfers[model.id] = update }
                }
                await MainActor.run { self.transfers[model.id] = nil }
                await refresh()
            } catch {
                await MainActor.run {
                    self.transfers[model.id] = nil
                    self.problem = error.localizedDescription
                }
            }
        }
    }

    /// True if the selected choice for a role is downloaded and Beluga can delete it.
    public func canDelete(_ choice: ModelChoice) -> Bool {
        choice.isInstalled && choice.id != ModelCatalog.macID && choice.id != ModelCatalog.noneID
            && (runner?.canDelete(modelID: choice.id) ?? false)
    }

    /// Deletes a downloaded model, then lists models again. Deleting is
    /// tracked in `transfers` like a download, so the window can show it.
    public func delete(_ choice: ModelChoice) {
        guard let runner, canDelete(choice), transfers[choice.id] == nil else { return }
        transfers[choice.id] = TransferProgress(fraction: nil, status: "Deleting…")
        problem = nil
        Task {
            do {
                try await runner.delete(modelID: choice.id)
                await MainActor.run { self.transfers[choice.id] = nil }
                await refresh()
            } catch {
                await MainActor.run {
                    self.transfers[choice.id] = nil
                    self.problem = error.localizedDescription
                }
            }
        }
    }

    /// Installs the selected runner: llama.cpp from GitHub, or opens the
    /// Ollama download page.
    public func installRunner() {
        switch runnerKind {
        case .ollama:
            NSWorkspace.shared.open(OllamaRunner.downloadPage)
        case .llamaCpp:
            guard transfers[Self.runnerTransferKey] == nil else { return }
            transfers[Self.runnerTransferKey] = TransferProgress(fraction: nil, status: "Starting")
            problem = nil
            Task {
                do {
                    try await LlamaCppInstaller.install { update in
                        DispatchQueue.main.async { self.transfers[Self.runnerTransferKey] = update }
                    }
                    await MainActor.run { self.transfers[Self.runnerTransferKey] = nil }
                    await refresh()
                } catch {
                    await MainActor.run {
                        self.transfers[Self.runnerTransferKey] = nil
                        self.problem = error.localizedDescription
                    }
                }
            }
        }
    }

    /// Starts the runner and resolves every role to an installed model.
    /// Throws when the runner or the Brain model is missing.
    public func makeStack() async throws -> ModelStack {
        guard let runner else { throw RunnerError.notInstalled(runner: runnerKind.displayName) }
        guard runner.isInstalled() else { throw RunnerError.notInstalled(runner: runnerKind.displayName) }
        try await runner.ensureRunning()
        let models = try await runner.listModels()
        await MainActor.run { self.installedModels = models }
        let picks = await MainActor.run { self.selections }
        func pick(_ role: ModelRole) -> String? {
            Self.resolve(selection: picks[role] ?? ModelCatalog.defaultChoiceID(for: role, runner: runner.kind), role: role, installed: models)
        }
        guard let brain = pick(.brain) else { throw RunnerError.noBrainModel }
        let voice = pick(.voice)
        let name = await MainActor.run { self.voiceName }
        return ModelStack(
            client: runner.client,
            brain: brain,
            emotion: pick(.emotion),
            listening: pick(.listening),
            voice: voice,
            voiceName: voice == nil ? nil : name
        )
    }

    /// Stops the llama.cpp server Beluga started. Call at quit.
    public func shutdown() {
        runners.values.forEach { $0.shutdown() }
    }
}
