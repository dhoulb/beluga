import XCTest
@testable import VoiceAssistantLibrary

// MARK: - Ollama model-name mapping

final class OllamaModelNameTests: XCTestCase {
    func testStripsOllamaPrefix() {
        XCTAssertEqual(OllamaClient.ollamaModelName(for: "ollama_llama3"), "llama3")
        XCTAssertEqual(OllamaClient.ollamaModelName(for: "ollama_mistral"), "mistral")
    }

    func testPassesThroughOllamaTags() {
        XCTAssertEqual(OllamaClient.ollamaModelName(for: "qwen3-coder:30b"), "qwen3-coder:30b")
    }

    func testPassesThroughPlainNames() {
        XCTAssertEqual(OllamaClient.ollamaModelName(for: "llama3"), "llama3")
    }

    func testDefaultBaseURL() {
        XCTAssertEqual(OllamaClient.defaultBaseURL.absoluteString, "http://localhost:11434")
    }

    func testBaseURLIsOverridable() {
        let custom = URL(string: "http://127.0.0.1:9999")!
        XCTAssertEqual(OllamaClient(baseURL: custom).baseURL, custom)
        XCTAssertEqual(OllamaClient().baseURL, OllamaClient.defaultBaseURL)
    }
}

// MARK: - Engine factory

final class EngineFactoryTests: XCTestCase {
    func testSTTEngineSelection() {
        XCTAssertTrue(EngineFactory.makeSTTEngine(for: "mac_builtin") is MacBuiltinSTTEngine)
        XCTAssertTrue(EngineFactory.makeSTTEngine(for: "whisper_cpp") is WhisperCppSTTEngine)
        XCTAssertTrue(EngineFactory.makeSTTEngine(for: "lfm3-audio") is Lfm3AudioSTTEngine)
    }

    func testTTSEngineSelection() {
        XCTAssertTrue(EngineFactory.makeTTSEngine(for: "mac_builtin") is MacBuiltinTTSEngine)
        XCTAssertTrue(EngineFactory.makeTTSEngine(for: "phonon") is PhononTTSEngine)
        XCTAssertTrue(EngineFactory.makeTTSEngine(for: "lfm3-omni") is Lfm3OmniTTSEngine)
    }

    func testLLMEngineUsesOllamaModelName() throws {
        let mistral = try XCTUnwrap(EngineFactory.makeLLMEngine(for: "ollama_mistral") as? OllamaLLMEngine)
        XCTAssertEqual(mistral.model, "mistral")

        let llama = try XCTUnwrap(EngineFactory.makeLLMEngine(for: "ollama_llama3") as? OllamaLLMEngine)
        XCTAssertEqual(llama.model, "llama3")

        let qwen = try XCTUnwrap(EngineFactory.makeLLMEngine(for: "qwen3-coder:30b") as? OllamaLLMEngine)
        XCTAssertEqual(qwen.model, "qwen3-coder:30b")
    }

    func testUnknownEngineIDsFallBackToBuiltIn() {
        XCTAssertTrue(EngineFactory.makeSTTEngine(for: "does_not_exist") is MacBuiltinSTTEngine)
        XCTAssertTrue(EngineFactory.makeTTSEngine(for: "does_not_exist") is MacBuiltinTTSEngine)
    }

    func testStubSTTEngineThrowsNotImplemented() async {
        let engine = EngineFactory.makeSTTEngine(for: "whisper_cpp")
        do {
            _ = try await engine.transcribe(fileURL: URL(fileURLWithPath: "/tmp/does-not-exist.caf"))
            XCTFail("Expected the whisper_cpp stub to throw")
        } catch let error as VoiceEngineError {
            guard case .notImplemented = error else {
                XCTFail("Expected notImplemented, got \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testStubTTSEngineThrowsNotImplemented() async {
        let engine = EngineFactory.makeTTSEngine(for: "phonon")
        do {
            try await engine.speak(text: "hello")
            XCTFail("Expected the phonon stub to throw")
        } catch let error as VoiceEngineError {
            guard case .notImplemented = error else {
                XCTFail("Expected notImplemented, got \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }
}

// MARK: - Model ↔ pipeline wiring

final class ModelPipelineWiringTests: XCTestCase {
    func testPipelineStartsIdle() {
        let model = VoiceAssistantModel.forTesting()
        XCTAssertEqual(model.pipelineStatus, .idle)
        XCTAssertNil(model.lastErrorMessage)
        XCTAssertFalse(model.isPipelineBusy)
        XCTAssertEqual(model.statusText, "Not Listening")
    }

    func testEngineSelectionsAreSyncedToPipeline() {
        let model = VoiceAssistantModel.forTesting()
        model.setSTTEngine("lfm3-audio")
        model.setLLMEngine("qwen3-coder:30b")
        model.setTTSEngine("lfm3-omni")
        XCTAssertEqual(model.voiceEngine.sttEngineID, "lfm3-audio")
        XCTAssertEqual(model.voiceEngine.llmEngineID, "qwen3-coder:30b")
        XCTAssertEqual(model.voiceEngine.ttsEngineID, "lfm3-omni")
    }

    func testPipelineDefaultsMatchModelDefaults() {
        let model = VoiceAssistantModel.forTesting()
        XCTAssertEqual(model.voiceEngine.sttEngineID, model.currentSTTEngine)
        XCTAssertEqual(model.voiceEngine.llmEngineID, model.currentLLMEngine)
        XCTAssertEqual(model.voiceEngine.ttsEngineID, model.currentTTSEngine)
    }
}
// MARK: - /api/chat parsing

final class OllamaChatParsingTests: XCTestCase {
    func testParsesReplyContent() throws {
        let json = """
        {"model":"gemma3:4b","message":{"role":"assistant","content":"Paris is the capital of France."},"done":true}
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        XCTAssertEqual(try OllamaClient.parseChatContent(from: data), "Paris is the capital of France.")
    }

    func testMissingMessageThrows() throws {
        let data = try XCTUnwrap(#"{"error":"model not found"}"#.data(using: .utf8))
        XCTAssertThrowsError(try OllamaClient.parseChatContent(from: data)) { error in
            guard case OllamaError.malformedResponse = error else {
                return XCTFail("Expected malformedResponse, got \(error)")
            }
        }
    }
}
