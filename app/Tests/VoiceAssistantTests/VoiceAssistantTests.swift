import XCTest
@testable import VoiceAssistantLibrary

final class VoiceAssistantTests: XCTestCase {
    func testDefaults() {
        let model = VoiceAssistantModel.forTesting()
        XCTAssertFalse(model.isListening)
        XCTAssertFalse(model.isConversationActive)
        XCTAssertEqual(model.pipelineStatus, .idle)
        XCTAssertEqual(model.listeningMode, .toggle)
        XCTAssertTrue(model.detectEndOfTurn)
        XCTAssertEqual(model.respondAfterPauses, 0, "Respond after pauses is Off by default")
        XCTAssertEqual(model.hotkey, .standard)
        XCTAssertEqual(model.mainSystemPrompt, SystemPrompts.main)
        XCTAssertEqual(model.emotionSystemPrompt, SystemPrompts.emotion)
    }

    func testMenuAsksForSetupUntilBrainIsInstalled() {
        let model = VoiceAssistantModel.forTesting()
        XCTAssertFalse(model.isReady)
        XCTAssertTrue(model.needsSetup)
        XCTAssertEqual(model.listenMenuTitle, "Start listening")
    }

    func testReadyWhenBrainIsInstalled() async {
        let runner = FakeRunner(.llamaCpp, models: [RunnerModel(id: "gemma-4-E4B-it", capabilities: [.chat, .transcription])])
        let model = VoiceAssistantModel.forTesting(runners: [runner, FakeRunner(.ollama, installed: false)])
        await model.modelSetup.refresh()
        XCTAssertTrue(model.isReady)
        XCTAssertFalse(model.needsSetup)
        XCTAssertEqual(model.listenMenuTitle, "Start listening")
    }

    func testDetectionNeedsAnEmotionModel() {
        let model = VoiceAssistantModel.forTesting()
        XCTAssertTrue(model.isDetectionActive)
        model.modelSetup.select(ModelCatalog.noneID, for: .emotion)
        XCTAssertFalse(model.isDetectionActive)
        XCTAssertTrue(model.detectEndOfTurn, "The user's choice is kept for when an emotion model returns")
    }

    func testSettingsPersist() {
        let defaults = makeTestDefaults()
        let first = VoiceAssistantModel.forTesting(defaults: defaults)
        first.listeningMode = .pushToTalk
        first.detectEndOfTurn = false
        first.mainSystemPrompt = "Be brief."
        first.respondAfterPauses = 8

        let second = VoiceAssistantModel.forTesting(defaults: defaults)
        XCTAssertEqual(second.listeningMode, .pushToTalk)
        XCTAssertFalse(second.detectEndOfTurn)
        XCTAssertEqual(second.mainSystemPrompt, "Be brief.")
        XCTAssertEqual(second.respondAfterPauses, 8)

        second.resetMainSystemPrompt()
        XCTAssertEqual(second.mainSystemPrompt, SystemPrompts.main)
    }

    /// "Keep listening" (Dave, 2026-12-13): on by default, it applies to
    /// Toggle and wake word starts, whatever ends the turn. Push to talk and
    /// "Keep listening" off stop after each answer.
    func testKeepListeningDecidesWhetherBelugaContinues() {
        func config(_ mode: ListeningMode, _ detect: Bool, pause: Int = 0, keep: Bool = true, wake: Bool = false) -> ConversationConfig {
            var config = ConversationConfig(mode: mode, detectEndOfTurn: detect, mainPrompt: "", emotionPrompt: "",
                                            timings: .afterPause(seconds: pause), keepListening: keep)
            config.startedByWakeWord = wake
            return config
        }
        XCTAssertTrue(config(.toggle, true).continuesAfterAnswer)
        XCTAssertTrue(config(.toggle, false).continuesAfterAnswer, "The hotkey ends each turn; Beluga keeps listening")
        XCTAssertTrue(config(.toggle, false, pause: 4).continuesAfterAnswer)
        XCTAssertFalse(config(.toggle, true, keep: false).continuesAfterAnswer)
        XCTAssertFalse(config(.pushToTalk, true).continuesAfterAnswer)
        XCTAssertFalse(config(.pushToTalk, false, pause: 8).continuesAfterAnswer)
        XCTAssertTrue(config(.pushToTalk, false, wake: true).continuesAfterAnswer, "Wake word starts keep listening in any mode")
        XCTAssertFalse(config(.pushToTalk, false, keep: false, wake: true).continuesAfterAnswer)
        XCTAssertFalse(config(.toggle, false).endsTurnsAutomatically)
    }

