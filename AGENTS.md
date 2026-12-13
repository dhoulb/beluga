# AGENTS.md

Instructions for coding agents that work in this repository.

## Project

Beluga is a macOS menu bar voice assistant. It records your voice, converts the speech to text (STT), sends the text to a local LLM through Ollama, and speaks the answer (TTS).

- Language: Swift 5.9, Swift Package Manager. No external dependencies.
- Platform: macOS 13 or later (`Package.swift` sets `.macOS(.v13)`).
- Frameworks: SwiftUI (`MenuBarExtra`), AppKit, AVFoundation, Speech.
- LLM server: Ollama at `http://localhost:11434`.

## Purpose and requirements

Beluga is a private voice assistant. You talk to it and it answers out loud. All AI runs locally (Ollama). No data goes to the cloud. The goal is a natural pace of conversation, not "talk, stop, wait".

Core requirements:

- Menu bar app only (no Dock icon). The icon shows the state: grey = idle, green = listening, other icons while it works.
- Pipeline: record → speech to text → local LLM → speak a short, spoken-style answer.
- Each step has a selectable engine in Settings. The LLM default is `Automatic`, which needs no setup.
- The app must start and work without Ollama. Ollama errors must never crash or block it.

Not built yet:

- Global hotkey to start and stop listening (default Cmd+Shift+V).
- Pause detection sensitivity and manual or interactive listening mode.
- Settings that persist after a restart.

Next goal: real-time conversation. Read `realtime_conversation_spec.md` before you work on it. Summary:

- Live speech to text while the user speaks.
- On each short pause, a small **emotion model** (Ollama, structured output) shows an abstract emoji in the menu bar and decides if the user has finished.
- Only at the end of the turn does the **main model** get the full transcript. It answers in one or two short sentences, spoken sentence by sentence.
- Every model has a default system instruction that the user can edit in Settings.
- Use Ollama for all models. Do not write our own inference code.

### Beluga is not human

Beluga must not pretend to be human. Its reactions give feedback and mood, like the drones in Iain M. Banks' Culture novels, which show their mood with coloured auras.

- Use abstract emojis only: colours, shapes, symbols, weather and nature. Examples: 🟢 🔵 🟣 🟡 🟠 ⚪ ✨ 💫 🌀 〰️ 💭 ❔ ❕ 🌊 🌱 ⚡.
- Do not use face emojis (😀 🤔 😂 🫠), people or gestures (👍 🙏 👋), or body parts (👂 👀).
- Keep the allowed set in one place in code, and reject or replace any emoji the LLM returns that is not in it.
- Prompts must not tell the LLM to act human or to claim feelings. Beluga speaks as Beluga.

## Current state

A half-finished change to streaming LLM output broke the build. **The package does not compile at the moment.** Known causes:

- `Engines.swift`: the `LLMEngine` protocol is missing. A bare `func generateStream(...)` declaration replaced it at file scope. `OllamaLLMEngine`, `EngineFactory` and `VoiceAssistantEngine` still use `LLMEngine`.
- `Engines.swift`: `OllamaLLMEngine.generate` calls `client.chat(...)`. That method no longer exists in `OllamaClient`.
- `OllamaClient.streamChat`: it calls `finish(throwing:)` on a non-throwing `AsyncStream`, calls `URLSession.dataTask(withStreamedRequest:)` (not a real API), and calls the static `serverErrorMessage` as an instance method.
- `VoiceAssistantModel.currentStatusEmoji` and `isThinking` exist but nothing sets them yet.

The fix is step 1 of the spec: restore the non-streaming `LLMEngine` (`generate(prompt:system:) async throws -> String`) and `OllamaClient.chat`, and remove the broken `streamChat`. Do not start code work until Dave says go.

## Layout

All Swift code is in `app/`. Run all commands from `app/`.

