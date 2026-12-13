import XCTest
@testable import VoiceAssistantLibrary

// MARK: - Emotion model

final class EmotionModelTests: XCTestCase {
    func testParsesTurnAndEmoji() {
        let result = EmotionModel.parse(#"{"turn":"respond","emotion":"💀"}"#)
        XCTAssertEqual(result, EmotionResult(turn: .respond, emoji: "💀"))
    }

    func testMalformedReplyFallsBackToContinue() {
        let result = EmotionModel.parse("not json")
        XCTAssertEqual(result, EmotionResult(turn: .continue, emoji: EmotionModel.fallbackEmoji))
    }

    func testUnknownTurnIsContinue() {
        XCTAssertEqual(EmotionModel.parse(#"{"turn":"maybe","emotion":"👍"}"#).turn, .continue)
    }

    func testAcceptsAnySingleEmoji() {
        for emoji in ["🐶", "🚀", "❤️", "👂", "😭", "🫠", "👍🏽", "🏳️‍🌈"] {
            XCTAssertEqual(EmotionModel.sanitizeEmoji(emoji), emoji, "\(emoji) should be accepted")
        }
    }

    func testRejectsTextDigitsAndMultipleEmojis() {
        for value in ["", "ok", "1", "#", "👍👍", "👍 nice"] {
            XCTAssertEqual(EmotionModel.sanitizeEmoji(value), EmotionModel.fallbackEmoji, "\(value) should be rejected")
        }
    }

    func testThinkingFaceBecomesThoughtBubble() {
        XCTAssertEqual(EmotionModel.sanitizeEmoji("🤔"), "💭")
    }

    func testAutomaticPrefersTinyGemma() {
        let installed = ["llama3:8b", "gemma3:270m", "gemma3:1b", "gemma3:12b"]
        XCTAssertEqual(EmotionModel.resolve(setting: "Automatic", installed: installed), "gemma3:1b")
    }

    func testAutomaticWithNoSmallModelIsOff() {
        XCTAssertNil(EmotionModel.resolve(setting: "Automatic", installed: ["gemma3:12b"]))
    }

    func testOffAndExplicitSettings() {
        XCTAssertNil(EmotionModel.resolve(setting: "Off", installed: ["gemma3:1b"]))
        XCTAssertEqual(EmotionModel.resolve(setting: "qwen3:0.6b", installed: ["qwen3:0.6b"]), "qwen3:0.6b")
        XCTAssertNil(EmotionModel.resolve(setting: "qwen3:0.6b", installed: []))
    }

    func testUserMessageIncludesContext() {
        let message = EmotionModel.makeUserMessage(transcript: "so anyway", lastUser: "hi", lastAssistant: "hello")
        XCTAssertTrue(message.contains("User: hi"))
        XCTAssertTrue(message.contains("so anyway"))
    }
}

// MARK: - Main model Automatic

final class AutomaticMainModelTests: XCTestCase {
    func testPicksLargestNonTinyGemma() {
        let models = [
            OllamaModelInfo(name: "gemma3:1b", size: 800_000_000),
            OllamaModelInfo(name: "gemma3:4b", size: 3_300_000_000),
            OllamaModelInfo(name: "gemma3:12b", size: 8_100_000_000),
            OllamaModelInfo(name: "llama3:8b", size: 4_700_000_000)
        ]
        XCTAssertEqual(EngineFactory.resolveAutomaticMainModel(from: models), "gemma3:12b")
    }

    func testSkipsGemmaLargerThanLimit() {
        let models = [
            OllamaModelInfo(name: "gemma3:27b", size: 17_000_000_000),
            OllamaModelInfo(name: "gemma3:4b", size: 3_300_000_000)
        ]
        XCTAssertEqual(EngineFactory.resolveAutomaticMainModel(from: models, maxSize: 10_000_000_000), "gemma3:4b")
    }

    func testFallsBackWhenOnlyTinyGemma() {
        let models = [
            OllamaModelInfo(name: "gemma3:1b", size: 800_000_000),
            OllamaModelInfo(name: "embeddinggemma:300m", size: 600_000_000)
        ]
        XCTAssertEqual(EngineFactory.resolveAutomaticMainModel(from: models), "gemma3:1b")
    }

    func testEmptyListReturnsNil() {
        XCTAssertNil(EngineFactory.resolveAutomaticMainModel(from: []))
    }
}

// MARK: - Pause detector

final class PauseDetectorTests: XCTestCase {
    private func makeDetector() -> PauseDetector {
        PauseDetector(threshold: 0.1, timings: PauseTimings(shortPause: 0.4, longSilence: 2.0))
    }

    func testSilenceBeforeSpeechFiresNothing() {
        let detector = makeDetector()
        XCTAssertNil(detector.process(level: 0, at: 0))
        XCTAssertNil(detector.process(level: 0, at: 5))
        XCTAssertFalse(detector.heardSpeech)
    }

    func testSpeechThenShortPauseThenLongSilence() {
        let detector = makeDetector()
        XCTAssertEqual(detector.process(level: 0.5, at: 0), .speechStarted)
        XCTAssertNil(detector.process(level: 0.5, at: 0.5))
        XCTAssertNil(detector.process(level: 0, at: 0.7))
        XCTAssertEqual(detector.process(level: 0, at: 0.95), .shortPause)
        XCTAssertNil(detector.process(level: 0, at: 1.5))
        XCTAssertEqual(detector.process(level: 0, at: 2.6), .longSilence)
        XCTAssertNil(detector.process(level: 0, at: 4))
    }

    func testSmallDipsDoNotRestartSpeech() {
        let detector = makeDetector()
        XCTAssertEqual(detector.process(level: 0.5, at: 0), .speechStarted)
        XCTAssertNil(detector.process(level: 0, at: 0.05))
        XCTAssertNil(detector.process(level: 0.5, at: 0.1))
    }

    func testSpeechAfterPauseStartsAgain() {
        let detector = makeDetector()
        _ = detector.process(level: 0.5, at: 0)
        XCTAssertEqual(detector.process(level: 0, at: 0.5), .shortPause)
        XCTAssertEqual(detector.process(level: 0.5, at: 0.8), .speechStarted)
        XCTAssertEqual(detector.process(level: 0, at: 1.3), .shortPause)
    }

    func testSensitivityTimings() {
        XCTAssertLessThan(PauseTimings.forSensitivity("high").longSilence, PauseTimings.forSensitivity("medium").longSilence)
        XCTAssertGreaterThan(PauseTimings.forSensitivity("low").longSilence, PauseTimings.forSensitivity("medium").longSilence)
        XCTAssertEqual(PauseTimings.forSensitivity("unknown"), PauseTimings.forSensitivity("medium"))
    }
}

// MARK: - Sentence splitter

final class SentenceSplitterTests: XCTestCase {
    func testSplitsStreamedSentences() {
        var splitter = SentenceSplitter()
        XCTAssertEqual(splitter.append("Paris is the cap"), [])
        XCTAssertEqual(splitter.append("ital. It has 2.1 mil"), ["Paris is the capital."])
        XCTAssertEqual(splitter.append("lion people! Nice?"), ["It has 2.1 million people!"])
        XCTAssertEqual(splitter.flush(), "Nice?")
        XCTAssertNil(splitter.flush())
    }

    func testNewlineEndsSentence() {
        var splitter = SentenceSplitter()
        XCTAssertEqual(splitter.append("One\nTwo"), ["One"])
        XCTAssertEqual(splitter.flush(), "Two")
    }
}

// MARK: - Streaming and settings

final class StreamAndSettingsTests: XCTestCase {
    func testParsesStreamLines() throws {
        let piece = try OllamaClient.parseStreamLine(#"{"message":{"role":"assistant","content":"Hi"},"done":false}"#)
        XCTAssertEqual(piece.text, "Hi")
        XCTAssertFalse(piece.done)

        let last = try OllamaClient.parseStreamLine(#"{"message":{"role":"assistant","content":""},"done":true}"#)
        XCTAssertTrue(last.done)

        let empty = try OllamaClient.parseStreamLine("")
        XCTAssertNil(empty.text)
    }

    func testStreamErrorLineThrows() {
        XCTAssertThrowsError(try OllamaClient.parseStreamLine(#"{"error":"model not found"}"#))
    }

    func testParsesModelSizes() throws {
        let data = Data(#"{"models":[{"name":"gemma3:4b","size":3300000000},{"name":"x"}]}"#.utf8)
        XCTAssertEqual(try OllamaClient.parseModelInfos(from: data), [
            OllamaModelInfo(name: "gemma3:4b", size: 3_300_000_000),
            OllamaModelInfo(name: "x", size: 0)
        ])
    }

    func testDefaultPromptsAndModes() {
        let model = VoiceAssistantModel.forTesting()
        XCTAssertEqual(model.mainSystemPrompt, SystemPrompts.main)
        XCTAssertEqual(model.emotionSystemPrompt, SystemPrompts.emotion)
        XCTAssertEqual(model.currentEmotionModel, EmotionModel.automaticID)
        XCTAssertEqual(model.listeningMode, VoiceAssistantModel.ListeningMode.interactive)
        XCTAssertEqual(model.voiceEngine.systemPrompt, SystemPrompts.main)
    }

    func testPromptsDoNotUseThinkingFace() {
        XCTAssertFalse(SystemPrompts.emotion.contains("🤔 thinking"))
        XCTAssertTrue(SystemPrompts.emotion.contains("💭"))
    }

    func testSettingsPersist() {
        let suite = "beluga-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = VoiceAssistantModel(defaults: defaults)
        first.setLLMEngine("gemma3:12b")
        first.setEmotionModel("Off")
        first.mainSystemPrompt = "Be brief."
        first.pauseDetection = "high"

        let second = VoiceAssistantModel(defaults: defaults)
        XCTAssertEqual(second.currentLLMEngine, "gemma3:12b")
        XCTAssertEqual(second.currentEmotionModel, "Off")
        XCTAssertEqual(second.mainSystemPrompt, "Be brief.")
        XCTAssertEqual(second.pauseDetection, "high")
        XCTAssertEqual(second.voiceEngine.llmEngineID, "gemma3:12b")
        XCTAssertEqual(second.voiceEngine.systemPrompt, "Be brief.")

        second.resetMainSystemPrompt()
        XCTAssertEqual(second.mainSystemPrompt, SystemPrompts.main)
    }
}
