import XCTest
@testable import VoiceAssistantLibrary

final class VoiceAssistantTests: XCTestCase {
    func testInitialListeningState() {
        let model = VoiceAssistantModel.forTesting()
        XCTAssertFalse(model.isListening)
    }

    func testToggleListening() {
        let model = VoiceAssistantModel.forTesting()
        model.toggleListening()
        XCTAssertTrue(model.isListening)
        model.toggleListening()
        XCTAssertFalse(model.isListening)
    }

    func testEngineDefaults() {
        let model = VoiceAssistantModel.forTesting()
        XCTAssertEqual(model.currentSTTEngine, "mac_builtin")
        // The LLM engine defaults to the "Automatic" sentinel, which needs
        // no configuration.
        XCTAssertEqual(model.currentLLMEngine, "Automatic")
        XCTAssertEqual(model.currentTTSEngine, "mac_builtin")
    }

    func testSetEngines() {
        let model = VoiceAssistantModel.forTesting()
        model.setSTTEngine("whisper_cpp")
        model.setLLMEngine("ollama_mistral")
        model.setTTSEngine("phonon")
        XCTAssertEqual(model.currentSTTEngine, "whisper_cpp")
        XCTAssertEqual(model.currentLLMEngine, "ollama_mistral")
        XCTAssertEqual(model.currentTTSEngine, "phonon")
    }
}