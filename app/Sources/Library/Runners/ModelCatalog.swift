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
    /// Set when Beluga can download this choice.
    public let catalog: CatalogModel?

    public init(id: String, label: String, isInstalled: Bool, catalog: CatalogModel? = nil) {
        self.id = id
        self.label = label
        self.isInstalled = isInstalled
        self.catalog = catalog
    }
}

// MARK: - Catalog

public enum ModelCatalog {
    /// Choice id for the Mac's own speech recognition or voice.
    public static let macID = "mac"
    /// Choice id for "no emotion model".
    public static let noneID = "none"

    /// The recommended model for a role and runner, or nil when there is
    /// none (llama.cpp has no recommended voice model yet).
    public static func recommended(for role: ModelRole, runner: RunnerKind) -> CatalogModel? {
        switch (role, runner) {
        case (.emotion, .ollama):
            return CatalogModel(id: "gemma3:1b", displayName: "Gemma 3 1B", runner: .ollama, approximateSize: 815_000_000)
        case (.emotion, .llamaCpp):
            return CatalogModel(
                id: "gemma-3-1b-it", displayName: "Gemma 3 1B", runner: .llamaCpp, approximateSize: 806_000_000,
                huggingFaceRepo: "ggml-org/gemma-3-1b-it-GGUF", files: ["gemma-3-1b-it-Q4_K_M.gguf"]
            )
        case (.brain, .ollama):
            return CatalogModel(id: "gemma4", displayName: "Gemma 4", runner: .ollama, approximateSize: 6_580_000_000)
        case (.brain, .llamaCpp):
            return CatalogModel(
                id: "gemma-4-E4B-it", displayName: "Gemma 4 E4B", runner: .llamaCpp, approximateSize: 5_150_000_000,
                huggingFaceRepo: "ggml-org/gemma-4-E4B-it-GGUF",
                files: ["gemma-4-E4B-it-Q4_0.gguf", "mmproj-gemma-4-E4B-it-Q8_0.gguf"]
            )
        case (.listening, .ollama):
            return CatalogModel(id: "gemma4:e2b", displayName: "Gemma 4 E2B", runner: .ollama, approximateSize: 4_590_000_000)
        case (.listening, .llamaCpp):
            return CatalogModel(
                id: "gemma-4-E2B-it", displayName: "Gemma 4 E2B", runner: .llamaCpp, approximateSize: 3_400_000_000,
                huggingFaceRepo: "ggml-org/gemma-4-E2B-it-GGUF",
                files: ["gemma-4-E2B-it-Q4_0.gguf", "mmproj-gemma-4-E2B-it-Q8_0.gguf"]
            )
        case (.voice, .ollama):
            // Apache 2.0. The `phonon:40m-*` tags are CC BY-NC, so not used.
            return CatalogModel(id: "phonon", displayName: "Phonon", runner: .ollama, approximateSize: 112_000_000)
        case (.voice, .llamaCpp):
            return nil
        }
    }

    /// The default selection for a role.
    public static func defaultChoiceID(for role: ModelRole, runner: RunnerKind) -> String {
        switch role {
        case .listening, .voice:
            return macID
        case .emotion, .brain:
            return recommended(for: role, runner: runner)?.id ?? noneID
        }
    }

    /// The options for a role's picker: fixed options first, then the
    /// recommended model (always listed, installed or not), then every other
    /// installed model that can do the job.
    public static func choices(for role: ModelRole, runner: RunnerKind, installed: [RunnerModel]) -> [ModelChoice] {
        var result: [ModelChoice] = []
        switch role {
        case .listening:
            result.append(ModelChoice(id: macID, label: "Mac speech recognition (local)", isInstalled: true))
        case .emotion:
            result.append(ModelChoice(id: noneID, label: "None", isInstalled: true))
        case .voice:
            result.append(ModelChoice(id: macID, label: "Mac voice (local)", isInstalled: true))
        case .brain:
            break
        }

        let suitable = installed.filter { $0.capabilities.contains(role.capability) }
        var recommendedInstalledID: String?
        if let recommended = recommended(for: role, runner: runner) {
            let match = suitable.first { recommended.matches($0.id) }
            recommendedInstalledID = match?.id
            result.append(ModelChoice(
                id: match?.id ?? recommended.id,
                label: "\(recommended.displayName) (local, recommended)",
                isInstalled: match != nil,
                catalog: recommended
            ))
        }
        for model in suitable where model.id != recommendedInstalledID {
            result.append(ModelChoice(id: model.id, label: "\(model.id) (local)", isInstalled: true))
        }
        return result
    }

    /// Formats a byte count for buttons ("5.2 GB", "112 MB").
    public static func formatSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