```
AGENTS.md                      This file
CLAUDE.md                      Imports this file for Claude Code
README.md                      User readme (partly out of date)
realtime_conversation_spec.md  Spec for real-time conversation (emotion model)
icon.png                       App icon source (make-app.sh makes Beluga.icns)
menubar.png                    Menu bar icon (template image)
app/
  Package.swift                Targets: Beluga (exe), VoiceAssistantLibrary, VoiceAssistantTests
  Sources/App/BelugaApp.swift  @main app, MenuBarExtra, menu UI, AppDelegate
  Sources/Library/
    VoiceAssistantModel.swift  ObservableObject for the UI; engine lists; settings
    VoiceAssistantEngine.swift Pipeline: record → STT → LLM → TTS; PipelineStatus
    Engines.swift              Engine protocols, engines, EngineFactory, VoiceEngineError
    OllamaClient.swift         HTTP client for Ollama (/api/tags, /api/chat)
    AudioManager.swift         AVAudioRecorder to ~/Documents/recording.caf
    VoiceAssistantView.swift   SettingsView and presentBelugaSettings(for:)
  Tests/VoiceAssistantTests/   XCTest unit tests
  scripts/make-app.sh          Builds and packages build/Beluga.app
  build.ts, package.json       Bun wrapper: clean, swift build, make-app.sh
  BUILD_INSTRUCTIONS.md        Old build notes (partly out of date)
  .github/workflows/build.yml  CI file. Not active (see below)
```

## Commands

Run from `app/`. You need macOS with Xcode. The Speech, AVFoundation and AppKit frameworks do not exist on Linux, so you cannot build or test in a Linux container.

| Task | Command |
| --- | --- |
| Debug build | `swift build` |
| Release build | `swift build -c release` |
| Run tests | `swift test` |
| Run one test | `swift test --filter AutomaticResolverTests` |
| Run the app (no bundle) | `swift run Beluga` |
| Build `.app` bundle | `./scripts/make-app.sh` (output: `app/build/Beluga.app`) |
| Bun build | `bun run build` (deletes `.build`, builds, then runs `make-app.sh`) |

Notes:

- `swift run` starts the app without a bundle. The menu bar shows the `mic.circle` SF Symbol, because `menubar.png` is not in `Bundle.main`. Microphone and speech prompts can fail without a bundle. Use `make-app.sh` and `open build/Beluga.app` to test permissions.
- `make-app.sh` tries a release build first and uses debug if that fails. It ad-hoc signs the bundle. Bundle ID: `ai.beluga.app`. `LSUIElement` is true (no Dock icon).
- `bun run test` only runs `swift build`. It does not run tests.

## Architecture

1. `BelugaApp` shows a `MenuBarExtra`. `MenuBarExtraMenu` owns a `VoiceAssistantModel`.
2. "Start Listening" calls `model.startListening()` → `VoiceAssistantEngine.startListening()`. This asks for microphone access and starts `AudioManager`.
3. "Stop Listening" calls `stopListeningAndRespond()`. The engine stops recording, then:
   - STT: `EngineFactory.makeSTTEngine(for:)` → `transcribe(fileURL:)`.
   - LLM: `makeLLMEngine()` → `generate(prompt:system:)` with `VoiceAssistantEngine.defaultSystemPrompt`.
   - TTS: `EngineFactory.makeTTSEngine(for:)` → `speak(text:)`.
4. The engine reports each step through `onStatusChange`. The model copies the status to `pipelineStatus`, `isListening` and `lastErrorMessage` on the main thread.

`PipelineStatus` values: `idle`, `recording`, `transcribing`, `thinking`, `speaking`, `error`.

### Engines

Engine IDs are plain strings. The settings UI shows them and `EngineFactory` maps them to classes.

| Kind | ID | Class | Status |
| --- | --- | --- | --- |
| STT | `mac_builtin` | `MacBuiltinSTTEngine` (Speech framework) | Works. Default. |
| STT | `whisper_cpp` | `WhisperCppSTTEngine` | Stub. Throws `notImplemented`. |
| STT | `lfm3-audio` | `Lfm3AudioSTTEngine` | Stub. Throws `notImplemented`. |
| LLM | `Automatic` | `OllamaLLMEngine` | Default. Picks an installed model. |
| LLM | any Ollama model name | `OllamaLLMEngine` | Uses that model. |
| TTS | `mac_builtin` | `MacBuiltinTTSEngine` (`AVSpeechSynthesizer`) | Works. Default. |
| TTS | `phonon` | `PhononTTSEngine` | Stub. Throws `notImplemented`. |
| TTS | `lfm3-omni` | `Lfm3OmniTTSEngine` | Stub. Throws `notImplemented`. |

