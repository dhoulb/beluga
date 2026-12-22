import Foundation
import AVFoundation

// MARK: - Built-in models

/// Which local engine runs a built-in model.
public enum BuiltInEngine: String {
    /// Text to speech in Beluga's own `llama-server` (needs llama.cpp 1.1.1 or newer).
    case kokoro
    /// Speech to text with whisper.cpp's `whisper-cli`.
    case whisper
    /// Speech to text with whisper.cpp's `parakeet-cli`.
    case parakeet
}

/// A model Beluga runs itself, whatever runner is selected. Only the
/// weights are downloaded, and only when the user picks the model.
public struct BuiltInModel: Equatable, Identifiable {
    /// The choice id, for example "parakeet".
    public let id: String
    public let displayName: String
    public let role: ModelRole
    public let engine: BuiltInEngine
    public let approximateSize: Int64
    public let huggingFaceRepo: String
    public let files: [String]

    /// Where the files live. Kokoro goes in llama.cpp's models folder so
    /// router mode serves it; the others in `speech/`.
    public var folder: URL {
        switch engine {
        case .kokoro: return LlamaCppRunner.modelsDirectory.appendingPathComponent(BuiltInModels.kokoroServerID, isDirectory: true)
        case .whisper, .parakeet: return BuiltInModels.speechDirectory.appendingPathComponent(id, isDirectory: true)
        }
    }

    public func downloadURL(for file: String) -> URL {
        URL(string: "https://huggingface.co/\(huggingFaceRepo)/resolve/main/\(file)")!
    }

    /// The first file is the model weights.
    public var weightsFile: URL { folder.appendingPathComponent(files[0]) }

    public func isInstalled(fileManager: FileManager = .default) -> Bool {
        files.allSatisfy { fileManager.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }
}

public enum BuiltInModels {
    /// The model id llama.cpp's router gives the Kokoro folder.
    public static let kokoroServerID = "Kokoro-82M"

    public static var speechDirectory: URL {
        LlamaCppRunner.supportDirectory.appendingPathComponent("speech", isDirectory: true)
    }

    public static let kokoro = BuiltInModel(
        id: "kokoro", displayName: "Kokoro", role: .voice, engine: .kokoro,
        approximateSize: 270_000_000, huggingFaceRepo: "ggml-org/Kokoro-82M-GGUF",
        files: ["Kokoro-82M-F32.gguf", "mmproj-Kokoro-82M-F16.gguf"]
    )
    public static let parakeet = BuiltInModel(
        id: "parakeet", displayName: "Parakeet", role: .listening, engine: .parakeet,
        approximateSize: 669_000_000, huggingFaceRepo: "ggml-org/parakeet-GGUF",
        files: ["ggml-parakeet-tdt-0.6b-v3-q8_0.bin"]
    )
    public static let whisperTurbo = BuiltInModel(
        id: "whisper-large-v3-turbo", displayName: "Whisper Large v3 Turbo", role: .listening, engine: .whisper,
        approximateSize: 574_000_000, huggingFaceRepo: "ggerganov/whisper.cpp",
        files: ["ggml-large-v3-turbo-q5_0.bin"]
    )
    public static let whisperSmall = BuiltInModel(
        id: "whisper-small-en", displayName: "Whisper Small (English)", role: .listening, engine: .whisper,
        approximateSize: 190_000_000, huggingFaceRepo: "ggerganov/whisper.cpp",
        files: ["ggml-small.en-q5_1.bin"]
    )

    public static let all = [parakeet, whisperTurbo, whisperSmall, kokoro]

    /// Built-in models for a role, in list order.
    public static func models(for role: ModelRole) -> [BuiltInModel] {
        all.filter { $0.role == role }
    }

    public static func model(id: String) -> BuiltInModel? {
        all.first { $0.id == id }
    }

