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
        XCTAssertEqual(model.hotkey, "Command+Shift+V")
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

    func testOnlyHandsFreeToggleContinuesAfterAnswer() {
        func config(_ mode: ListeningMode, _ detect: Bool, pause: Int = 0) -> ConversationConfig {
            ConversationConfig(mode: mode, detectEndOfTurn: detect, mainPrompt: "", emotionPrompt: "", timings: .afterPause(seconds: pause))
        }
        XCTAssertTrue(config(.toggle, true).continuesAfterAnswer)
        XCTAssertFalse(config(.toggle, false).continuesAfterAnswer)
        XCTAssertTrue(config(.toggle, false, pause: 4).continuesAfterAnswer, "Pauses alone can end turns")
        XCTAssertFalse(config(.pushToTalk, true).continuesAfterAnswer)
        XCTAssertFalse(config(.pushToTalk, false, pause: 8).continuesAfterAnswer)
        XCTAssertFalse(config(.toggle, false).endsTurnsAutomatically)
    }
}
