import XCTest
@testable import VoiceAssistantLibrary

final class LiteRTTests: XCTestCase {
    func testModelIDsAreTheFileNames() {
        let files = ["b.litertlm", ".DS_Store", "gemma-4-E4B-it-gpu.litertlm", "b.litertlm.partial", "gemma-4-E2B-it_coreai_4k_32k.litertlm"]
        XCTAssertEqual(LiteRTRunner(.litert).modelIDs(fileNames: files), ["b", "gemma-4-E4B-it-gpu"])
        XCTAssertEqual(LiteRTRunner(.litertNeuralEngine).modelIDs(fileNames: files), ["gemma-4-E2B-it_coreai_4k_32k"])
    }

    func testCatalogModelsAreOneFileNamedAfterTheID() {
        XCTAssertEqual(ModelCatalog.defaultChoiceID(for: .brain, runner: .litert), "gemma-4-E4B-it-gpu")
        for kind in [RunnerKind.litert, .litertNeuralEngine] {
            for model in ModelCatalog.options(for: .brain, runner: kind) {
                XCTAssertEqual(model.runner, kind)
                XCTAssertEqual(LiteRTRunner(kind).modelIDs(fileNames: model.files), [model.id])
                XCTAssertNotNil(model.downloadURL(for: model.files[0]))
            }
        }
    }

    /// Dave, 2026-12-23: E2B only on the Neural Engine, E4B and E2B on the GPU.
    func testModelsPerLiteRTRunner() {
        XCTAssertEqual(ModelCatalog.options(for: .brain, runner: .litertNeuralEngine).map(\.displayName), ["Gemma 4 E2B"])
        XCTAssertEqual(ModelCatalog.options(for: .brain, runner: .litert).map(\.displayName), ["Gemma 4 E4B", "Gemma 4 E2B"])
    }

    func testNeuralEngineNeedsMacOS27() {
        XCTAssertEqual(RunnerKind.litertNeuralEngine.macProblem(macOS: 26), "LiteRT Neural Engine needs macOS 27 or later. This Mac has macOS 26.")
        XCTAssertNil(RunnerKind.litertNeuralEngine.macProblem(macOS: 27))
        for kind in RunnerKind.allCases where kind != .litertNeuralEngine {
            XCTAssertNil(kind.macProblem(macOS: 13))
        }
    }

    /// A choice saved when there was one LiteRT option is the GPU one.
    func testSavedLiteRTChoiceIsTheGPU() {
        XCTAssertEqual(RunnerKind(rawValue: "litert")?.displayName, "LiteRT GPU")
    }

    /// The llama.cpp copy of Gemma must not count as LiteRT's, or the other way round.
    func testLlamaCppAndLiteRTCopiesAreDifferentModels() {
        let litert = RunnerModel(id: "gemma-4-E4B-it-gpu", capabilities: [.chat])
        XCTAssertEqual(ModelSetup.resolve(selection: "gemma-4-E4B-it-gpu", role: .brain, installed: [litert]), "gemma-4-E4B-it-gpu")
        XCTAssertNil(ModelSetup.resolve(selection: "gemma-4-E4B-it", role: .brain, installed: [litert]))
    }

    func testOnlyOllamaGetsNoGrammar() {
        func takesGrammar(_ kind: RunnerKind) -> Bool {
            OpenAICompatibleClient(baseURL: URL(string: "http://127.0.0.1:1")!, runnerName: kind.displayName).takesGrammar
        }
        XCTAssertTrue(takesGrammar(.llamaCpp))
        XCTAssertTrue(takesGrammar(.litert))
        XCTAssertTrue(takesGrammar(.litertNeuralEngine))
        XCTAssertFalse(takesGrammar(.ollama))
    }

    func testLiteRTIsNeverPickedForTheUser() {
        let setup = ModelSetup.forTesting(runners: [FakeRunner(.llamaCpp, installed: false), FakeRunner(.ollama, installed: false), FakeRunner(.litert)])
        XCTAssertEqual(setup.runnerKind, .llamaCpp)
    }

    /// The server turns the grammar into a regular expression, so no rule may
    /// lead back to itself.
    func testBelugaGrammarHasNoLoops() {
        for grammar in [ToolPrompts.grammar, ToolPrompts.answerGrammar] {
            var rules: [String: Set<String>] = [:]
            for line in grammar.split(separator: "\n") {
                let parts = line.components(separatedBy: "::=")
                guard parts.count == 2 else { continue }
                // Only the rule names: no quoted text and no [character] sets.
                let body = parts[1].replacingOccurrences(of: #""(?:[^"\\]|\\.)*"|\[(?:[^\]\\]|\\.)*\]"#, with: " ", options: .regularExpression)
                rules[parts[0].trimmingCharacters(in: .whitespaces)] = Set(body.components(separatedBy: CharacterSet(charactersIn: " ()|?*+")).filter { !$0.isEmpty })
            }
            func loops(_ name: String, _ seen: Set<String>) -> Bool {
                seen.contains(name) || (rules[name] ?? []).contains { loops($0, seen.union([name])) }
            }
            XCTAssertNotNil(rules["root"])
            XCTAssertFalse(loops("root", []))
        }
    }
}
