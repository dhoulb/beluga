import XCTest
@testable import VoiceAssistantLibrary
import AVFoundation

final class BuiltInModelTests: XCTestCase {
    func testBuiltInsAreListedWhateverTheRunner() {
        for runner in RunnerKind.allCases {
            let listening = ModelCatalog.choices(for: .listening, runner: runner, installed: [])
            XCTAssertEqual(Array(listening.map(\.id).prefix(5)), [ModelCatalog.autoID, ModelCatalog.macID, "parakeet", "whisper-large-v3-turbo", "whisper-small-en"])
            let voice = ModelCatalog.choices(for: .voice, runner: runner, installed: [])
            XCTAssertEqual(Array(voice.map(\.id).prefix(2)), [ModelCatalog.macID, "kokoro"])
            XCTAssertEqual(voice[1].label, "Kokoro · \(ModelCatalog.formatSize(BuiltInModels.kokoro.approximateSize)) (local)")
            XCTAssertEqual(voice[1].downloadSize, BuiltInModels.kokoro.approximateSize)
        }
    }

    func testDownloadedBuiltInIsMarked() {
        let voice = ModelCatalog.choices(for: .voice, runner: .ollama, installed: [], builtInInstalled: ["kokoro"])
        XCTAssertEqual(voice[1].label, "Kokoro (local, downloaded)")
        XCTAssertTrue(voice[1].isInstalled)
    }

    func testKokoroInRunnerListIsHidden() {
        let installed = [RunnerModel(id: BuiltInModels.kokoroServerID, capabilities: [.speech])]
        let voice = ModelCatalog.choices(for: .voice, runner: .llamaCpp, installed: installed)
        XCTAssertFalse(voice.contains { $0.id == BuiltInModels.kokoroServerID })
    }

    func testKokoroVoiceLabels() {
        XCTAssertEqual(KokoroVoices.label(for: "af_heart"), "Heart (US, female)")
        XCTAssertEqual(KokoroVoices.label(for: "bm_george"), "George (UK, male)")
        XCTAssertEqual(KokoroVoices.label(for: "odd"), "odd")
        XCTAssertTrue(KokoroVoices.ids.allSatisfy { $0.hasPrefix("a") || $0.hasPrefix("b") })
        XCTAssertEqual(KokoroVoices.ids.first, KokoroVoices.defaultID)
    }

    func testVoiceOptionsPerProvider() {
        let kokoro = ModelChoice(id: "kokoro", label: "Kokoro", isInstalled: true, builtIn: BuiltInModels.kokoro)
        let kokoroOptions = ModelSetup.voiceOptions(for: kokoro, runnerVoices: [:])
        XCTAssertEqual(kokoroOptions.count, KokoroVoices.ids.count)
        XCTAssertEqual(ModelSetup.defaultVoiceID(for: kokoro, options: kokoroOptions), "af_heart")

        let phonon = ModelChoice(id: "phonon:latest", label: "Phonon", isInstalled: true)
        let phononOptions = ModelSetup.voiceOptions(for: phonon, runnerVoices: ["phonon:latest": ["alba", "default"]])
        XCTAssertEqual(phononOptions.map(\.label), ["Alba", "Default"])
        XCTAssertEqual(ModelSetup.defaultVoiceID(for: phonon, options: phononOptions), "default")

        let mac = ModelChoice(id: ModelCatalog.macID, label: "Mac", isInstalled: true)
        XCTAssertEqual(ModelSetup.defaultVoiceID(for: mac, options: []), MacVoices.systemDefaultID)
    }

    func testMacVoiceLabels() {
        XCTAssertEqual(MacVoices.label(name: "Samantha", quality: .enhanced), "Samantha (Enhanced)")
        XCTAssertEqual(MacVoices.label(name: "Ava", quality: .premium), "Ava (Premium)")
        XCTAssertEqual(MacVoices.label(name: "Alex", quality: .default), "Alex")
    }

    func testSpeed() {
        XCTAssertEqual(VoiceSpeed.clamp(4), 3)
        XCTAssertEqual(VoiceSpeed.clamp(0.1), 0.75)
        XCTAssertEqual(VoiceSpeed.label(1), "1×")
        XCTAssertEqual(VoiceSpeed.label(1.25), "1.25×")
        XCTAssertEqual(VoiceSpeed.label(1.5), "1.5×")
        XCTAssertLessThan(VoiceSpeed.macRate(for: 0.75), VoiceSpeed.macRate(for: 1.5))
        XCTAssertEqual(VoiceSpeed.macRate(for: 1), AVSpeechUtteranceDefaultSpeechRate)
    }

