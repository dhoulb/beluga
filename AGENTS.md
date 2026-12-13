# AGENTS.md

Instructions for coding agents that work in this repository.

## Project

Beluga is a macOS menu bar voice assistant. It records your voice, converts the speech to text (STT), sends the text to a local LLM through Ollama, and speaks the answer (TTS).

- Language: Swift 5.9, Swift Package Manager. No external dependencies.
- Platform: macOS 13 or later (`Package.swift` sets `.macOS(.v13)`).
- Frameworks: SwiftUI (`MenuBarExtra`), AppKit, AVFoundation, Speech.
- LLM server: Ollama at `http://localhost:11434`.

## Feature map

[`docs/feature-map.md`](docs/feature-map.md) lists every intended feature and its status. **Keep it true:** when you add, change or drop a feature, or confirm one works on a Mac, update the feature map in the same commit.

## Purpose and requirements

Beluga is a private voice assistant. You talk to it and it answers out loud. All AI runs locally (Ollama). No data goes to the cloud. The goal is a natural pace of conversation, not "talk, stop, wait".

Core requirements:

- Menu bar app only (no Dock icon). The icon shows the state: grey = idle, green = listening, other icons while it works.
- Pipeline: record → speech to text → local LLM → speak a short, spoken-style answer.
- Each step has a selectable engine in Settings. The LLM default is `Automatic`, which needs no setup.
- The app must start and work without Ollama. Ollama errors must never crash or block it.

Not built yet: a global hotkey (default Cmd+Shift+V).

Real-time conversation (details in Architecture below):

- Live speech to text while the user speaks.
- On each short pause, a small **emotion model** (Ollama, structured output, default `gemma3:1b`) picks an emoji and decides if the user has finished. The emoji shows in a small black panel that drops from the MacBook notch.
- Only at the end of the turn does the **main model** get the full transcript. It answers in one or two short sentences, spoken sentence by sentence.
- Every model has a default system instruction that the user can edit in Settings.
- Use Ollama for all models. Do not write our own inference code.

### Beluga is not human

Beluga must not pretend to be human. Its emoji reactions give feedback and mood, like the drones in Iain M. Banks' Culture novels, which show their mood with coloured auras.

- Tone: an online, Gen Z group-chat sense of humour (💀 😭 😂 🔥 💯 👀 🫠).
- Prefer a non-face emoji when a good one exists (❤️ 🙏 👍 👂 💭 ✨ 💡). Use a face when it is the natural online reaction, for example 😂 😭 🫠.
- Thinking is always 💭, never 🤔.
- Any emoji is allowed (🐶 🚀). The emotion model prompt gives a recommended set. Code checks only that the result is one emoji.
- Prompts must not tell the LLM to act human or to claim feelings. Beluga speaks as Beluga.

## Current state

The package builds on macOS and all unit tests pass (2026-12-13). Settings and the notch overlay were checked with `--snapshot`. A real spoken conversation has not been tested yet. See `docs/feature-map.md` for the status of each feature and what is planned next.

## Layout

All Swift code is in `app/`. Run all commands from `app/`.

