import XCTest
@testable import VoiceAssistantLibrary

final class ModelCatalogTests: XCTestCase {
    private let chat: Set<ModelCapability> = [.chat]

    func testCatalogModelsAreAlwaysListed() {
        for runner in RunnerKind.allCases {
            for role in [ModelRole.brain] {
                let options = ModelCatalog.options(for: role, runner: runner)
                XCTAssertEqual(ModelCatalog.recommended(for: role, runner: runner), options.first)
                let choices = ModelCatalog.choices(for: role, runner: runner, installed: [], memoryGB: 128)
                for option in options {
                    let entry = choices.first { $0.catalog == option }
                    XCTAssertNotNil(entry, "\(option.id) for \(role) on \(runner)")
                    XCTAssertFalse(entry!.isInstalled)
                    XCTAssertEqual(entry!.label, "\(option.displayName) · \(ModelCatalog.formatSize(option.approximateSize)) (local)")
                }
                XCTAssertFalse(choices.contains { $0.label.contains("recommended") })
            }
        }
        // The Brain offers a few models, not just one. LiteRT runs only Gemma.
        XCTAssertEqual(ModelCatalog.options(for: .brain, runner: .litert).count, 2)
        for runner in [RunnerKind.llamaCpp, .ollama] {
            XCTAssertGreaterThanOrEqual(ModelCatalog.options(for: .brain, runner: runner).count, 6)
        }
        XCTAssertNotNil(ModelCatalog.recommended(for: .voice, runner: .ollama))
        XCTAssertNil(ModelCatalog.recommended(for: .voice, runner: .llamaCpp))
    }

    func testFixedChoicesComeFirst() {
        XCTAssertEqual(ModelCatalog.choices(for: .listening, runner: .ollama, installed: []).first?.label, "Automatic: Mac speech (local)")
        XCTAssertEqual(ModelCatalog.choices(for: .voice, runner: .ollama, installed: []).first?.label, "Mac voice (local)")
        XCTAssertNotEqual(ModelCatalog.choices(for: .brain, runner: .ollama, installed: []).first?.id, ModelCatalog.noneID)
    }

    func testDownloadedModelsAreMarked() {
        let installed = [RunnerModel(id: "gemma4:latest", capabilities: [.chat, .transcription]),
                         RunnerModel(id: "qwen4:latest", capabilities: chat),
                         RunnerModel(id: "phonon:latest", capabilities: [.speech])]
        let brain = ModelCatalog.choices(for: .brain, runner: .ollama, installed: installed, memoryGB: 48)
        let catalogIDs = ModelCatalog.options(for: .brain, runner: .ollama).map(\.id)
        XCTAssertEqual(brain.map(\.id), ["gemma4:latest"] + catalogIDs.dropFirst() + ["qwen4:latest"])
        XCTAssertTrue(brain[0].isInstalled)
        XCTAssertEqual(brain[0].label, "Gemma 4 E4B (local, downloaded)")
        XCTAssertFalse(brain[1].isInstalled)
        XCTAssertEqual(brain.last?.label, "qwen4:latest (local, downloaded)")

        // Speech models are only offered as voices, chat models never are.
        let voice = ModelCatalog.choices(for: .voice, runner: .ollama, installed: installed)
        XCTAssertEqual(voice.map(\.id), [ModelCatalog.macID, "kokoro", "phonon:latest"])

        // Listening offers only speech models, never a chat model that takes audio.
        let listening = ModelCatalog.choices(for: .listening, runner: .ollama, installed: installed)
        XCTAssertFalse(listening.contains { $0.id == "gemma4:latest" })
    }

    func testOneModelIsListedOnce() {
        let installed = [RunnerModel(id: "gemma-4-E4B-it", capabilities: [.chat]),
                         RunnerModel(id: "ggml-org/gemma-4-E4B-it-GGUF:Q4_0", capabilities: [.chat])]
        let brain = ModelCatalog.choices(for: .brain, runner: .llamaCpp, installed: installed)
        XCTAssertEqual(brain.filter { $0.label.contains("E4B") }.count, 1)
        XCTAssertEqual(CatalogModel.baseName("gemma-4-E4B-it-Q4_0"), "gemma-4-e4b-it")
    }

