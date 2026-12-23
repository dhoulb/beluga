import Foundation

// MARK: - Roles

/// The three jobs a model does in Beluga.
public enum ModelRole: String, CaseIterable, Identifiable {
    case listening, brain, voice
    public var id: String { rawValue }

    /// The capability a model needs for this role.
    var capability: ModelCapability {
        switch self {
        case .listening: return .transcription
        case .brain: return .chat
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
    /// llama.cpp only: which of the repo's sizes to use ("Q4_0").
    public let quant: String?
    /// The least memory a Mac needs to run it, in GB. 0 for the small models.
    public let minimumMemoryGB: Int
    /// The first llama.cpp build that can run it. 0 if any can.
    public let minimumBuild: Int

    public init(id: String, displayName: String, runner: RunnerKind, approximateSize: Int64, huggingFaceRepo: String? = nil, files: [String] = [],
                quant: String? = nil, minimumMemoryGB: Int = 0, minimumBuild: Int = 0) {
        self.id = id
        self.displayName = displayName
        self.runner = runner
        self.approximateSize = approximateSize
        self.huggingFaceRepo = huggingFaceRepo
        self.files = files
        self.quant = quant
        self.minimumMemoryGB = minimumMemoryGB
        self.minimumBuild = minimumBuild
    }

    /// The name llama.cpp gives it in the Hugging Face cache:
    /// "ggml-org/gemma-4-E4B-it-GGUF:Q4_0".
    public var cacheName: String? {
        guard let huggingFaceRepo, let quant else { return nil }
        return "\(huggingFaceRepo):\(quant)"
    }

    /// True if an installed model id is this model. Ollama adds `:latest`
    /// to a tag with no version.
    public func matches(_ installedID: String) -> Bool {
        if installedID == id || (!id.contains(":") && installedID == id + ":latest") { return true }
        // llama.cpp can list the same files under another name: a Hugging
        // Face repo ("ggml-org/gemma-4-E4B-it-GGUF:Q4_0") or a file name
        // ("gemma-4-E4B-it-Q4_0"). One model must be listed once.
        guard runner == .llamaCpp else { return false }
        return Self.baseName(installedID) == Self.baseName(id)
    }

    /// "ggml-org/gemma-4-E4B-it-GGUF:Q4_0" → "gemma-4-e4b-it".
    static func baseName(_ id: String) -> String {
        var name = id.lowercased()
        if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
        if let colon = name.firstIndex(of: ":") { name = String(name[..<colon]) }
        for suffix in ["-gguf", ".gguf"] where name.hasSuffix(suffix) { name.removeLast(suffix.count) }
        if let quant = name.range(of: #"-(q\d|iq\d|f16|bf16|f32)[a-z0-9_]*$"#, options: .regularExpression) {
            name.removeSubrange(quant)
        }
        return name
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
    /// Choice id for "no model" (no role uses it now; kept so old saved
    /// selections resolve to nothing).
    public static let noneID = "none"

    /// This Mac's memory in GB.
    public static let macMemoryGB = Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)

    /// The big Brain models that lead the list on a Mac with a lot of
    /// memory, best first (Dave, 2026-12-22). The default stays Gemma 4 E4B:
    /// it answers fastest.
    static func leadingIDs(memoryGB: Int) -> [String] {
        let big = ["Inkling-2-Mini", "inkling-2-mini", "Qwen3.8-27B", "qwen3.8:27b"]
        if memoryGB >= 128 { return ["Qwen3.8-Flash-Next"] + big }
        return memoryGB >= 64 ? big : []
    }

    /// `options` in the order the picker shows them on this Mac.
    static func ordered(_ options: [CatalogModel], memoryGB: Int) -> [CatalogModel] {
        let leading = leadingIDs(memoryGB: memoryGB)
        return leading.compactMap { id in options.first { $0.id == id } } + options.filter { !leading.contains($0.id) }
    }

    /// The models Beluga offers to download for a role. The first one is the
    /// default. Kept short on purpose: well-known models that run well on a Mac.
    public static func options(for role: ModelRole, runner: RunnerKind) -> [CatalogModel] {
        switch (role, runner) {
        case (.brain, .ollama):
            return [
                ollama("gemma4", "Gemma 4 E4B", 6_580_000_000),
                ollama("gemma4:e2b", "Gemma 4 E2B", 4_590_000_000),
                ollama("gemma4:12b", "Gemma 4 12B", 8_020_000_000),
                ollama("gemma3:4b", "Gemma 3 4B", 3_350_000_000),
                ollama("gemma3:12b", "Gemma 3 12B", 8_160_000_000),
                ollama("qwen3.5:4b", "Qwen 3.5 4B", 3_320_000_000),
                ollama("qwen3.5:9b", "Qwen 3.5 9B", 6_550_000_000),
                ollama("llama3.2:3b", "Llama 3.2 3B", 2_020_000_000),
                ollama("ministral-3:8b", "Ministral 3 8B", 6_020_000_000),
                ollama("inkling-2-mini", "Inkling 2 Mini", 20_000_000_000, memoryGB: 32),
                ollama("qwen3.8:27b", "Qwen 3.8 27B", 18_000_000_000, memoryGB: 32)
            ]
        case (.brain, .llamaCpp):
            return [
                gemma4E4B,
                gemma4E2B,
                gguf("gemma-4-12B-it", "Gemma 4 12B", 7_220_000_000, "ggml-org/gemma-4-12B-it-GGUF", ["gemma-4-12B-it-Q4_0.gguf"], quant: "Q4_0"),
                gguf("gemma-3-4b-it", "Gemma 3 4B", 2_490_000_000, "ggml-org/gemma-3-4b-it-GGUF", ["gemma-3-4b-it-Q4_K_M.gguf"]),
                gguf("gemma-3-12b-it", "Gemma 3 12B", 7_300_000_000, "ggml-org/gemma-3-12b-it-GGUF", ["gemma-3-12b-it-Q4_K_M.gguf"]),
                gguf("Qwen3.5-4B", "Qwen 3.5 4B", 2_740_000_000, "unsloth/Qwen3.5-4B-GGUF", ["Qwen3.5-4B-Q4_K_M.gguf"]),
                gguf("Qwen3.5-9B", "Qwen 3.5 9B", 5_680_000_000, "unsloth/Qwen3.5-9B-GGUF", ["Qwen3.5-9B-Q4_K_M.gguf"]),
                gguf("Llama-3.2-3B-Instruct", "Llama 3.2 3B", 2_020_000_000, "unsloth/Llama-3.2-3B-Instruct-GGUF", ["Llama-3.2-3B-Instruct-Q4_K_M.gguf"]),
                gguf("Inkling-2-Mini", "Inkling 2 Mini", 17_600_000_000, "ggml-org/Inkling-2-Mini-GGUF", ["Inkling-2-Mini-IQ4_NL.gguf"],
                     quant: "IQ4_NL", memoryGB: 32, build: 12_600),
                gguf("Qwen3.8-27B", "Qwen 3.8 27B", 17_440_000_000, "bartowski/Qwen3.8-27B-GGUF", ["Qwen3.8-27B-Q4_K_M.gguf"],
                     memoryGB: 32, build: 10_896),
                // Split into parts, so only llama.cpp's own downloader can fetch it.
                gguf("Qwen3.8-Flash-Next", "Qwen 3.8 Flash Next", 93_700_000_000, "unsloth/Qwen3.8-Flash-Next-GGUF", [],
                     quant: "UD-IQ4_XS", memoryGB: 128, build: 10_665)
            ]
        case (.brain, .litertNeuralEngine):
            // The only Gemma 4 Google has made for the Neural Engine. The other
            // file stops at 4,096 tokens, less than Beluga's prompt.
            return [litert("gemma-4-E2B-it_coreai_4k_32k", "Gemma 4 E2B", 3_200_000_000, "litert-community/gemma-4-E2B-it-litert-lm", runner: .litertNeuralEngine)]
        case (.brain, .litert):
            return [
                litert("gemma-4-E4B-it-gpu", "Gemma 4 E4B", 3_360_000_000, "litert-community/gemma-4-E4B-it-litert-lm"),
                litert("gemma-4-E2B-it-gpu", "Gemma 4 E2B", 2_390_000_000, "litert-community/gemma-4-E2B-it-litert-lm")
            ]
        case (.listening, _):
            return []
        case (.voice, .ollama):
            // Apache 2.0. The `phonon:40m-*` tags are CC BY-NC, so not used.
            return [ollama("phonon", "Phonon", 112_000_000)]
        case (.voice, .llamaCpp), (.voice, .litert), (.voice, .litertNeuralEngine):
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
        ["gemma-4-E4B-it-Q4_0.gguf", "mmproj-gemma-4-E4B-it-Q8_0.gguf"], quant: "Q4_0"
    )
    private static let gemma4E2B = gguf(
        "gemma-4-E2B-it", "Gemma 4 E2B", 3_400_000_000, "ggml-org/gemma-4-E2B-it-GGUF",
        ["gemma-4-E2B-it-Q4_0.gguf", "mmproj-gemma-4-E2B-it-Q8_0.gguf"], quant: "Q4_0"
    )

    private static func ollama(_ id: String, _ name: String, _ size: Int64, memoryGB: Int = 0) -> CatalogModel {
        CatalogModel(id: id, displayName: name, runner: .ollama, approximateSize: size, minimumMemoryGB: memoryGB)
    }

    private static func gguf(_ id: String, _ name: String, _ size: Int64, _ repo: String, _ files: [String],
                             quant: String = "Q4_K_M", memoryGB: Int = 0, build: Int = 0) -> CatalogModel {
        CatalogModel(id: id, displayName: name, runner: .llamaCpp, approximateSize: size, huggingFaceRepo: repo, files: files,
                     quant: quant, minimumMemoryGB: memoryGB, minimumBuild: build)
    }

    /// The id is the file name: LiteRT's models are one file each.
    private static func litert(_ id: String, _ name: String, _ size: Int64, _ repo: String, runner: RunnerKind = .litert) -> CatalogModel {
        CatalogModel(id: id, displayName: name, runner: runner, approximateSize: size, huggingFaceRepo: repo, files: [id + ".litertlm"])
    }

    /// The default selection for a role.
    public static func defaultChoiceID(for role: ModelRole, runner: RunnerKind) -> String {
        switch role {
        case .listening:
            return autoID
        case .voice:
            return macID
        case .brain:
            return recommended(for: role, runner: runner)?.id ?? noneID
        }
    }

    /// The options for a role's picker: fixed options first, then Beluga's
    /// built-in models (listed whatever the runner), then the runner's
    /// catalog models (always listed, downloaded or not), then every other
    /// installed model that can do the job. `builtInInstalled` holds the ids
    /// of downloaded built-in models.
    public static func choices(for role: ModelRole, runner: RunnerKind, installed: [RunnerModel], builtInInstalled: Set<String> = [], whisperCppInstalled: Bool = true, memoryGB: Int = macMemoryGB) -> [ModelChoice] {
        var result: [ModelChoice] = []
        switch role {
        case .listening:
            let auto = autoListeningID(builtInInstalled: builtInInstalled, whisperCppInstalled: whisperCppInstalled)
            let autoName = BuiltInModels.model(id: auto)?.displayName ?? "Mac speech"
            result.append(ModelChoice(id: autoID, label: "Automatic: \(autoName) (local)", isInstalled: true))
            result.append(ModelChoice(id: macID, label: "Mac speech recognition (local)", isInstalled: true))
        case .voice:
            result.append(ModelChoice(id: macID, label: "Mac voice (local)", isInstalled: true))
        case .brain:
            break
        }

        for model in BuiltInModels.models(for: role) {
            let isInstalled = builtInInstalled.contains(model.id)
            result.append(ModelChoice(
                id: model.id,
                label: label(model.displayName, installed: isInstalled, size: model.approximateSize),
                isInstalled: isInstalled,
                builtIn: model
            ))
        }

        // Listening lists only speech models (Dave, 2026-12-14): chat models
        // that also take audio (Gemma E2B) are left out. Voice lists only
        // models that do nothing but speak (Phonon on Ollama).
        let suitable = installed.filter { model in
            guard !BuiltInModels.hiddenRunnerIDs.contains(model.id) else { return false }
            switch role {
            case .brain: return model.capabilities.contains(.chat)
            case .listening: return false
            case .voice: return model.capabilities == [.speech]
            }
        }
        var listedIDs = Set<String>()
        for option in ordered(options(for: role, runner: runner), memoryGB: memoryGB) {
            let matches = suitable.filter { option.matches($0.id) }
            listedIDs.formUnion(matches.map(\.id))
            let match = matches.first
            result.append(ModelChoice(
                id: match?.id ?? option.id,
                label: label(option.displayName, installed: match != nil, size: option.approximateSize)
                    + (memoryGB < option.minimumMemoryGB ? " · needs \(option.minimumMemoryGB) GB of memory" : ""),
                isInstalled: match != nil,
                catalog: option
            ))
        }
        for model in suitable where !listedIDs.contains(model.id) {
            result.append(ModelChoice(id: model.id, label: "\(model.id) (local, downloaded)", isInstalled: true))
        }
        return result
    }

    /// "Gemma 4 E4B (local, downloaded)", or with the download size when it
    /// is not downloaded yet: "Gemma 4 E4B · 5.15 GB (local)".
    static func label(_ name: String, installed: Bool, size: Int64) -> String {
        installed ? "\(name) (local, downloaded)" : "\(name) · \(formatSize(size)) (local)"
    }

    /// Formats a byte count for buttons ("5.2 GB", "112 MB").
    public static func formatSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
