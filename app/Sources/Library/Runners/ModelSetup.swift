import Foundation
import AppKit

// MARK: - Model stack

/// How the end of a turn is transcribed. Apple's live speech always runs
/// for partial results and pauses.
public enum ListeningEngine: Equatable {
    /// The live Apple transcript is the final transcript.
    case mac
    /// A runner model transcribes the saved turn audio.
    case runner(model: String)
    /// Whisper or Parakeet in whisper.cpp transcribes the saved turn audio.
    case builtIn(BuiltInModel)
}

/// How the answer is spoken.
public enum VoiceEngine {
    /// `AVSpeechSynthesizer`. `voice` is a voice identifier, nil for the system default.
    case mac(voice: String?)
    /// A text-to-speech model (`/v1/audio/speech`): Kokoro in Beluga's own
    /// llama-server, or a runner model like Phonon.
    case model(client: OpenAICompatibleClient, model: String, voice: String?)
}

/// The resolved models for one conversation.
public struct ModelStack {
    public let client: OpenAICompatibleClient
    public let brain: String
    public let listening: ListeningEngine
    public let voice: VoiceEngine
    /// 0.75…1.5, 1 is normal.
    public let speed: Double

    /// Loads the Brain and a voice model, so the first
    /// answer does not wait for them. A cold load takes 4 to 5 seconds per
    /// model; a loaded model answers in a fraction of a second. Sends the
    /// real system prompts so the runner also caches them. Errors are
    /// ignored: this only saves time.
    public func warmUp(mainPrompt: String) async {
        let hello = [["role": "user", "content": "Hi"]]
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                // The system prompt is about 14,000 tokens: plenty to learn this Mac's speed.
                if let timing = try? await client.warm(model: brain, messages: hello, system: mainPrompt) {
                    PromptSpeed.shared.record(timing)
                }
            }
            if case .model(let voiceClient, let model, let voiceName) = voice {
                group.addTask {
                    _ = try? await voiceClient.speech(text: "Hi.", model: model, voice: voiceName, speed: speed)
                }
            }
        }
    }
}

// MARK: - Model setup

/// The Models window's state: which runner, which model for each role,
/// what is installed, and downloads in progress. Use from the main thread.
public final class ModelSetup: ObservableObject {
    enum Key {
        static let runner = "runner"
        static func selection(_ role: ModelRole, _ runner: RunnerKind) -> String { "model.\(runner.rawValue).\(role.rawValue)" }
        /// The voice picked for a voice provider (a choice id).
        static func voiceName(_ provider: String) -> String { "voiceName.\(provider)" }
        static let speed = "voice.speed"
    }

    /// The key for runner installs in `transfers`.
    public static let runnerTransferKey = "runner"

    private let defaults: UserDefaults
    private let runners: [RunnerKind: ModelRunner]