    func testBigModelsLeadOnMacsWithEnoughMemory() {
        func brain(_ memoryGB: Int, _ runner: RunnerKind = .llamaCpp) -> [ModelChoice] {
            ModelCatalog.choices(for: .brain, runner: runner, installed: [], memoryGB: memoryGB)
        }
        XCTAssertEqual(brain(48).first?.id, "gemma-4-E4B-it")
        XCTAssertEqual(brain(64).prefix(3).map(\.id), ["Inkling-2-Mini", "Qwen3.8-27B", "gemma-4-E4B-it"])
        XCTAssertEqual(brain(128).prefix(3).map(\.id), ["Qwen3.8-Flash-Next", "Inkling-2-Mini", "Qwen3.8-27B"])
        XCTAssertEqual(brain(64, .ollama).prefix(2).map(\.id), ["inkling-2-mini", "qwen3.8:27b"])
        XCTAssertEqual(brain(48).count, brain(128).count, "Every model stays listed")
        XCTAssertTrue(brain(48).first { $0.id == "Qwen3.8-Flash-Next" }!.label.hasSuffix(" · needs 128 GB of memory"))
        XCTAssertFalse(brain(48).first { $0.id == "Inkling-2-Mini" }!.label.contains("needs"))
        // The default is the fast model, whatever leads the list.
        XCTAssertEqual(ModelCatalog.defaultChoiceID(for: .brain, runner: .llamaCpp), "gemma-4-E4B-it")
    }

    func testCatalogProblems() throws {
        let options = ModelCatalog.options(for: .brain, runner: .llamaCpp)
        let inkling = try XCTUnwrap(options.first { $0.id == "Inkling-2-Mini" })
        XCTAssertNil(ModelSetup.catalogProblem(inkling, memoryGB: 48, llamaCppBuild: 12_977))
        XCTAssertNil(ModelSetup.catalogProblem(inkling, memoryGB: 48, llamaCppBuild: nil))
        XCTAssertTrue(ModelSetup.catalogProblem(inkling, memoryGB: 48, llamaCppBuild: 12_359)!.contains("newer llama.cpp"))
        XCTAssertTrue(ModelSetup.catalogProblem(inkling, memoryGB: 16, llamaCppBuild: 12_977)!.contains("32 GB"))
    }

    func testCatalogMatching() {
        let brain = ModelCatalog.recommended(for: .brain, runner: .ollama)!
        XCTAssertTrue(brain.matches("gemma4"))
        XCTAssertTrue(brain.matches("gemma4:latest"))
        XCTAssertFalse(brain.matches("gemma4:e2b"))
        XCTAssertFalse(brain.matches("gemma4:latest:latest"))
    }

    func testHuggingFaceURLs() {
        let brain = ModelCatalog.recommended(for: .brain, runner: .llamaCpp)!
        XCTAssertEqual(brain.downloadURL(for: brain.files[0])?.absoluteString,
                       "https://huggingface.co/ggml-org/gemma-4-E4B-it-GGUF/resolve/main/gemma-4-E4B-it-Q4_0.gguf")
        XCTAssertTrue(brain.files.contains { $0.hasPrefix("mmproj-") })
        XCTAssertNil(ModelCatalog.recommended(for: .brain, runner: .ollama)!.downloadURL(for: "x"))
    }

    func testDefaults() {
        XCTAssertEqual(ModelCatalog.defaultChoiceID(for: .listening, runner: .llamaCpp), ModelCatalog.autoID)
        XCTAssertEqual(ModelCatalog.defaultChoiceID(for: .voice, runner: .ollama), ModelCatalog.macID)
        XCTAssertEqual(ModelCatalog.defaultChoiceID(for: .brain, runner: .ollama), "gemma4")
        XCTAssertEqual(ModelCatalog.defaultChoiceID(for: .brain, runner: .llamaCpp), "gemma-4-E4B-it")
    }
}