    func testSpeechBody() {
        let normal = OpenAICompatibleClient.speechBody(text: "Hi", model: "Kokoro-82M", voice: "af_heart", speed: 1)
        XCTAssertNil(normal["speed"])
        XCTAssertEqual(normal["voice"] as? String, "af_heart")
        let fast = OpenAICompatibleClient.speechBody(text: "Hi", model: "Kokoro-82M", voice: "", speed: 1.25)
        XCTAssertEqual(fast["speed"] as? Double, 1.25)
        XCTAssertNil(fast["voice"])
    }

    func testWhisperCppArgumentsAndOutput() {
        let audio = URL(fileURLWithPath: "/tmp/turn.wav")
        let whisper = WhisperCpp.arguments(for: BuiltInModels.whisperTurbo, audio: audio)
        XCTAssertEqual(Array(whisper.prefix(2)), ["-np", "-nt"])
        XCTAssertEqual(whisper.last, "/tmp/turn.wav")
        XCTAssertFalse(WhisperCpp.arguments(for: BuiltInModels.parakeet, audio: audio).contains("-nt"))
        XCTAssertEqual(WhisperCpp.parseOutput("read_audio_data: reading\n Hey Beluga, hi.\n\n Second line \n"), "Hey Beluga, hi. Second line")
        XCTAssertEqual(WhisperCpp.toolName(for: .parakeet), "parakeet-cli")
        XCTAssertEqual(WhisperCpp.candidatePaths(tool: "whisper-cli", environmentPath: "/x:/opt/homebrew/bin").last, "/x/whisper-cli")
        let bundled = WhisperCpp.candidatePaths(tool: "parakeet-cli", environmentPath: nil, bundledFolder: URL(fileURLWithPath: "/B.app/Contents/Helpers/whisper"))
        XCTAssertEqual(bundled.first, "/B.app/Contents/Helpers/whisper/parakeet-cli", "Beluga's own copy comes first")
        XCTAssertEqual(bundled[1], "/opt/homebrew/bin/parakeet-cli")
    }

    func testLlamaCppVersionForKokoro() {
        XCTAssertEqual(LlamaCppRunner.parseVersion("version: 1.0.0 (build 12359, commit b1b770d90)"), [1, 0, 0])
        XCTAssertFalse(LlamaCppRunner.supportsKokoro(versionOutput: "version: 1.0.0 (build 12359)"))
        XCTAssertTrue(LlamaCppRunner.supportsKokoro(versionOutput: "version: 1.1.1 (build 12700)"))
        XCTAssertTrue(LlamaCppRunner.supportsKokoro(versionOutput: "version: 2.0.0"))
        XCTAssertTrue(LlamaCppRunner.supportsKokoro(versionOutput: "version: 7123 (abc123)"))
    }

    func testHuggingFaceURLs() {
        XCTAssertEqual(BuiltInModels.kokoro.downloadURL(for: "Kokoro-82M-F32.gguf").absoluteString,
                       "https://huggingface.co/ggml-org/Kokoro-82M-GGUF/resolve/main/Kokoro-82M-F32.gguf")
        XCTAssertEqual(BuiltInModels.kokoro.folder.lastPathComponent, "Kokoro-82M")
        XCTAssertEqual(BuiltInModels.parakeet.folder.deletingLastPathComponent().lastPathComponent, "speech")
    }

    func testAutomaticListeningPickOrder() {
        func pick(_ installed: Set<String>, whisperCpp: Bool = true) -> String {
            ModelCatalog.autoListeningID(builtInInstalled: installed, whisperCppInstalled: whisperCpp)
        }
        XCTAssertEqual(pick(["parakeet", "whisper-small-en"]), "parakeet")
        XCTAssertEqual(pick(["whisper-small-en"]), "whisper-small-en")
        XCTAssertEqual(pick(["whisper-large-v3-turbo", "whisper-small-en"]), "whisper-large-v3-turbo")
        XCTAssertEqual(pick([]), ModelCatalog.macID)
        XCTAssertEqual(pick(["parakeet"], whisperCpp: false), ModelCatalog.macID, "Parakeet needs whisper.cpp")
        let label = ModelCatalog.choices(for: .listening, runner: .llamaCpp, installed: [], builtInInstalled: ["parakeet"]).first?.label
        XCTAssertEqual(label, "Automatic: Parakeet (local)")
    }
}
