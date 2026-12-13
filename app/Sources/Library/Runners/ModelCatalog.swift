import Foundation

// MARK: - Roles

/// The four jobs a model does in Beluga.
public enum ModelRole: String, CaseIterable, Identifiable {
    case listening, emotion, brain, voice
    public var id: String { rawValue }

    /// The capability a model needs for this role.
    var capability: ModelCapability {
        switch self {
        case .listening: return .transcription
        case .emotion, .brain: return .chat
        case .voice: return .speech
        }
    }
}

// MARK: - Catalog model

/// A model Beluga recommends and can download.
public struct CatalogModel: Equatable, Identifiable {
    /// The id the runner uses once installed (Ollama tag or llama.cpp folder name).
    public let id: String
    public let displayName: String
    public let runner: RunnerKind
    /// Rough download size in bytes, shown before downloading.
    public let approximateSize: Int64
    /// llama.cpp only: Hugging Face repo and the files to fetch into
    /// `models/<id>/`. An `mmproj-…` file adds audio and image input.
    public let huggingFaceRepo: String?
    public let files: [String]

    public init(id: String, displayName: String, runner: RunnerKind, approximateSize: Int64, huggingFaceRepo: String? = nil, files: [String] = []) {
        self.id = id
        self.displayName = displayName
        self.runner = runner
        self.approximateSize = approximateSize
        self.huggingFaceRepo = huggingFaceRepo
        self.files = files
    }

    /// True if an installed model id is this model. Ollama adds `:latest`
    /// to a tag with no version.
    public func matches(_ installedID: String) -> Bool {
        installedID == id || (!id.contains(":") && installedID == id + ":latest")
    }

    /// Download URL for one Hugging Face file.
    public func downloadURL(for file: String) -> URL? {
        guard let huggingFaceRepo else { return nil }
        return URL(string: "https://huggingface.co/\(huggingFaceRepo)/resolve/main/\(file)")
    }
}

// MARK: - Picker choice

/// One option in a Models window picker.
public struct ModelChoice: Equatable, Identifiable {
    public let id: String
    public let label: String
    /// True for "Mac …" and "None" and for installed models.
    public let isInstalled: Bool
    /// Set when the runner can download this choice.
    public let catalog: CatalogModel?
    /// Set for a model Beluga runs itself (Kokoro, Whisper, Parakeet).
    public let builtIn: BuiltInModel?

    public init(id: String, label: String, isInstalled: Bool, catalog: CatalogModel? = nil, builtIn: BuiltInModel? = nil) {
        self.id = id
        self.label = label
        self.isInstalled = isInstalled
        self.catalog = catalog
        self.builtIn = builtIn
    }

    /// The download size, if Beluga can download this choice.
    public var downloadSize: Int64? { catalog?.approximateSize ?? builtIn?.approximateSize }
}

// MARK: - Catalog

public enum ModelCatalog {
    /// Choice id for the Mac's own speech recognition or voice.
    public static let macID = "mac"
    /// Listening: the best installed speech model (see `autoListeningID`).
    public static let autoID = "auto"

    /// What "Automatic" listening uses: Parakeet if downloaded, else a
    /// downloaded Whisper model, else Mac speech (free, needs no download).
    /// Parakeet and Whisper need whisper.cpp.
    public static func autoListeningID(builtInInstalled: Set<String>, whisperCppInstalled: Bool) -> String {
        guard whisperCppInstalled else { return macID }
        let order = [BuiltInModels.parakeet.id] + BuiltInModels.all.filter { $0.engine == .whisper }.map(\.id)
        return order.first { builtInInstalled.contains($0) } ?? macID
    }
    /// Choice id for "no emotion model".
    public static let noneID = "none"