final class ModelSetupTests: XCTestCase {
    func testResolveSelection() {
        let installed = [RunnerModel(id: "gemma4:latest", capabilities: [.chat]), RunnerModel(id: "phonon:latest", capabilities: [.speech])]
        XCTAssertEqual(ModelSetup.resolve(selection: "gemma4", role: .brain, installed: installed), "gemma4:latest")
        XCTAssertNil(ModelSetup.resolve(selection: "gemma3:1b", role: .brain, installed: installed))
        XCTAssertNil(ModelSetup.resolve(selection: ModelCatalog.macID, role: .voice, installed: installed))
        XCTAssertNil(ModelSetup.resolve(selection: ModelCatalog.noneID, role: .brain, installed: installed))
        // The default Brain, found in the Hugging Face cache under its long name.
        let cached = [RunnerModel(id: "ggml-org/gemma-4-E4B-it-GGUF:Q4_0", capabilities: [.chat])]
        XCTAssertEqual(ModelSetup.resolve(selection: "gemma-4-E4B-it", role: .brain, installed: cached), cached[0].id)
        XCTAssertNil(ModelSetup.resolve(selection: "gemma-4-E2B-it", role: .brain, installed: cached))
        // A speech model cannot be the Brain.
        XCTAssertNil(ModelSetup.resolve(selection: "phonon:latest", role: .brain, installed: installed))
    }

    func testSelectionsAreSavedPerRunner() {
        let defaults = makeTestDefaults()
        let setup = ModelSetup.forTesting(defaults: defaults)
        XCTAssertEqual(setup.runnerKind, .llamaCpp)
        setup.select("my-model", for: .brain)
        XCTAssertEqual(ModelSetup.forTesting(defaults: defaults).selection(for: .brain), "my-model")

        setup.runnerKind = .ollama
        XCTAssertEqual(setup.selection(for: .brain), "gemma4")
        XCTAssertEqual(ModelSetup.forTesting(defaults: defaults).runnerKind, .ollama)
    }

    func testOllamaIsDefaultWhenItIsTheOnlyRunner() {
        let setup = ModelSetup.forTesting(runners: [FakeRunner(.llamaCpp, installed: false), FakeRunner(.ollama)])
        XCTAssertEqual(setup.runnerKind, .ollama)
    }

    func testStackResolvesEveryRole() async throws {
        let runner = FakeRunner(.ollama, models: [
            RunnerModel(id: "gemma4:latest", capabilities: [.chat, .transcription]),
            RunnerModel(id: "gemma3:1b", capabilities: [.chat]),
            RunnerModel(id: "phonon:latest", capabilities: [.speech])
        ])
        let setup = ModelSetup.forTesting(runners: [FakeRunner(.llamaCpp, installed: false), runner])
        setup.select("phonon:latest", for: .voice)
        setup.select("gemma4:latest", for: .listening)
        let stack = try await setup.makeStack()
        XCTAssertEqual(stack.brain, "gemma4:latest")
        XCTAssertNotEqual(stack.listening, .runner(model: "gemma4:latest"), "Listening is a speech model or Mac speech")
        guard case .model(_, let voice, let name) = stack.voice else { return XCTFail("Expected a model voice") }
        XCTAssertEqual(voice, "phonon:latest")
        XCTAssertNil(name) // The fake runner reports no voices.
        XCTAssertEqual(stack.speed, 1)
    }

    func testBuiltInListeningNotDownloadedFallsBackToMac() async throws {
        let runner = FakeRunner(.ollama, models: [RunnerModel(id: "gemma4:latest", capabilities: [.chat])])
        let setup = ModelSetup.forTesting(runners: [FakeRunner(.llamaCpp, installed: false), runner])
        setup.select("whisper-small-en", for: .listening)
        setup.select(ModelCatalog.macID, for: .voice)
        if BuiltInModels.whisperSmall.isInstalled() { return } // Only meaningful on a Mac without it.
        let stack = try await setup.makeStack()
        XCTAssertEqual(stack.listening, .mac)
    }