```
AGENTS.md                      This file
CLAUDE.md                      Imports this file for Claude Code
docs/feature-map.md            Intended features and their status (keep up to date)
README.md                      Short user readme
icon.png                       App icon source (make-app.sh makes Beluga.icns)
menubar.png                    Menu bar icon (template image)
app/
  Package.swift                Targets: Beluga (exe), VoiceAssistantLibrary, VoiceAssistantTests
  Sources/App/BelugaApp.swift  @main app, MenuBarExtra, menu UI, AppDelegate (owns the model)
  Sources/App/NotchOverlay.swift  Notch panel: NotchOverlayController, NotchPanel, NotchView
  Sources/App/Snapshot.swift   --snapshot: renders Settings and notch states to PNG, then quits
  Sources/Library/
    VoiceAssistantModel.swift  ObservableObject for the UI; settings (persisted); overlay state
    ConversationEngine.swift   Live conversation: turns, emotion model, streamed answer, barge-in
    ConversationSupport.swift  PauseDetector, SentenceSplitter, OverlayState (pure, tested)
    LiveAudio.swift            LiveTranscriber (AVAudioEngine + live Speech), SentenceSpeaker
    EmotionModel.swift         Emotion model: Automatic choice, JSON schema, parsing, emoji check
    SystemPrompts.swift        Default system instructions; overlay emojis
    VoiceAssistantEngine.swift Push-to-talk pipeline: record → STT → LLM → TTS; PipelineStatus
    Engines.swift              Engine protocols, engines, EngineFactory, VoiceEngineError
    OllamaClient.swift         HTTP client for Ollama (/api/tags, /api/chat, streamed and not)
    AudioManager.swift         AVAudioRecorder to ~/Documents/recording.caf (push to talk)
    VoiceAssistantView.swift   SettingsView, SystemPromptEditor, presentBelugaSettings(for:)
  Tests/VoiceAssistantTests/   XCTest unit tests
  scripts/make-app.sh          Builds and packages build/Beluga.app
  build.ts, package.json       Bun wrapper: clean, swift build, make-app.sh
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
| UI screenshots | `build/Beluga.app/Contents/MacOS/Beluga --snapshot /tmp/beluga-shots` |

Notes:

- `swift run` starts the app without a bundle. The menu bar shows the `mic.circle` SF Symbol, because `menubar.png` is not in `Bundle.main`. Microphone and speech prompts can fail without a bundle. Use `make-app.sh` and `open build/Beluga.app` to test permissions.
- `make-app.sh` tries a release build first and uses debug if that fails. It ad-hoc signs the bundle. Bundle ID: `ai.beluga.app`. `LSUIElement` is true (no Dock icon).
- `bun run test` only runs `swift build`. It does not run tests.
- `--snapshot <folder>` writes `settings.png` and `notch-listening.png`, `notch-reaction.png`, `notch-thinking.png`, `notch-speaking.png`, then quits. It needs no screen-recording permission. Use it to check UI changes yourself, and look at the PNGs before you say a UI change is done.
- A real conversation needs a person at the microphone. The first run asks for microphone and speech-recognition permission.
- The default emotion model needs a small model in Ollama, for example `ollama pull gemma3:1b`.

## Architecture

`AppDelegate` owns one `VoiceAssistantModel`. The menu (`MenuBarExtraMenu`) and the notch overlay (`NotchOverlayController`) both observe it.

"Mode" in Settings picks the flow:

**Conversation (default, `listeningMode = "interactive"`)**: `ConversationEngine`.

1. `start()`: asks for speech and microphone permission, resolves the main and emotion models from `GET /api/tags`, starts `LiveTranscriber`.
2. Each turn: live partial transcripts; `PauseDetector` turns audio levels into `speechStarted`, `shortPause`, `longSilence`.
3. `shortPause` → emotion model (`OllamaClient.chat` with `format: EmotionModel.schema`). Result: reaction emoji, and `respond` ends the turn.
4. `longSilence`, `respond` or "Done Talking" → main model via `streamChat`; `SentenceSplitter` sends each sentence to `SentenceSpeaker`.
5. Loud input while thinking or speaking → barge-in (stop speech, new turn). After the answer a new turn starts. 10 s with no speech → stop.
6. Callbacks (`onPhaseChange`, `onEmoji`, `onError`) update `pipelineStatus`, `currentStatusEmoji` and `overlay` on the model.

Main thread rule: `ConversationEngine`, `LiveTranscriber` and `SentenceSpeaker` are used from the main queue. Audio and Speech callbacks hop to main. Async work hops back with `MainActor.run`. A `generation` counter drops results from cancelled turns.

**Push to talk (`listeningMode = "manual"`)**: `VoiceAssistantEngine`. Record with `AudioManager` → STT engine → `generate(prompt:system:)` → TTS engine. Status goes through `onStatusChange`.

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
- Main `Automatic`: `EngineFactory.resolveAutomaticMainModel(from:)` picks the largest installed Gemma that is not tiny (270m, 1b, e2b) and not over 20 GB. Otherwise `resolveAutomaticModel(from:)`: first name with `gemma`, else `llama`, else `qwen`, else the first. No models → `VoiceEngineError.noModelsInstalled`.
- Emotion `Automatic`: `EmotionModel.resolve` picks `gemma3:1b`, then `gemma3:270m`, `qwen3.5:0.8b`, `granite4:1b`. None → emotion model off (silence timeout only).
- The conversation flow always uses Apple live speech and `AVSpeechSynthesizer`. The STT and TTS engine settings apply to push to talk only.
- `availableLLMEngines` starts as `["Automatic"]`. At launch, and from "Refresh models from Ollama" in Settings, it becomes `["Automatic"] + installed models`. If Ollama is not running, the list does not change and no error shows.
- `llmCapabilities` still lists old IDs (`ollama_llama3`, `ollama_mistral`, `qwen3-coder:30b`). Nothing reads it.

To add an engine: write a class that conforms to the protocol in `Engines.swift`, add a `case` to the `EngineFactory` method, add the ID to the `available…Engines` list in `VoiceAssistantModel`, and add a test in `PipelineTests.swift`.

### Settings

- All settings persist in `UserDefaults` (keys in `VoiceAssistantModel.Key`). Inject `UserDefaults` in tests with `VoiceAssistantModel.forTesting()`.
- System instructions: one editable box per model, defaults in `SystemPrompts`. "Reset to default" restores them.
- Hotkey: shown only. There is no global hotkey yet.
- `VoiceAssistantView` is only used by its preview. Settings open in a separate `NSWindow`, because a sheet does not show reliably from a `MenuBarExtra`. `SettingsView` is one grouped `Form`. Do not wrap it in `NavigationView`: on macOS that makes a thin sidebar column.

## Tests

- Framework: XCTest. Target: `VoiceAssistantTests`. Import with `@testable import VoiceAssistantLibrary`.
- Files:
  - `VoiceAssistantTests.swift`: model defaults and setters.
  - `PipelineTests.swift`: model name mapping, `EngineFactory`, model-to-pipeline sync.
  - `AutomaticLLMTests.swift`: `resolveAutomaticModel`, `/api/tags` parsing, `Automatic` default.
  - `ConversationTests.swift`: emotion model parsing and emoji check, main Automatic, `PauseDetector`, `SentenceSplitter`, stream parsing, settings persistence.
  - `TestHelpers.swift`: `VoiceAssistantModel.forTesting()` (isolated `UserDefaults`). Always use it in tests.
- Tests do not call Ollama, the microphone or speech services. Keep it that way. Test pure functions and types (`resolveAutomaticModel`, `EmotionModel`, `PauseDetector`, `SentenceSplitter`, the `parse…` functions) and the factory.
- `VoiceAssistantModel()` starts a background Ollama refresh. Do not assert the full `availableLLMEngines` list. Assert only its first item.

## Conventions

- Keep UI code in `Sources/App` or `VoiceAssistantView.swift`. Keep logic in `Sources/Library`.
- Mark library types `public` if the app target or tests need them.
- Use `async`/`await`. Wrap callback APIs with `withCheckedContinuation`. Resume a continuation one time only (see `SpeechRecognitionBox` and `SynthesisDelegate`).
- Notch overlay motion: pulse speeds live in `NotchView.pulseScale`. Respect "Reduce motion".
- Errors shown to the user are `LocalizedError` with a short, plain `errorDescription` (`VoiceEngineError`, `OllamaError`).
- Ollama failures must never block launch or crash the app.
- Use `// MARK: -` sections and `///` doc comments, as the existing files do.

## Repository hygiene

- `.gitignore` excludes build output (`app/.build/`, `app/build/`) and `.DS_Store`. Never commit build output.
- `app/.github/workflows/build.yml` does not run, because GitHub only reads `.github/workflows/` at the repo root. It also uses a local path (`/Users/dhoulb/...`) and the old binary name `VoiceAssistant` (the real name is `Beluga`).
- Do not add spec or planning files to the repo. Put intended features in `docs/feature-map.md` and how the code works in this file.
- Do not hard-code `/Users/dhoulb/...` paths. Use paths relative to `app/`.
