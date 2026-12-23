import XCTest
@testable import VoiceAssistantLibrary

final class LiteRTTests: XCTestCase {
    func testModelIDsAreTheFileNames() {
        XCTAssertEqual(LiteRTRunner.modelIDs(fileNames: ["b.litertlm", ".DS_Store", "gemma-4-E4B-it-gpu.litertlm", "b.litertlm.partial"]),
                       ["b", "gemma-4-E4B-it-gpu"])
    }

    func testCatalogModelsAreOneFileNamedAfterTheID() {
        let options = ModelCatalog.options(for: .brain, runner: .litert)
        XCTAssertEqual(ModelCatalog.defaultChoiceID(for: .brain, runner: .litert), "gemma-4-E4B-it-gpu")
        for model in options {
            XCTAssertEqual(LiteRTRunner.modelIDs(fileNames: model.files), [model.id])
            XCTAssertNotNil(model.downloadURL(for: model.files[0]))
        }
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