    /// The models Beluga offers to download for a role, best first. The
    /// first one is the default. Kept short on purpose: small, well-known
    /// models that run well on a Mac.
    public static func options(for role: ModelRole, runner: RunnerKind) -> [CatalogModel] {
        switch (role, runner) {
        case (.emotion, .ollama):
            return [
                ollama("gemma3:1b", "Gemma 3 1B", 815_000_000),
                ollama("gemma3:270m", "Gemma 3 270M", 292_000_000),
                ollama("qwen3:0.6b", "Qwen 3 0.6B", 523_000_000),
                ollama("qwen3.5:0.8b", "Qwen 3.5 0.8B", 1_320_000_000),
                ollama("llama3.2:1b", "Llama 3.2 1B", 1_320_000_000),
                ollama("granite4:350m", "Granite 4 350M", 708_000_000)
            ]
        case (.emotion, .llamaCpp):
            return [
                gguf("gemma-3-1b-it", "Gemma 3 1B", 806_000_000, "ggml-org/gemma-3-1b-it-GGUF", ["gemma-3-1b-it-Q4_K_M.gguf"]),
                gguf("gemma-3-270m-it", "Gemma 3 270M", 292_000_000, "ggml-org/gemma-3-270m-it-GGUF", ["gemma-3-270m-it-Q8_0.gguf"]),
                gguf("Qwen3-0.6B", "Qwen 3 0.6B", 429_000_000, "ggml-org/Qwen3-0.6B-GGUF", ["Qwen3-0.6B-Q4_0.gguf"]),
                gguf("Qwen3.5-0.8B", "Qwen 3.5 0.8B", 533_000_000, "unsloth/Qwen3.5-0.8B-GGUF", ["Qwen3.5-0.8B-Q4_K_M.gguf"]),
                gguf("Llama-3.2-1B-Instruct", "Llama 3.2 1B", 808_000_000, "unsloth/Llama-3.2-1B-Instruct-GGUF", ["Llama-3.2-1B-Instruct-Q4_K_M.gguf"])
            ]
        case (.brain, .ollama):
            return [
                ollama("gemma4", "Gemma 4", 6_580_000_000),
                ollama("gemma4:e2b", "Gemma 4 E2B", 4_590_000_000),
                ollama("gemma4:12b", "Gemma 4 12B", 8_020_000_000),
                ollama("gemma3:4b", "Gemma 3 4B", 3_350_000_000),
                ollama("gemma3:12b", "Gemma 3 12B", 8_160_000_000),
                ollama("qwen3.5:4b", "Qwen 3.5 4B", 3_320_000_000),
                ollama("qwen3.5:9b", "Qwen 3.5 9B", 6_550_000_000),
                ollama("llama3.2:3b", "Llama 3.2 3B", 2_020_000_000),
                ollama("ministral-3:8b", "Ministral 3 8B", 6_020_000_000)
            ]
        case (.brain, .llamaCpp):
            return [
                gemma4E4B,
                gemma4E2B,
                gguf("gemma-4-12B-it", "Gemma 4 12B", 7_220_000_000, "ggml-org/gemma-4-12B-it-GGUF", ["gemma-4-12B-it-Q4_0.gguf"]),
                gguf("gemma-3-4b-it", "Gemma 3 4B", 2_490_000_000, "ggml-org/gemma-3-4b-it-GGUF", ["gemma-3-4b-it-Q4_K_M.gguf"]),
                gguf("gemma-3-12b-it", "Gemma 3 12B", 7_300_000_000, "ggml-org/gemma-3-12b-it-GGUF", ["gemma-3-12b-it-Q4_K_M.gguf"]),
                gguf("Qwen3.5-4B", "Qwen 3.5 4B", 2_740_000_000, "unsloth/Qwen3.5-4B-GGUF", ["Qwen3.5-4B-Q4_K_M.gguf"]),
                gguf("Qwen3.5-9B", "Qwen 3.5 9B", 5_680_000_000, "unsloth/Qwen3.5-9B-GGUF", ["Qwen3.5-9B-Q4_K_M.gguf"]),
                gguf("Llama-3.2-3B-Instruct", "Llama 3.2 3B", 2_020_000_000, "unsloth/Llama-3.2-3B-Instruct-GGUF", ["Llama-3.2-3B-Instruct-Q4_K_M.gguf"])
            ]
        case (.listening, .ollama):
            return [ollama("gemma4:e2b", "Gemma 4 E2B", 4_590_000_000)]
        case (.listening, .llamaCpp):
            return [gemma4E2B]
        case (.voice, .ollama):
            // Apache 2.0. The `phonon:40m-*` tags are CC BY-NC, so not used.
            return [ollama("phonon", "Phonon", 112_000_000)]
        case (.voice, .llamaCpp):
            return []
        }
    }