    @Published public var runnerKind: RunnerKind {
        didSet {
            // An automatic pick is not saved, so it is made again until the
            // user picks a runner themselves.
            if !isAutoPicking { defaults.set(runnerKind.rawValue, forKey: Key.runner) }
            loadSelections()
            installedModels = []
            Task { await refresh() }
        }
    }
    /// Selected choice id per role, for the current runner.
    @Published public private(set) var selections: [ModelRole: String] = [:]
    /// Speaking speed for every voice, 0.75…1.5.
    @Published public var speed: Double {
        didSet { defaults.set(speed, forKey: Key.speed) }
    }
    /// Ids of downloaded built-in models (Kokoro, Whisper, Parakeet).
    @Published public private(set) var builtInInstalled: Set<String> = []
    /// True when whisper.cpp (for Whisper and Parakeet) is installed.
    @Published public private(set) var isWhisperCppInstalled = false
    /// True when the llama.cpp found is new enough for Kokoro.
    @Published public private(set) var llamaCppSupportsKokoro = true
    /// The build of the llama.cpp found, nil if unknown.
    @Published public private(set) var llamaCppBuild: Int?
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
        let list = runners ?? [LlamaCppRunner(defaults: defaults), OllamaRunner(), LiteRTRunner(.litertNeuralEngine), LiteRTRunner(.litert)]
        self.runners = Dictionary(uniqueKeysWithValues: list.map { ($0.kind, $0) })
        let found = Set(list.filter { $0.isInstalled() }.map(\.kind))
        installedRunners = found
        let kind = defaults.string(forKey: Key.runner).flatMap(RunnerKind.init(rawValue:))
            ?? RunnerKind.defaultKind(llamaCppFound: found.contains(.llamaCpp), ollamaFound: found.contains(.ollama))
        runnerKind = kind
        let savedSpeed = defaults.double(forKey: Key.speed)
        speed = savedSpeed == 0 ? VoiceSpeed.normal : VoiceSpeed.clamp(savedSpeed)
        loadSelections()
        refreshBuiltIns()
    }

    private var runner: ModelRunner? { runners[runnerKind] }
    private var isAutoPicking = false

    /// True once the user has picked a runner (saved in UserDefaults).
    public var userPickedRunner: Bool { defaults.string(forKey: Key.runner) != nil }

    /// Until the user picks a runner, switches to the runner that already
    /// has a Brain model (see `RunnerKind.readyKind`). Call at launch.
    public func pickReadyRunnerIfUnchosen() async {
        guard !userPickedRunner else { return }
        func hasBrain(_ kind: RunnerKind) async -> Bool {
            guard let runner = runners[kind], runner.isInstalled() else { return false }
            guard (try? await runner.ensureRunning()) != nil, let models = try? await runner.listModels() else { return false }
            let selection = defaults.string(forKey: Key.selection(.brain, kind)) ?? ModelCatalog.defaultChoiceID(for: .brain, runner: kind)
            return Self.resolve(selection: selection, role: .brain, installed: models) != nil
                || models.contains { $0.capabilities.contains(.chat) }
        }
        let llamaFound = runners[.llamaCpp]?.isInstalled() ?? false
        let ollamaFound = runners[.ollama]?.isInstalled() ?? false
        let kind = RunnerKind.readyKind(
            llamaCppFound: llamaFound, ollamaFound: ollamaFound,
            llamaCppHasBrain: await hasBrain(.llamaCpp), ollamaHasBrain: await hasBrain(.ollama)
        )
        await MainActor.run {
            guard !self.userPickedRunner, self.runnerKind != kind else { return }
            self.isAutoPicking = true
            self.runnerKind = kind
            self.isAutoPicking = false
        }
    }

    private func loadSelections() {
        var loaded: [ModelRole: String] = [:]
        for role in ModelRole.allCases {
            loaded[role] = defaults.string(forKey: Key.selection(role, runnerKind))
                ?? ModelCatalog.defaultChoiceID(for: role, runner: runnerKind)
        }
        selections = loaded
    }

    public func selection(for role: ModelRole) -> String {
        selections[role] ?? ModelCatalog.defaultChoiceID(for: role, runner: runnerKind)
    }

    public func select(_ choiceID: String, for role: ModelRole) {
        selections[role] = choiceID
        defaults.set(choiceID, forKey: Key.selection(role, runnerKind))
    }

    public func choices(for role: ModelRole) -> [ModelChoice] {
        ModelCatalog.choices(for: role, runner: runnerKind, installed: installedModels,
                             builtInInstalled: builtInInstalled, whisperCppInstalled: isWhisperCppInstalled)
    }

    /// The choice currently selected for a role (it may not be installed).
    /// Falls back to the default when the saved choice is not listed.
    public func selectedChoice(for role: ModelRole) -> ModelChoice? {
        let id = selection(for: role)
        let all = choices(for: role)
        return all.first { $0.id == id } ?? all.first { $0.catalog?.matches(id) ?? false }
            ?? all.first { $0.id == ModelCatalog.defaultChoiceID(for: role, runner: runnerKind) }
    }

    // MARK: Voice

    /// The voices of the selected voice provider.
    public var voiceOptions: [VoiceOption] {
        guard let choice = selectedChoice(for: .voice) else { return [] }
        return Self.voiceOptions(for: choice, runnerVoices: (runner as? OllamaRunner)?.voices ?? [:])
    }

    /// Voices for a provider: the Mac's voices, Kokoro's preset voices, or
    /// the voices a runner reports for a model (Phonon).
    public static func voiceOptions(for choice: ModelChoice, runnerVoices: [String: [String]]) -> [VoiceOption] {
        if choice.id == ModelCatalog.macID { return MacVoices.options }
        if choice.builtIn?.engine == .kokoro { return KokoroVoices.options }
        let names = runnerVoices[choice.id] ?? []
        return names.map { VoiceOption(id: $0, label: $0.prefix(1).uppercased() + $0.dropFirst()) }
    }

    /// The default voice for a provider.
    public static func defaultVoiceID(for choice: ModelChoice, options: [VoiceOption]) -> String {
        if choice.id == ModelCatalog.macID { return MacVoices.systemDefaultID }
        if choice.builtIn?.engine == .kokoro { return KokoroVoices.defaultID }
        return options.first { $0.id == "default" }?.id ?? options.first?.id ?? ""
    }

    /// The voice picked for the selected provider.
    public var voiceID: String {
        get {
            guard let choice = selectedChoice(for: .voice) else { return "" }
            let options = voiceOptions
            let saved = defaults.string(forKey: Key.voiceName(choice.id))
            if let saved, options.contains(where: { $0.id == saved }) { return saved }
            return Self.defaultVoiceID(for: choice, options: options)
        }
        set {
            guard let choice = selectedChoice(for: .voice) else { return }
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.voiceName(choice.id))
        }
    }

    // MARK: Built-in models

    /// Checks which built-in models are downloaded and which engines are installed.
    public func refreshBuiltIns() {
        builtInInstalled = Set(BuiltInModels.all.filter { $0.isInstalled() }.map(\.id))
        isWhisperCppInstalled = WhisperCpp.isInstalled
        llamaCppSupportsKokoro = (runners[.llamaCpp] as? LlamaCppRunner)?.supportsKokoro() ?? true
        llamaCppBuild = (runners[.llamaCpp] as? LlamaCppRunner)?.build()
    }

    /// Why a built-in model cannot run yet, or nil.
    public func builtInProblem(_ model: BuiltInModel) -> String? {
        switch model.engine {
        case .whisper, .parakeet:
            return isWhisperCppInstalled ? nil
                : "\(model.displayName) runs in whisper.cpp. Install it with Homebrew: \(WhisperCpp.installCommand)"
        case .kokoro:
            if !installedRunners.contains(.llamaCpp) {
                return "Kokoro runs in llama.cpp. Choose llama.cpp above and install it, then come back."
            }
            return llamaCppSupportsKokoro ? nil
                : "Kokoro needs llama.cpp 1.1.1 or newer. Update it with Homebrew: brew upgrade llama.cpp"
        }
    }

    /// Why the selected runner cannot run on this Mac, or nil.
    public var runnerProblem: String? { runnerKind.macProblem() }

    /// Why a catalog model cannot run on this Mac, or nil.
    public func catalogProblem(_ model: CatalogModel) -> String? {
        Self.catalogProblem(model, memoryGB: ModelCatalog.macMemoryGB, llamaCppBuild: llamaCppBuild)
    }

    static func catalogProblem(_ model: CatalogModel, memoryGB: Int, llamaCppBuild: Int?) -> String? {
        if memoryGB < model.minimumMemoryGB {
            return "\(model.displayName) needs a Mac with \(model.minimumMemoryGB) GB of memory. This one has \(memoryGB) GB."
        }
        if model.runner == .llamaCpp, let llamaCppBuild, llamaCppBuild < model.minimumBuild {
            return "\(model.displayName) needs a newer llama.cpp. Update it with Homebrew: brew upgrade llama.cpp"
        }
        return nil
    }

    /// True for a model in the Hugging Face folder that other apps share.
    public func isShared(_ choice: ModelChoice) -> Bool {
        runnerKind == .llamaCpp && choice.isInstalled && choice.id.contains("/")
    }

    // MARK: Readiness

    public var isRunnerInstalled: Bool { installedRunners.contains(runnerKind) }

    /// True when a conversation can start: the runner is installed and the
    /// Brain model is downloaded.
    public var isReady: Bool {
        isRunnerInstalled && Self.resolve(selection: selection(for: .brain), role: .brain, installed: installedModels) != nil
    }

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
        // The same model under another name: "gemma-4-E4B-it" is
        // "ggml-org/gemma-4-E4B-it-GGUF:Q4_0" in the Hugging Face cache.
        let catalog = RunnerKind.allCases.flatMap { ModelCatalog.options(for: role, runner: $0) }
        guard let model = catalog.first(where: { $0.matches(selection) }) else { return nil }
        return suitable.first { model.matches($0.id) }?.id
    }

    // MARK: Actions

    /// Checks which runners are installed and lists the selected runner's models.
    public func refresh() async {
        await MainActor.run {
            self.installedRunners = Set(self.runners.values.filter { $0.isInstalled() }.map(\.kind))
            self.refreshBuiltIns()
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

    /// Downloads a choice: a built-in model, or the runner's catalog model.
    public func download(_ choice: ModelChoice) {
        if let model = choice.builtIn {
            downloadBuiltIn(model)
        } else if let catalog = choice.catalog {
            download(catalog)
        }
    }

    private func downloadBuiltIn(_ model: BuiltInModel) {
        guard transfers[model.id] == nil else { return }
        transfers[model.id] = TransferProgress(fraction: 0, status: "Starting")
        problem = nil
        Task {
            do {
                try await BuiltInStore.download(model) { update in
                    DispatchQueue.main.async { self.transfers[model.id] = update }
                }
                // llama.cpp's router only lists new folders after a restart.
                if model.engine == .kokoro { (self.runners[.llamaCpp] as? LlamaCppRunner)?.stopServer() }
                await MainActor.run {
                    self.transfers[model.id] = nil
                    self.refreshBuiltIns()
                }
            } catch {
                await MainActor.run {
                    self.transfers[model.id] = nil
                    self.problem = error.localizedDescription
                }
            }
        }
    }

    /// True if the choice is downloaded and Beluga can delete it.
    public func canDelete(_ choice: ModelChoice) -> Bool {
        if choice.builtIn != nil { return choice.isInstalled }
        // Automatic is not a model of its own: Ollama's canDelete said yes to
        // it, which would have deleted nothing or the wrong thing.
        return choice.isInstalled && ![ModelCatalog.macID, ModelCatalog.noneID, ModelCatalog.autoID].contains(choice.id)
            && (runner?.canDelete(modelID: choice.id) ?? false)
    }

    /// Deletes a downloaded model, then lists models again. Deleting is
    /// tracked in `transfers` like a download, so the window can show it.
    public func delete(_ choice: ModelChoice) {
        if let model = choice.builtIn {
            guard canDelete(choice), transfers[model.id] == nil else { return }
            if model.engine == .kokoro { (runners[.llamaCpp] as? LlamaCppRunner)?.stopServer() }
            do {
                try BuiltInStore.delete(model)
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
            refreshBuiltIns()
            return
        }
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

    /// Installs the selected runner (llama.cpp or LiteRT), or opens the
    /// Ollama download page.
    public func installRunner() {
        switch runnerKind {
        case .ollama:
            NSWorkspace.shared.open(OllamaRunner.downloadPage)
        case .llamaCpp, .litert, .litertNeuralEngine:
            guard transfers[Self.runnerTransferKey] == nil, runnerProblem == nil else { return }
            let kind = runnerKind
            transfers[Self.runnerTransferKey] = TransferProgress(fraction: nil, status: "Starting")
            problem = nil
            Task {
                do {
                    let progress: (TransferProgress) -> Void = { update in
                        DispatchQueue.main.async { self.transfers[Self.runnerTransferKey] = update }
                    }
                    if kind == .llamaCpp {
                        try await LlamaCppInstaller.install(progress: progress)
                    } else {
                        try await LiteRTInstaller.install(neuralEngine: kind == .litertNeuralEngine, progress: progress)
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
        if let runnerProblem { throw RunnerError.failedToStart(runner: runnerKind.displayName, detail: runnerProblem) }
        guard runner.isInstalled() else { throw RunnerError.notInstalled(runner: runnerKind.displayName) }
        try await runner.ensureRunning()
        let models = try await runner.listModels()
        await MainActor.run { self.installedModels = models }
        let picks = await MainActor.run { self.selections }
        func pick(_ role: ModelRole) -> String? {
            Self.resolve(selection: picks[role] ?? ModelCatalog.defaultChoiceID(for: role, runner: runner.kind), role: role, installed: models)
        }
        guard let brain = pick(.brain) else { throw RunnerError.noBrainModel }

        let (selectedListening, voiceChoice, voiceID, speed) = await MainActor.run {
            (self.selectedChoice(for: .listening), self.selectedChoice(for: .voice), self.voiceID, self.speed)
        }

        // "Automatic" becomes the best installed speech model.
        var listeningChoice = selectedListening
        if listeningChoice?.id == ModelCatalog.autoID {
            let installedIDs = Set(BuiltInModels.all.filter { $0.isInstalled() }.map(\.id))
            let id = ModelCatalog.autoListeningID(builtInInstalled: installedIDs, whisperCppInstalled: WhisperCpp.isInstalled)
            listeningChoice = BuiltInModels.model(id: id).map {
                ModelChoice(id: $0.id, label: $0.displayName, isInstalled: true, builtIn: $0)
            }
        }
        let listening: ListeningEngine
        if let model = listeningChoice?.builtIn {
            // A built-in model that cannot run falls back to Mac speech.
            listening = model.isInstalled() && WhisperCpp.binary(for: model.engine) != nil ? .builtIn(model) : .mac
        } else {
            // Listening lists only speech models: Parakeet, Whisper, Mac.
            listening = .mac
        }

        let voice = await resolveVoice(choice: voiceChoice, voiceID: voiceID, runner: runner, installed: models)

        return ModelStack(
            client: runner.client,
            brain: brain,
            listening: listening,
            voice: voice,
            speed: speed
        )
    }

    /// The voice engine for a provider. Falls back to the Mac voice when
    /// the provider cannot run.
    private func resolveVoice(choice: ModelChoice?, voiceID: String, runner: ModelRunner, installed: [RunnerModel]) async -> VoiceEngine {
        let macVoice = VoiceEngine.mac(voice: choice?.id == ModelCatalog.macID && !voiceID.isEmpty ? voiceID : nil)
        guard let choice, choice.id != ModelCatalog.macID else { return macVoice }
        if choice.builtIn?.engine == .kokoro {
            // Kokoro runs in Beluga's own llama-server, whatever the runner.
            guard choice.isInstalled, let llama = runners[.llamaCpp], llama.isInstalled() else { return macVoice }
            do {
                try await llama.ensureRunning()
            } catch {
                return macVoice
            }
            return .model(client: llama.client, model: BuiltInModels.kokoroServerID, voice: voiceID)
        }
        guard let model = Self.resolve(selection: choice.id, role: .voice, installed: installed) else { return macVoice }
        return .model(client: runner.client, model: model, voice: voiceID.isEmpty ? nil : voiceID)
    }

    private var preview: AnswerSpeaker?

    /// Speaks a short sample with the selected voice and speed.
    public func playSample() {
        preview?.stopNow()
        let choice = selectedChoice(for: .voice), voiceID = voiceID, speed = speed, installed = installedModels
        let runner = runner
        Task { @MainActor in
            var engine = VoiceEngine.mac(voice: nil)
            if let runner {
                engine = await self.resolveVoice(choice: choice, voiceID: voiceID, runner: runner, installed: installed)
            } else if choice?.id == ModelCatalog.macID, !voiceID.isEmpty {
                engine = .mac(voice: voiceID)
            }
            let speaker = makeSpeaker(for: engine, speed: speed)
            self.preview = speaker
            speaker.enqueue("Hi, I'm Beluga. This is how I sound.")
        }
    }

    /// Stops the llama.cpp server Beluga started. Call at quit.
    public func shutdown() {
        runners.values.forEach { $0.shutdown() }
    }
}
