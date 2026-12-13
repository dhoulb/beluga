import XCTest
@testable import VoiceAssistantLibrary

// MARK: - Automatic model resolver

final class AutomaticResolverTests: XCTestCase {
    func testSentinelID() {
        XCTAssertEqual(EngineFactory.automaticEngineID, "Automatic")
    }

    func testPrefersGemmaOverLlamaAndQwen() {
        let names = ["llama3:8b", "gemma3:4b", "qwen2.5:7b"]
        XCTAssertEqual(EngineFactory.resolveAutomaticModel(from: names), "gemma3:4b")
    }

    func testPrefersLlamaOverQwen() {
        let names = ["qwen3-coder:30b", "llama3:8b", "mistral:7b"]
        XCTAssertEqual(EngineFactory.resolveAutomaticModel(from: names), "llama3:8b")
    }

    func testFallsBackToQwen() {
        let names = ["mistral:7b", "qwen2.5:7b"]
        XCTAssertEqual(EngineFactory.resolveAutomaticModel(from: names), "qwen2.5:7b")
    }

    func testMatchingIsCaseInsensitive() {
        let names = ["My-Gemma-7B"]
        XCTAssertEqual(EngineFactory.resolveAutomaticModel(from: names), "My-Gemma-7B")
    }

    func testFallsBackToFirstModelWhenNothingMatches() {
        let names = ["phi3:mini", "mistral:7b"]
        XCTAssertEqual(EngineFactory.resolveAutomaticModel(from: names), "phi3:mini")
    }

    func testEmptyListReturnsNil() {
        XCTAssertNil(EngineFactory.resolveAutomaticModel(from: []))
    }
}

// MARK: - /api/tags parsing

final class OllamaTagListParsingTests: XCTestCase {
    func testParsesModelNames() throws {
        let json = """
        {"models":[{"name":"gemma3:4b","model":"gemma3:4b"},{"name":"llama3:8b"}],"something_else":true}
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        XCTAssertEqual(try OllamaClient.parseModelNames(from: data), ["gemma3:4b", "llama3:8b"])
    }

    func testParsesEmptyModelList() throws {
        let data = try XCTUnwrap(#"{"models":[]}"#.data(using: .utf8))
        XCTAssertEqual(try OllamaClient.parseModelNames(from: data), [])
    }

    func testMissingModelsKeyThrows() throws {
        let data = try XCTUnwrap(#"{"error":"not found"}"#.data(using: .utf8))
        XCTAssertThrowsError(try OllamaClient.parseModelNames(from: data)) { error in
            guard case OllamaError.malformedResponse = error else {
                return XCTFail("Expected malformedResponse, got \(error)")
            }
        }
    }

    func testMalformedDataThrows() {
        let data = Data("this is definitely not JSON".utf8)
        XCTAssertThrowsError(try OllamaClient.parseModelNames(from: data)) { error in
            guard case OllamaError.malformedResponse = error else {
                return XCTFail("Expected malformedResponse, got \(error)")
            }
        }
    }
}

// MARK: - Model wiring for the Automatic default

final class AutomaticModelWiringTests: XCTestCase {
    func testDefaultLLMEngineIsAutomatic() {
        let model = VoiceAssistantModel.forTesting()
        XCTAssertEqual(model.currentLLMEngine, EngineFactory.automaticEngineID)
        XCTAssertEqual(model.voiceEngine.llmEngineID, EngineFactory.automaticEngineID)
    }

    func testAvailableLLMEnginesStartsWithAutomaticOnly() {
        // Before any (best-effort) Ollama refresh lands, the list is just
        // the Automatic sentinel — no configuration required. (Checked as
        // "first element" so the test stays valid even if a background
        // refresh happens to land mid-test.)
        let model = VoiceAssistantModel.forTesting()
        XCTAssertEqual(model.availableLLMEngines.first, EngineFactory.automaticEngineID)
    }

    func testSetLLMEngineAcceptsAutomaticSentinel() {
        let model = VoiceAssistantModel.forTesting()
        model.setLLMEngine(EngineFactory.automaticEngineID)
        XCTAssertEqual(model.currentLLMEngine, EngineFactory.automaticEngineID)
        XCTAssertEqual(model.voiceEngine.llmEngineID, EngineFactory.automaticEngineID)
    }

    func testSetLLMEngineAcceptsOllamaModelNames() {
        let model = VoiceAssistantModel.forTesting()
        model.setLLMEngine("gemma3:4b")
        XCTAssertEqual(model.currentLLMEngine, "gemma3:4b")
        XCTAssertEqual(model.voiceEngine.llmEngineID, "gemma3:4b")
    }

    func testSTTAndTTSEngineListsAreUnchanged() {
        let model = VoiceAssistantModel.forTesting()
        XCTAssertEqual(model.availableSTTEngines, ["mac_builtin", "whisper_cpp", "lfm3-audio"])
        XCTAssertEqual(model.availableTTSEngines, ["mac_builtin", "phonon", "lfm3-omni"])
        XCTAssertEqual(model.currentSTTEngine, "mac_builtin")
        XCTAssertEqual(model.currentTTSEngine, "mac_builtin")
    }
}