    /// The default downloadable model for a role, if any.
    public static func recommended(for role: ModelRole, runner: RunnerKind) -> CatalogModel? {
        options(for: role, runner: runner).first
    }

    /// Gemma 4 with its `mmproj` file, which adds audio input.
    private static let gemma4E4B = gguf(
        "gemma-4-E4B-it", "Gemma 4 E4B", 5_150_000_000, "ggml-org/gemma-4-E4B-it-GGUF",
        ["gemma-4-E4B-it-Q4_0.gguf", "mmproj-gemma-4-E4B-it-Q8_0.gguf"]
    )
    private static let gemma4E2B = gguf(
        "gemma-4-E2B-it", "Gemma 4 E2B", 3_400_000_000, "ggml-org/gemma-4-E2B-it-GGUF",
        ["gemma-4-E2B-it-Q4_0.gguf", "mmproj-gemma-4-E2B-it-Q8_0.gguf"]
    )

    private static func ollama(_ id: String, _ name: String, _ size: Int64) -> CatalogModel {
        CatalogModel(id: id, displayName: name, runner: .ollama, approximateSize: size)
    }

    private static func gguf(_ id: String, _ name: String, _ size: Int64, _ repo: String, _ files: [String]) -> CatalogModel {
        CatalogModel(id: id, displayName: name, runner: .llamaCpp, approximateSize: size, huggingFaceRepo: repo, files: files)
    }

    /// The default selection for a role.
    public static func defaultChoiceID(for role: ModelRole, runner: RunnerKind) -> String {
        switch role {
        case .listening:
            return autoID
        case .voice:
            return macID
        case .emotion, .brain:
            return recommended(for: role, runner: runner)?.id ?? noneID
        }
    }

    /// The options for a role's picker: fixed options first, then Beluga's
    /// built-in models (listed whatever the runner), then the runner's
    /// catalog models (always listed, downloaded or not), then every other
    /// installed model that can do the job. `builtInInstalled` holds the ids
    /// of downloaded built-in models.
    public static func choices(for role: ModelRole, runner: RunnerKind, installed: [RunnerModel], builtInInstalled: Set<String> = [], whisperCppInstalled: Bool = true) -> [ModelChoice] {
        var result: [ModelChoice] = []
        switch role {
        case .listening:
            let auto = autoListeningID(builtInInstalled: builtInInstalled, whisperCppInstalled: whisperCppInstalled)
            let autoName = BuiltInModels.model(id: auto)?.displayName ?? "Mac speech"
            result.append(ModelChoice(id: autoID, label: "Automatic: \(autoName) (local)", isInstalled: true))
            result.append(ModelChoice(id: macID, label: "Mac speech recognition (local)", isInstalled: true))
        case .emotion:
            result.append(ModelChoice(id: noneID, label: "None", isInstalled: true))
        case .voice:
            result.append(ModelChoice(id: macID, label: "Mac voice (local)", isInstalled: true))
        case .brain:
            break
        }

        for model in BuiltInModels.models(for: role) {
            let isInstalled = builtInInstalled.contains(model.id)
            result.append(ModelChoice(
                id: model.id,
                label: model.displayName + (isInstalled ? " (local, downloaded)" : " (local)"),
                isInstalled: isInstalled,
                builtIn: model
            ))
        }

        let suitable = installed.filter {
            $0.capabilities.contains(role.capability) && !BuiltInModels.hiddenRunnerIDs.contains($0.id)
        }
        var listedIDs = Set<String>()
        for option in options(for: role, runner: runner) {
            let match = suitable.first { option.matches($0.id) }
            if let match { listedIDs.insert(match.id) }
            result.append(ModelChoice(
                id: match?.id ?? option.id,
                label: option.displayName + (match == nil ? " (local)" : " (local, downloaded)"),
                isInstalled: match != nil,
                catalog: option
            ))
        }
        for model in suitable where !listedIDs.contains(model.id) {
            result.append(ModelChoice(id: model.id, label: "\(model.id) (local, downloaded)", isInstalled: true))
        }
        return result
    }

    /// Formats a byte count for buttons ("5.2 GB", "112 MB").
    public static func formatSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