    /// Runner model ids that are built-in models, hidden from the runner's own list.
    public static let hiddenRunnerIDs: Set<String> = [kokoroServerID]
}

// MARK: - Voices

/// One voice in the Voice picker.
public struct VoiceOption: Equatable, Identifiable {
    public let id: String
    public let label: String
}

public enum KokoroVoices {
    /// The English voices in ggml-org's Kokoro file. Other languages need a
    /// phoneme step that llama.cpp only has for English.
    public static let ids = [
        "af_heart", "af_bella", "af_nicole", "af_sarah", "af_sky", "af_nova", "af_river", "af_jessica",
        "af_alloy", "af_aoede", "af_kore",
        "am_michael", "am_adam", "am_echo", "am_eric", "am_fenrir", "am_liam", "am_onyx", "am_puck", "am_santa",
        "bf_emma", "bf_alice", "bf_isabella", "bf_lily",
        "bm_george", "bm_daniel", "bm_fable", "bm_lewis"
    ]
    public static let defaultID = "af_heart"

    /// "af_heart" → "Heart (US, female)".
    public static func label(for id: String) -> String {
        let parts = id.split(separator: "_", maxSplits: 1)
        guard parts.count == 2, parts[0].count == 2 else { return id }
        let code = Array(parts[0])
        let accent: String
        switch code[0] {
        case "a": accent = "US"
        case "b": accent = "UK"
        default: accent = String(code[0]).uppercased()
        }
        let gender = code[1] == "f" ? "female" : "male"
        return "\(parts[1].prefix(1).uppercased())\(parts[1].dropFirst()) (\(accent), \(gender))"
    }

    public static var options: [VoiceOption] {
        ids.map { VoiceOption(id: $0, label: label(for: $0)) }
    }
}

public enum MacVoices {
    /// The system default voice (Spoken Content in System Settings).
    public static let systemDefaultID = ""

    /// "Samantha" with quality → "Samantha (Enhanced)".
    public static func label(name: String, quality: AVSpeechSynthesisVoiceQuality) -> String {
        switch quality {
        case .premium: return "\(name) (Premium)"
        case .enhanced: return "\(name) (Enhanced)"
        default: return name
        }
    }

    /// English voices installed on this Mac, best quality first, then by name.
    public static var options: [VoiceOption] {
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
        var seen = Set<String>()
        var result = [VoiceOption(id: systemDefaultID, label: "System default")]
        for voice in voices {
            let label = label(name: voice.name, quality: voice.quality)
            guard seen.insert(label).inserted else { continue }
            result.append(VoiceOption(id: voice.identifier, label: label))
        }
        return result
    }
}

// MARK: - Speed

public enum VoiceSpeed {
    public static let range: ClosedRange<Double> = 0.75...3
    public static let normal = 1.0

    public static func clamp(_ speed: Double) -> Double {
        min(max(speed, range.lowerBound), range.upperBound)
    }

