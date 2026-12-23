import XCTest
@testable import VoiceAssistantLibrary

// MARK: - OpenAI-compatible client

final class OpenAICompatibleClientTests: XCTestCase {
    /// Ollama's `/v1` cannot set the context length, and its default may be
    /// too small for Beluga's prompt.
    func testOllamaChatSetsTheContextLength() throws {
        let body = OpenAICompatibleClient.ollamaBody(OpenAICompatibleClient.chatBody(
            model: "gemma4", messages: [["role": "user", "content": "Hi"]], system: "Be brief.", stream: true,
            jsonSchema: nil, temperature: nil, maxTokens: 1
        ))
        let options = try XCTUnwrap(body["options"] as? [String: Any])
        XCTAssertEqual(options["num_ctx"] as? Int, 32_768)
        XCTAssertEqual(options["temperature"] as? Double, 0)
        XCTAssertEqual(options["num_predict"] as? Int, 1)
        XCTAssertEqual(body["think"] as? Bool, false)
        XCTAssertEqual((body["messages"] as? [[String: String]])?.count, 2)
    }

    func testReadsOllamasOwnReplies() throws {
        let piece = try OpenAICompatibleClient.parseStreamLine(#"{"message":{"role":"assistant","content":"Hi"},"done":false}"#)
        XCTAssertEqual(piece.text, "Hi")
        XCTAssertFalse(piece.done)
        XCTAssertTrue(try OpenAICompatibleClient.parseStreamLine(#"{"message":{"role":"assistant","content":""},"done":true}"#).done)
        XCTAssertThrowsError(try OpenAICompatibleClient.parseStreamLine(#"{"error":"model not found"}"#))
        XCTAssertEqual(try OpenAICompatibleClient.parseChatContent(from: Data(#"{"message":{"content":"Paris"},"done":true}"#.utf8)), "Paris")
    }

    func testChatBodyPutsSystemFirstAndTurnsReasoningOff() {
        let body = OpenAICompatibleClient.chatBody(
            model: "gemma4", messages: [["role": "user", "content": "hi"]], system: "Be brief.",
            stream: true, jsonSchema: nil, temperature: nil, maxTokens: nil
        )
        let messages = body["messages"] as? [[String: String]]
        XCTAssertEqual(messages?.first?["role"], "system")
        XCTAssertEqual(messages?.last?["content"], "hi")
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["reasoning_effort"] as? String, "none")
        XCTAssertNil(body["response_format"])
    }

    func testChatBodyWithSchema() {
        let body = OpenAICompatibleClient.chatBody(
            model: "m", messages: [], system: nil, stream: false,
            jsonSchema: ["type": "object"], temperature: 0, maxTokens: 32
        )
        let format = body["response_format"] as? [String: Any]
        XCTAssertEqual(format?["type"] as? String, "json_schema")
        let schema = (format?["json_schema"] as? [String: Any])?["schema"] as? [String: Any]
        XCTAssertEqual(schema?["type"] as? String, "object")
        XCTAssertEqual(body["max_tokens"] as? Int, 32)
        XCTAssertEqual((body["messages"] as? [Any])?.count, 0)
    }

    func testParsesChatContent() throws {
        let data = Data(#"{"choices":[{"index":0,"message":{"role":"assistant","content":"Paris."}}]}"#.utf8)
        XCTAssertEqual(try OpenAICompatibleClient.parseChatContent(from: data), "Paris.")
        XCTAssertThrowsError(try OpenAICompatibleClient.parseChatContent(from: Data(#"{"error":"x"}"#.utf8)))
    }

    func testParsesStreamLines() throws {
        let piece = try OpenAICompatibleClient.parseStreamLine(#"data: {"choices":[{"delta":{"content":"Hi"},"finish_reason":null}]}"#)
        XCTAssertEqual(piece.text, "Hi")
        XCTAssertFalse(piece.done)

        let last = try OpenAICompatibleClient.parseStreamLine(#"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#)
        XCTAssertTrue(last.done)
        XCTAssertTrue(try OpenAICompatibleClient.parseStreamLine("data: [DONE]").done)
        XCTAssertNil(try OpenAICompatibleClient.parseStreamLine("").text)
        XCTAssertNil(try OpenAICompatibleClient.parseStreamLine(": keep-alive").text)
    }

    func testStreamErrorLineThrows() {
        XCTAssertThrowsError(try OpenAICompatibleClient.parseStreamLine(#"data: {"error":{"message":"model not found"}}"#))
    }

    func testParsesTranscription() throws {
        let data = Data(#"{"text":" What is the capital of France? "}"#.utf8)
        XCTAssertEqual(try OpenAICompatibleClient.parseTranscription(from: data), "What is the capital of France?")
    }

    func testErrorMessageShapes() {
        XCTAssertEqual(OpenAICompatibleClient.errorMessage(in: Data(#"{"error":"not found"}"#.utf8)), "not found")
        XCTAssertEqual(OpenAICompatibleClient.errorMessage(in: Data(#"{"error":{"code":500,"message":"failed to load"}}"#.utf8)), "failed to load")
        XCTAssertNil(OpenAICompatibleClient.errorMessage(in: Data("nope".utf8)))
    }
}

// MARK: - Ollama

final class OllamaClientTests: XCTestCase {
    func testParsesModelInfos() throws {
        let data = Data(#"{"models":[{"name":"gemma3:4b","size":3300000000},{"name":"x"}]}"#.utf8)
        XCTAssertEqual(try OllamaClient.parseModelInfos(from: data), [
            OllamaModelInfo(name: "gemma3:4b", size: 3_300_000_000),
            OllamaModelInfo(name: "x", size: 0)
        ])
        XCTAssertEqual(try OllamaClient.parseModelNames(from: Data(#"{"models":[]}"#.utf8)), [])
        XCTAssertThrowsError(try OllamaClient.parseModelNames(from: Data("not json".utf8)))
    }

    func testParsesCapabilitiesAndVoices() throws {
        let data = Data(#"{"capabilities":["speech"],"voices":["Alfie","default"]}"#.utf8)
        let details = try OllamaClient.parseDetails(from: data)
        XCTAssertEqual(details.capabilities, ["speech"])
        XCTAssertEqual(details.voices, ["Alfie", "default"])
    }

    func testParsesPullProgress() throws {
        let progress = try OllamaClient.parsePullLine(#"{"status":"pulling abc","total":200,"completed":50}"#)
        XCTAssertEqual(progress?.fraction, 0.25)
        XCTAssertEqual(try OllamaClient.parsePullLine(#"{"status":"success"}"#)?.fraction, 1)
        XCTAssertNil(try OllamaClient.parsePullLine(#"{"status":"verifying"}"#)?.fraction)
        XCTAssertThrowsError(try OllamaClient.parsePullLine(#"{"error":"pull model manifest: file does not exist"}"#))
    }

    func testCapabilityMapping() {
        XCTAssertEqual(ModelClassifier.ollamaCapabilities(["completion", "vision", "audio", "tools"]), [.chat, .transcription])
        XCTAssertEqual(ModelClassifier.ollamaCapabilities(["speech"]), [.speech])
        XCTAssertEqual(ModelClassifier.ollamaCapabilities(["embedding"]), [])
    }
}

// MARK: - llama.cpp

final class LlamaCppTests: XCTestCase {
    func testParsesRouterModels() throws {
        let data = Data(#"{"data":[{"id":"gemma-3-1b-it","object":"model"},{"id":"gemma-4-E4B-it"}],"object":"list"}"#.utf8)
        XCTAssertEqual(try LlamaCppRunner.parseModels(from: data), ["gemma-3-1b-it", "gemma-4-E4B-it"])
    }

    func testCapabilitiesByName() {
        XCTAssertEqual(ModelClassifier.llamaCppCapabilities(id: "gemma-3-1b-it"), [.chat])
        XCTAssertEqual(ModelClassifier.llamaCppCapabilities(id: "gemma-4-E4B-it"), [.chat, .transcription])
        XCTAssertEqual(ModelClassifier.llamaCppCapabilities(id: "ggml-org/whisper-small"), [.transcription])
        XCTAssertEqual(ModelClassifier.llamaCppCapabilities(id: "OuteTTS-0.3-500M"), [.speech])
        // In the shared cache, but llama.cpp cannot load it.
        XCTAssertNil(ModelClassifier.llamaCppCapabilities(id: "handy-computer/parakeet-tdt-0.6b-v3-gguf:Q8_0"))
    }

    func testCandidatePathsStartWithHomebrew() {
        let paths = LlamaCppRunner.candidatePaths(environmentPath: "/usr/bin:/opt/homebrew/bin:/Users/me/bin")
        XCTAssertEqual(paths.first, "/opt/homebrew/bin/llama-server")
        XCTAssertTrue(paths.contains("/Users/me/bin/llama-server"))
        XCTAssertEqual(paths.filter { $0 == "/opt/homebrew/bin/llama-server" }.count, 1)
    }

    func testPicksMacArchiveFromReleases() throws {
        let json = """
        [{"tag_name":"latest","assets":[{"name":"nightly-tag.txt","browser_download_url":"https://x/n.txt"}]},
         {"tag_name":"b13171","assets":[
           {"name":"llama-b13171-bin-ubuntu-x64.tar.gz","browser_download_url":"https://x/u.tar.gz"},
           {"name":"llama-b13171-bin-macos-x64.tar.gz","browser_download_url":"https://x/mx.tar.gz"},
           {"name":"llama-b13171-bin-macos-arm64.tar.gz","browser_download_url":"https://x/ma.tar.gz"}]}]
        """
        let arm = try XCTUnwrap(LlamaCppInstaller.pickAsset(fromReleases: Data(json.utf8), arm64: true))
        XCTAssertEqual(arm.tag, "b13171")
        XCTAssertEqual(arm.url.absoluteString, "https://x/ma.tar.gz")
        XCTAssertEqual(LlamaCppInstaller.pickAsset(fromReleases: Data(json.utf8), arm64: false)?.url.absoluteString, "https://x/mx.tar.gz")
        XCTAssertNil(LlamaCppInstaller.pickAsset(fromReleases: Data("[]".utf8), arm64: true))
    }
}

// MARK: - Runner choice

final class RunnerKindTests: XCTestCase {
    func testDefaultIsLlamaCppUnlessOnlyOllamaIsFound() {
        XCTAssertEqual(RunnerKind.defaultKind(llamaCppFound: false, ollamaFound: false), .llamaCpp)
        XCTAssertEqual(RunnerKind.defaultKind(llamaCppFound: true, ollamaFound: true), .llamaCpp)
        XCTAssertEqual(RunnerKind.defaultKind(llamaCppFound: true, ollamaFound: false), .llamaCpp)
        XCTAssertEqual(RunnerKind.defaultKind(llamaCppFound: false, ollamaFound: true), .ollama)
    }
}

final class LeftoverServerTests: XCTestCase {
    func testOnlyBelugasLeftoverServerIsStopped() {
        let dir = "/Users/x/Library/Application Support/Beluga/models"
        let server = "/opt/homebrew/bin/llama-server --models-dir \(dir) --host 127.0.0.1 --port 5"
        XCTAssertTrue(LlamaCppRunner.isLeftoverServer(psLine: "    1 \(server)", modelsDirectory: dir))
        XCTAssertFalse(LlamaCppRunner.isLeftoverServer(psLine: "4321 \(server)", modelsDirectory: dir), "Its Beluga is still running")
        XCTAssertFalse(LlamaCppRunner.isLeftoverServer(psLine: "1 /opt/homebrew/bin/llama-server -m other.gguf", modelsDirectory: dir))
        XCTAssertFalse(LlamaCppRunner.isLeftoverServer(psLine: "", modelsDirectory: dir), "A pid that no longer exists")
    }
}