    func testStackWithoutBrainThrows() async {
        let setup = ModelSetup.forTesting()
        do {
            _ = try await setup.makeStack()
            XCTFail("Expected noBrainModel")
        } catch {
            XCTAssertEqual(error as? RunnerError, .noBrainModel)
        }
    }

    func testDeleteRemovesModel() async throws {
        let runner = FakeRunner(.ollama, models: [RunnerModel(id: "gemma4:latest", capabilities: [.chat])])
        let setup = ModelSetup.forTesting(runners: [runner, FakeRunner(.llamaCpp, installed: false)])
        setup.runnerKind = .ollama
        await setup.refresh()
        let choice = try XCTUnwrap(setup.choices(for: .brain).first { $0.id == "gemma4:latest" })
        XCTAssertTrue(setup.canDelete(choice))
        XCTAssertFalse(setup.canDelete(setup.choices(for: .voice).first { $0.id == ModelCatalog.macID }!))
        setup.delete(choice)
        for _ in 0..<100 where setup.installedModels.contains(where: { $0.id == "gemma4:latest" }) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(runner.deleted, ["gemma4:latest"])
        XCTAssertFalse(setup.isReady)
    }

    func testMissingRunnerIsNotReady() async {
        let setup = ModelSetup.forTesting(runners: [FakeRunner(.llamaCpp, installed: false), FakeRunner(.ollama, installed: false)])
        await setup.refresh()
        XCTAssertFalse(setup.isRunnerInstalled)
        XCTAssertFalse(setup.isReady)
    }
}

final class ReadyRunnerTests: XCTestCase {
    func testReadyKindRule() {
        // Fresh Mac: llama.cpp is the default.
        XCTAssertEqual(RunnerKind.readyKind(llamaCppFound: true, ollamaFound: true, llamaCppHasBrain: false, ollamaHasBrain: false), .llamaCpp)
        // Ollama already has a Brain and llama.cpp has none: Ollama.
        XCTAssertEqual(RunnerKind.readyKind(llamaCppFound: true, ollamaFound: true, llamaCppHasBrain: false, ollamaHasBrain: true), .ollama)
        // Both have one: llama.cpp stays the default.
        XCTAssertEqual(RunnerKind.readyKind(llamaCppFound: true, ollamaFound: true, llamaCppHasBrain: true, ollamaHasBrain: true), .llamaCpp)
        XCTAssertEqual(RunnerKind.readyKind(llamaCppFound: false, ollamaFound: true, llamaCppHasBrain: false, ollamaHasBrain: false), .ollama)
    }

    func testAutoPickIsNotSavedAndUserPickWins() async {
        let defaults = makeTestDefaults()
        let ollama = FakeRunner(.ollama, models: [RunnerModel(id: "gemma4:latest", capabilities: [.chat])])
        let setup = ModelSetup.forTesting(defaults: defaults, runners: [FakeRunner(.llamaCpp), ollama])
        XCTAssertEqual(setup.runnerKind, .llamaCpp)
        await setup.pickReadyRunnerIfUnchosen()
        XCTAssertEqual(setup.runnerKind, .ollama)
        XCTAssertFalse(setup.userPickedRunner, "An automatic pick is not saved")

        setup.runnerKind = .llamaCpp
        XCTAssertTrue(setup.userPickedRunner)
        await setup.pickReadyRunnerIfUnchosen()
        XCTAssertEqual(setup.runnerKind, .llamaCpp, "The user's pick is kept")
    }
}

final class AutomaticDeleteTests: XCTestCase {
    func testAutomaticCannotBeDeleted() {
        let setup = ModelSetup.forTesting(runners: [FakeRunner(.llamaCpp, installed: false), FakeRunner(.ollama)])
        XCTAssertFalse(setup.canDelete(ModelChoice(id: ModelCatalog.autoID, label: "Automatic", isInstalled: true)))
    }
}