    func testWakeWordTurnsAlwaysEndByThemselves() {
        var config = ConversationConfig(mode: .toggle, detectEndOfTurn: false, mainPrompt: "", emotionPrompt: "", timings: .afterPause(seconds: 0))
        XCTAssertFalse(config.endsTurnsAutomatically)
        config.startedByWakeWord = true
        XCTAssertTrue(config.endsTurnsAutomatically)
        XCTAssertEqual(config.effectiveTimings.longSilence, ConversationConfig.wakeWordSilence)
        config.detectEndOfTurn = true
        XCTAssertEqual(config.effectiveTimings.longSilence, ConversationConfig.wakeWordBackupSilence, "A backup to the emotion model")
        config.timings = .afterPause(seconds: 8)
        XCTAssertEqual(config.effectiveTimings.longSilence, 8, "A chosen pause wins")
    }

    func testWakeWordSettingsDefaultsAndPersistence() {
        let defaults = makeTestDefaults()
        let model = VoiceAssistantModel.forTesting(defaults: defaults)
        XCTAssertFalse(model.wakeWordEnabled, "Off by default: the microphone stays on")
        XCTAssertEqual(model.wakeWord, "Beluga")
        XCTAssertTrue(model.keepListening)
        model.wakeWordEnabled = true
        model.wakeWord = "Jarvis"
        model.keepListening = false
        let again = VoiceAssistantModel.forTesting(defaults: defaults)
        XCTAssertTrue(again.wakeWordEnabled)
        XCTAssertEqual(again.wakeWord, "Jarvis")
        XCTAssertFalse(again.keepListening)
        again.wakeWord = "  "
        XCTAssertEqual(again.effectiveWakeWord, "Beluga", "An empty word falls back to Beluga")
    }

    /// 2026-12-14: a --snapshot run switched the real settings to Ollama for
    /// a moment. Switching runner in one settings store must never touch another.
    func testSwitchingRunnerOnlyChangesItsOwnSettings() {
        let real = makeTestDefaults()
        real.set(RunnerKind.llamaCpp.rawValue, forKey: "runner")
        let scratch = makeTestDefaults()
        let setup = ModelSetup.forTesting(defaults: scratch)
        setup.runnerKind = .ollama
        XCTAssertEqual(scratch.string(forKey: "runner"), RunnerKind.ollama.rawValue)
        XCTAssertEqual(real.string(forKey: "runner"), RunnerKind.llamaCpp.rawValue)
    }

    func testRememberConversationSetting() {
        let defaults = makeTestDefaults()
        let model = VoiceAssistantModel.forTesting(defaults: defaults)
        XCTAssertEqual(model.memoryMinutes, 2, "2 minutes by default")
        model.memoryMinutes = 60
        XCTAssertEqual(VoiceAssistantModel.forTesting(defaults: defaults).memoryMinutes, 60)
        defaults.set(7, forKey: "memoryMinutes")
        XCTAssertEqual(VoiceAssistantModel.forTesting(defaults: defaults).memoryMinutes, 2, "Unknown values go back to the default")
    }

    func testDefaultPromptsAreNotSaved() {
        let defaults = makeTestDefaults()
        let model = VoiceAssistantModel.forTesting(defaults: defaults)
        model.mainSystemPrompt = "Talk like a pirate."
        XCTAssertEqual(defaults.string(forKey: "mainSystemPrompt"), "Talk like a pirate.")
        model.resetMainSystemPrompt()
        XCTAssertNil(defaults.string(forKey: "mainSystemPrompt"), "The default is not saved, so a new default reaches the user")
    }

    func testSavedOldDefaultPromptUsesTheNewDefault() {
        let defaults = makeTestDefaults()
        defaults.set(SystemPrompts.pastMains[0], forKey: "mainSystemPrompt")
        XCTAssertEqual(VoiceAssistantModel.forTesting(defaults: defaults).mainSystemPrompt, SystemPrompts.main)
        defaults.set("Talk like a pirate.", forKey: "mainSystemPrompt")
        XCTAssertEqual(VoiceAssistantModel.forTesting(defaults: defaults).mainSystemPrompt, "Talk like a pirate.")
    }
}