    /// `AVSpeechUtterance.rate` for a speed: the default rate times the
    /// speed, kept inside the allowed range.
    public static func macRate(for speed: Double) -> Float {
        let rate = AVSpeechUtteranceDefaultSpeechRate * Float(clamp(speed))
        return min(max(rate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
    }

    /// "1.25×".
    public static func label(_ speed: Double) -> String {
        var text = String(format: "%.2f", clamp(speed))
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + "×"
    }
}

// MARK: - whisper.cpp

/// Runs whisper.cpp's command-line tools for Whisper and Parakeet. Each
/// turn starts the tool, which loads the model (well under a second on
/// Apple silicon) and prints the text.
public enum WhisperCpp {
    /// Beluga's own copy first (`Contents/Helpers/whisper`, added by
    /// make-app.sh), then where Homebrew and others put the tools.
    public static func candidatePaths(tool: String, environmentPath: String?, bundledFolder: URL? = bundledFolder) -> [String] {
        var paths: [String] = []
        if let bundledFolder { paths.append(bundledFolder.appendingPathComponent(tool).path) }
        paths += ["/opt/homebrew/bin/\(tool)", "/usr/local/bin/\(tool)"]
        for folder in (environmentPath ?? "").split(separator: ":") {
            let path = "\(folder)/\(tool)"
            if !paths.contains(path) { paths.append(path) }
        }
        return paths
    }

    /// The copy of whisper.cpp inside Beluga.app, if any.
    public static var bundledFolder: URL? {
        let folder = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/whisper")
        return FileManager.default.fileExists(atPath: folder.path) ? folder : nil
    }

    public static func toolName(for engine: BuiltInEngine) -> String? {
        switch engine {
        case .whisper: return "whisper-cli"
        case .parakeet: return "parakeet-cli"
        case .kokoro: return nil
        }
    }

    public static func binary(for engine: BuiltInEngine, fileManager: FileManager = .default) -> URL? {
        guard let tool = toolName(for: engine) else { return nil }
        let paths = candidatePaths(tool: tool, environmentPath: ProcessInfo.processInfo.environment["PATH"])
        return paths.first { fileManager.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    public static var isInstalled: Bool {
        binary(for: .whisper) != nil && binary(for: .parakeet) != nil
    }

    public static let installCommand = "brew install whisper-cpp"

    /// Arguments for one transcription.
    public static func arguments(for model: BuiltInModel, audio: URL) -> [String] {
        switch model.engine {
        case .whisper: return ["-np", "-nt", "-m", model.weightsFile.path, "-f", audio.path]
        case .parakeet: return ["-np", "-m", model.weightsFile.path, "-f", audio.path]
        case .kokoro: return []
        }
    }

    /// The transcript from the tool's output: trimmed, lines joined.
    public static func parseOutput(_ output: String) -> String {
        output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("read_audio_data") && !$0.hasPrefix("[") }
            .joined(separator: " ")
    }

    /// Transcribes a WAV file. Any sample rate works: the tools resample.
    public static func transcribe(_ audio: URL, with model: BuiltInModel) async throws -> String {
        guard let binary = binary(for: model.engine) else {
            throw RunnerError.notInstalled(runner: "whisper.cpp")
        }
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments(for: model, audio: audio)
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // A cancelled turn stops the tool, so a long note's pauses never
        // pile up whisper.cpp processes.
        return try await withTaskCancellationHandler {
          try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { finished in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                if finished.terminationStatus == 0 {
                    continuation.resume(returning: parseOutput(String(decoding: data, as: UTF8.self)))
                } else {
                    continuation.resume(throwing: RunnerError.malformedResponse("\(model.displayName) could not transcribe the audio."))
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: RunnerError.failedToStart(runner: "whisper.cpp", detail: error.localizedDescription))
            }
          }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

// MARK: - Download and delete

public enum BuiltInStore {
    /// Downloads a built-in model's files into its folder. A file that is
    /// already in the Hugging Face cache is linked, not downloaded again.
    public static func download(_ model: BuiltInModel, progress: @escaping (TransferProgress) -> Void) async throws {
        let fileManager = FileManager.default
        let folder = model.folder
        let partial = folder.deletingLastPathComponent().appendingPathComponent(".\(folder.lastPathComponent).partial", isDirectory: true)
        try? fileManager.removeItem(at: partial)
        try fileManager.createDirectory(at: partial, withIntermediateDirectories: true)
        let count = Double(model.files.count)
        for (index, file) in model.files.enumerated() {
            if let cached = HuggingFaceCache.file(file, repo: model.huggingFaceRepo) {
                try fileManager.createSymbolicLink(at: partial.appendingPathComponent(file), withDestinationURL: cached)
                continue
            }
            let status = "Downloading \(index + 1) of \(model.files.count)"
            let downloaded = try await FileDownloader.download(model.downloadURL(for: file)) { fraction in
                progress(TransferProgress(fraction: (Double(index) + (fraction ?? 0)) / count, status: status))
            }
            try fileManager.moveItem(at: downloaded, to: partial.appendingPathComponent(file))
        }
        try? fileManager.removeItem(at: folder)
        try fileManager.moveItem(at: partial, to: folder)
        progress(TransferProgress(fraction: 1, status: "success"))
    }

    public static func delete(_ model: BuiltInModel) throws {
        try FileManager.default.removeItem(at: model.folder)
    }
}
