import XCTest
@testable import VoiceAssistantLibrary

final class HuggingFaceCacheTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/me", isDirectory: true)

    func testDirectoryFollowsTheSameVariablesAsLlamaCpp() {
        func path(_ environment: [String: String]) -> String { HuggingFaceCache.directory(environment: environment, home: home).path }
        XCTAssertEqual(path([:]), "/Users/me/.cache/huggingface/hub")
        XCTAssertEqual(path(["HF_HOME": "/big/hf"]), "/big/hf/hub")
        XCTAssertEqual(path(["HF_HOME": "/big/hf", "HF_HUB_CACHE": "/hub"]), "/hub")
        XCTAssertEqual(path(["HF_HUB_CACHE": ""]), "/Users/me/.cache/huggingface/hub")
    }

    func testFindsACachedFile() throws {
        let files = FileManager.default
        let cache = files.temporaryDirectory.appendingPathComponent("beluga-hf-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? files.removeItem(at: cache) }
        let repo = cache.appendingPathComponent("models--org--name")
        for folder in ["refs", "blobs", "snapshots/abc"] {
            try files.createDirectory(at: repo.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try "abc\n".write(to: repo.appendingPathComponent("refs/main"), atomically: true, encoding: .utf8)
        try "weights".write(to: repo.appendingPathComponent("blobs/123"), atomically: true, encoding: .utf8)
        try files.createSymbolicLink(atPath: repo.appendingPathComponent("snapshots/abc/model.bin").path, withDestinationPath: "../../blobs/123")

        XCTAssertEqual(HuggingFaceCache.file("model.bin", repo: "org/name", in: cache)?.lastPathComponent, "123")
        XCTAssertNil(HuggingFaceCache.file("other.bin", repo: "org/name", in: cache))
        XCTAssertNil(HuggingFaceCache.file("model.bin", repo: "org/other", in: cache))
    }

    // MARK: Downloads

    private func option(_ id: String) -> CatalogModel {
        ModelCatalog.options(for: .brain, runner: .llamaCpp).first { $0.id == id }!
    }

    func testRequestNamesTheExactSize() {
        let gemma = LlamaCppDownload.requestBody(for: option("gemma-4-E4B-it"))
        XCTAssertEqual(gemma["model"] as? String, "ggml-org/gemma-4-E4B-it-GGUF:Q4_0")
        XCTAssertEqual(gemma["sidecars"] as? [String], ["mmproj"])
        let inkling = LlamaCppDownload.requestBody(for: option("Inkling-2-Mini"))
        XCTAssertEqual(inkling["model"] as? String, "ggml-org/Inkling-2-Mini-GGUF:IQ4_NL")
        XCTAssertEqual(inkling["sidecars"] as? [String], [])
    }

    func testDownloadStates() {
        let model = option("Qwen3.8-Flash-Next")
        func state(_ entries: String) -> LlamaCppDownload.State {
            LlamaCppDownload.state(of: model, in: Data("{\"data\":[\(entries)]}".utf8))
        }
        let name = "unsloth/Qwen3.8-Flash-Next-GGUF:"
        let part = "{\"id\":\"\(name)IQ4_XS\",\"status\":{\"value\":\"unloaded\"}}"
        let busy = "{\"id\":\"\(name)UD-IQ4_XS\",\"status\":{\"value\":\"downloading\"}}"
        let stopped = "{\"id\":\"\(name)UD-IQ4_XS\",\"status\":{\"value\":\"incomplete\"}}"
        XCTAssertEqual(state(""), .missing)
        XCTAssertEqual(state("{\"id\":\"ggml-org/other-GGUF:Q4_0\",\"status\":{\"value\":\"unloaded\"}}"), .missing)
        XCTAssertEqual(state("\(part),\(busy)"), .downloading, "The first part of a split model is not the whole model")
        XCTAssertEqual(state("\(part),\(stopped)"), .incomplete)
        XCTAssertEqual(state(part), .finished(id: "\(name)IQ4_XS"))
    }

    func testProgressFromServerEvents() {
        let model = option("gemma-4-E4B-it")
        func event(_ id: String, _ name: String = "download_progress") -> String {
            "data: {\"model\":\"\(id)\",\"event\":\"\(name)\",\"data\":{\"progress\":{\"a.gguf\":{\"done\":515,\"total\":4000}}}}"
        }
        let id = "ggml-org/gemma-4-E4B-it-GGUF:Q4_0"
        let files = LlamaCppDownload.progress(of: model, inEvent: event(id))
        XCTAssertEqual(files, ["a.gguf": .init(done: 515, total: 4000)])
        XCTAssertTrue(LlamaCppDownload.progress(of: model, inEvent: event("org/other-GGUF:Q4_0")).isEmpty)
        XCTAssertTrue(LlamaCppDownload.progress(of: model, inEvent: event(id, "model_status")).isEmpty)
        XCTAssertTrue(LlamaCppDownload.progress(of: model, inEvent: "").isEmpty)

        // Against the model's known size while only its first file has started.
        XCTAssertEqual(LlamaCppDownload.fraction(["a": .init(done: 515_000_000, total: 600_000_000)], of: model), 0.1, accuracy: 0.0001)
        XCTAssertEqual(LlamaCppDownload.fraction(["a": .init(done: 6_000_000_000, total: 6_000_000_000)], of: model), 1)
    }

    func testDeleteTakesTheProjectorOnlyWhenNothingElseUsesIt() {
        func entry(_ id: String, _ sidecars: String) -> String { "{\"id\":\"\(id)\",\"sidecars\":[\(sidecars)]}" }
        func owns(_ entries: [String]) -> Bool {
            LlamaCppRunner.ownsProjector("org/a-GGUF:Q4_0", in: Data("{\"data\":[\(entries.joined(separator: ","))]}".utf8))
        }
        let model = entry("org/a-GGUF:Q4_0", "\"mmproj\"")
        XCTAssertTrue(owns([model, entry("org/b-GGUF:Q4_0", "\"mmproj\"")]))
        XCTAssertFalse(owns([model, entry("org/a-GGUF:Q8_0", "\"mmproj\"")]))
        XCTAssertFalse(owns([entry("org/a-GGUF:Q4_0", "")]))
        XCTAssertFalse(owns([]))
    }

    func testUnfinishedModelsAreNotListed() throws {
        let data = Data("""
        {"data":[{"id":"a","status":{"value":"unloaded"}},{"id":"b","status":{"value":"incomplete"}},
                 {"id":"c","status":{"value":"downloading"}},{"id":"d"}]}
        """.utf8)
        XCTAssertEqual(try LlamaCppRunner.parseModels(from: data), ["a", "d"])
    }

    func testParseBuild() {
        XCTAssertEqual(LlamaCppRunner.parseBuild("version: 1.1.1 (build 12977, commit 1579b0254)"), 12_977)
        XCTAssertEqual(LlamaCppRunner.parseBuild("version: 7123 (abc123)"), 7_123)
        XCTAssertNil(LlamaCppRunner.parseBuild("version: 2.0.0"))
    }
}