Rules:

- Unknown STT and TTS IDs fall back to `mac_builtin`.
- LLM IDs: `OllamaClient.ollamaModelName(for:)` removes an `ollama_` prefix (`ollama_llama3` → `llama3`). Other names pass through.
- `Automatic`: the engine calls `GET /api/tags`, then `EngineFactory.resolveAutomaticModel(from:)` picks the first name that contains `gemma`, else `llama`, else `qwen`, else the first model. No models → `VoiceEngineError.noModelsInstalled`.
- `availableLLMEngines` starts as `["Automatic"]`. At launch, and from "Refresh models from Ollama" in Settings, it becomes `["Automatic"] + installed models`. If Ollama is not running, the list does not change and no error shows.
- `llmCapabilities` still lists old IDs (`ollama_llama3`, `ollama_mistral`, `qwen3-coder:30b`). Nothing reads it.

To add an engine: write a class that conforms to the protocol in `Engines.swift`, add a `case` to the `EngineFactory` method, add the ID to the `available…Engines` list in `VoiceAssistantModel`, and add a test in `PipelineTests.swift`.

### Settings that do nothing yet

- Hotkey: the "Set Hotkey" button is empty. There is no global hotkey.
- Pause detection (`low`/`medium`/`high`) and listening mode (`manual`/`interactive`): the UI stores them, but the pipeline does not read them.
- No setting persists. All values reset when the app restarts.
- `VoiceAssistantView` is only used by its preview. The menu UI is in `BelugaApp.swift`. Settings open in a separate `NSWindow`, because a sheet does not show reliably from a `MenuBarExtra`.

## Tests

- Framework: XCTest. Target: `VoiceAssistantTests`. Import with `@testable import VoiceAssistantLibrary`.
- Files:
  - `VoiceAssistantTests.swift`: model defaults and setters.
  - `PipelineTests.swift`: model name mapping, `EngineFactory`, model-to-pipeline sync.
  - `AutomaticLLMTests.swift`: `resolveAutomaticModel`, `/api/tags` parsing, `Automatic` default.
- Tests do not call Ollama, the microphone or speech services. Keep it that way. Test pure functions (`resolveAutomaticModel`, `parseModelNames`, `ollamaModelName`) and the factory.
- `VoiceAssistantModel()` starts a background Ollama refresh. Do not assert the full `availableLLMEngines` list. Assert only its first item.

## Conventions

- Keep UI code in `Sources/App` or `VoiceAssistantView.swift`. Keep logic in `Sources/Library`.
- Mark library types `public` if the app target or tests need them.
- Use `async`/`await`. Wrap callback APIs with `withCheckedContinuation`. Resume a continuation one time only (see `SpeechRecognitionBox` and `SynthesisDelegate`).
- Errors shown to the user are `LocalizedError` with a short, plain `errorDescription` (`VoiceEngineError`, `OllamaError`).
- Ollama failures must never block launch or crash the app.
- Use `// MARK: -` sections and `///` doc comments, as the existing files do.

## Repository hygiene

- There is no `.gitignore`. Build output is committed by mistake: `app/.build/`, `app/build/Beluga.app/` and `.DS_Store` files. Do not commit new build output. Do not edit files in those folders.
- `app/.github/workflows/build.yml` does not run, because GitHub only reads `.github/workflows/` at the repo root. It also uses a local path (`/Users/dhoulb/...`) and the old binary name `VoiceAssistant` (the real name is `Beluga`).
- `README.md`, `app/README.md` and `app/BUILD_INSTRUCTIONS.md` are partly out of date. They name `Sources/App/main.swift`, a `Resources/` folder and macOS 12. Trust the code and this file.
- Do not hard-code `/Users/dhoulb/...` paths. Use paths relative to `app/`.
