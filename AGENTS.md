# AGENTS.md

Instructions for coding agents that work in this repository.

## Project

Beluga is a macOS menu bar voice assistant. It listens to your voice, turns the speech into text, sends the text to a local model, and speaks the answer. Models run in a local **runner**: llama.cpp (the default) or Ollama.

- Language: Swift 5.9, Swift Package Manager. No Swift package dependencies.
- Platform: macOS 13 or later (`Package.swift` sets `.macOS(.v13)`).
- Frameworks: SwiftUI (`MenuBarExtra`), AppKit, AVFoundation, Speech, Carbon (global hotkey).
- Runners: llama.cpp (`llama-server` in router mode, started by Beluga on a free local port) or Ollama (`http://127.0.0.1:11434`). Beluga talks to both through their OpenAI-compatible `/v1` API.
- Built-in models (listed whatever the runner): Kokoro (voice) runs in Beluga's own `llama-server`; Whisper and Parakeet (listening) run in whisper.cpp's `whisper-cli` and `parakeet-cli`, bundled inside Beluga.app (`Contents/Helpers/whisper`, about 11 MB). llama.cpp cannot run Whisper or Parakeet, which is why whisper.cpp is used for those.

## Feature map

[`docs/feature-map.md`](docs/feature-map.md) lists every intended feature and its status. **Keep it true:** when you add, change or drop a feature, or confirm one works on a Mac, update the feature map in the same commit.

## Purpose and requirements

Beluga is a private voice assistant. You talk to it and it answers out loud. All AI runs locally (llama.cpp or Ollama). No data goes to the cloud. The goal is a natural pace of conversation, not "talk, stop, wait".

Core requirements:

- Menu bar app only (no Dock icon). The icon shows the state: grey = ready, orange = needs setup, green = listening, other icons while it works.
- Menu, exactly: Start listening / Stop listening, Models…, Settings…, History…, Quit. Models…, Settings… and History… open one **Beluga window** on that tab; its tabs are Settings, Models, History and Learn (`BelugaWindows.show(_:for:)`, `BelugaMainView`). No model picking, no status lines. Start listening with incomplete setup opens the Models window.
- **Models window**: Runner (llama.cpp or Ollama, with Install), then one model for each role: Listening, Brain, Voice. Each list shows a short catalog of good models (always listed, with a Download button when missing) plus every other suitable installed model. Downloaded models say "(local, downloaded)" and have a Delete button (with a confirmation). Every option that works offline says "(local)". No "(recommended)" labels: the default selection is enough.
- **Learn tab**: every feature with an example line and "Demo it!", and "Demo all" at the top (Stop while playing; the hotkey also stops it). Beluga announces each demo in its own voice, a second voice of the other gender (Kokoro Michael or Heart, else a Mac voice) says the user's line out loud, Beluga transcribes that audio with its real listening model (Parakeet or Whisper) and answers live with the user's settings, tools and voice. Demo turns stay out of History; timers a demo sets are removed after it, and the user's clipboard is put back when the demos end; the wake word listener pauses while a demo plays. A "Try it here" text box (`Playground`) sits above the demos: when it has focus, Beluga's own window counts as the front app (`FrontApp.belugaIsTarget`) and the tools edit the box directly (`PlaygroundKeyboard`, `PlaygroundContextReader`), because Beluga cannot drive its own window through Accessibility. The edit, type and "a bit more" demos put text in it first (`DemoItem.playgroundText`, `selectAll`).
- **History tab**: the last 500 turns, newest first: time, what Beluga heard, its answer or the error, each with Copy, and Clear all (with a confirmation). Each turn has a live log of its steps (`HistoryStep`, from `ConversationEngine.trace`/`onTrace`: pauses with the words so far, the Brain's pause checks (wait with its emoji, or answer), dictation, how the turn ended, what was heard and how fast, code's note to the Brain, the Brain's tool lines (used or ignored), lookups, "this", what was done, time to first words); steps before the words are final show under "Now" (`pendingSteps`) and move to the turn when it is saved; recent turns show them open. Demo turns log nothing. Long text and files a turn used show as chips (`HistoryAttachment`: a file shows in Finder; a text, saved in `Beluga/history-texts/`, opens or copies). Kept on the Mac only.
- **Settings tab**: listening mode, hotkey, "Respond automatically", "Respond after pauses", "Remember conversation" (2 min by default, up to 1 hour); Wake word: "Listen for wake word" (off by default), "Wake word" (Beluga), "Keep listening" (on by default, "If off, Beluga stops after every answer."); system instructions.
- **Wake word**: saying it starts listening, like the hotkey. It only starts: turns of a wake word conversation always end by themselves.
- Global hotkey, ⇧⌘V by default and editable in Settings. Two listening modes on the same hotkey: **Toggle** (press to start, press again to send) and **Push to talk** (hold, release to send). Sending skips the pause checks and goes straight to the Brain.
- **Respond automatically** (`detectEndOfTurn`): on each short pause (0.4 s) the Brain gets the words so far and `<pause>`, and either waits ("… 👀": the emoji shows as a reaction) or answers, which ends the turn. Off: no pause checks. There is no emotion model (Dave, 2026-12-14: the Brain alone decided in 232 ms and got 9 of 10 right; Gemma 3 1B took 325 ms and got 4 of 10).
- **Respond after pauses**: Off (default), 4, 8 or 12 sec. While on, the Brain is asked again every 2 s of silence with one more `<pause>` (Dave, 2026-12-14); after that many seconds the turn ends anyway.
- The hotkey ends listening on key down (Toggle) or key up (Push to talk) and goes straight to the Brain. With "Keep listening" on, Toggle and wake word conversations listen again after each answer; Push to talk, "Keep listening" off and Stop listening stop after the answer.
- The app must start and work without a runner. Runner errors must never crash or block it. If Beluga cannot talk yet, Start listening and the hotkey open the Models window.
- Every model has a default system instruction that the user can edit in Settings. The Brain answers in one or two short sentences, spoken sentence by sentence.
- Use llama.cpp or Ollama for all models. Do not write our own inference code.

### Beluga is not human

Beluga must not pretend to be human. Its emoji reactions give feedback and mood, like the drones in Iain M. Banks' Culture novels, which show their mood with coloured auras.

- Tone: an online, Gen Z group-chat sense of humour (💀 😭 😂 🔥 💯 👀 🫠).
- Prefer a non-face emoji when a good one exists (❤️ 🙏 👍 👂 💭 ✨ 💡). Use a face when it is the natural online reaction, for example 😂 😭 🫠.
- Thinking is always 💭, never 🤔.
- Any emoji is allowed (🐶 🚀). The Brain's tool block gives a short recommended set for reactions. Code checks only that the result is one emoji.
- Prompts must not tell the LLM to act human or to claim feelings. Beluga speaks as Beluga.

### UI wording

Short, friendly, sentence case. Spell names correctly: llama.cpp, Ollama, Phonon, Whisper, Gemma. Put "(local)" after every option that works offline.

### Code follows, prompts decide

Dave, 2026-12-14: code never alters what goes into a model or what comes out. It reads the words, gives the model facts as a short hint, and follows the model's reply.

- No code rules over a model's decision (turn ends, tools), no guessing a missing tool line, no swapping or trimming replies, no echo filters.
- Fix wrong behaviour in the prompt, briefly. Keep prompts short and tight: local models read slowly and every token is a token less for history.
- Check only what could do harm the user can't undo: keys (`KeyChord.allowed`, at most 3, 1 in a terminal), the front app and secure input before typing, concealed clipboard items. Beluga only reads, types and edits the focused text box, so other tools need no checks.

## Current state

2026-12-14 (overnight, on Dave's Mac, Gemma 4 E4B on llama.cpp): the package builds and all 209 unit tests pass. Real text turns ran through the whole app with `--turns-test` and the Learn demos with `--demo-test` (heard with Parakeet from the demo voice):

- "Demo all" end to end: 12 of 14 demos right. Edit and "a bit more" need the "Try it here" box focused, which a locked screen prevents: check them by hand.
- Tool regression, two passes of 23 cases (copy, note, copy back, stop, timers, cancel, time left, go, history, clipboard cards, clipboard changes, locked-screen guard): 19, then 22 after the prompt fixes. The miss was "search the web…" choosing Chrome, which cannot come to the front while locked.
- Typing, keys, "this" in TextEdit and Safari, and app targets were not run after the screen locked (Beluga now refuses to type while locked). French typing was 9 of 9 before that, and page reading in Chrome worked.
- Median time to first words: 0.3 to 0.4 s for answers, 1 to 2.5 s with a lookup.

A real spoken conversation through the microphone still needs a person. The Models window, Settings and the notch were checked with `--snapshot` earlier. See `docs/feature-map.md` for the status of each feature, and the hand-test playbook Dave keeps outside the repo.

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
  Sources/App/BelugaApp.swift  @main app, MenuBarExtra, menu UI, AppDelegate (model, hotkey, first run)
  Sources/App/GlobalHotKey.swift  Carbon RegisterEventHotKey: press and release, no Accessibility permission
  Sources/App/NotchOverlay.swift  Notch panel: NotchOverlayController, NotchPanel, NotchView
  Sources/App/TimerOverlay.swift  Timer panel beside the notch: TimerOverlayController (sound, click), TimerView
  Sources/App/Snapshot.swift   --snapshot: renders the windows and notch states to PNG, then quits
  Sources/Library/
    VoiceAssistantModel.swift  ObservableObject for the UI; PipelineStatus; settings; hotkey actions; overlay state
    ConversationEngine.swift   ListeningMode, ConversationConfig, the conversation (turns, pause checks, Brain, barge-in)
    ConversationSupport.swift  PauseDetector, SentenceSplitter, OverlayState, PauseWords (emoji check) (pure, tested)
    WakeWord.swift             WakeWord (matching, model choice; pure, tested), WakeWordListener
    LiveAudio.swift            LiveTranscriber (mic, live Speech, turn WAV), SentenceSpeaker, ModelSentenceSpeaker
    SystemPrompts.swift        Default system instructions; overlay emojis
    VoiceEngineError.swift     Permission and microphone errors
    HotKeyShortcut.swift       Hotkey key code and modifiers, validity, display string (⇧⌘V)
    OllamaClient.swift         Ollama's own API: /api/tags, /api/show (capabilities, voices), /api/pull
    VoiceAssistantView.swift   SettingsView, ModelsView, BelugaMainView (tabs), BelugaWindows (opens and reuses the windows)
    LearnView.swift            Learn tab: demo rows with "Demo it!", "Demo all"/Stop, caption bar, "Try it here" box
    Playground.swift           Playground (the "Try it here" box), PlaygroundKeyboard and PlaygroundContextReader (tools act on it when it has focus)
    Demo.swift                 DemoItem, DemoScript (the demos), DemoPlayer (announce, demo voice, live turn)
    History.swift              HistoryEntry, HistoryStore (last 500 turns in Beluga/history.json)
    HistoryView.swift          History window: turns with Copy buttons, Clear all
    Tools/
      CommandMatcher.swift     Phrase rules: dictation start/end, copy back, stop, keys; tool words (pure, tested)
      CommandStripper.swift    Removes command words from the user's text; note body; tidy (pure, tested)
      KeyChord.swift           Allowed key chords and spoken key commands (pure, tested)
      BrainStream.swift        ToolCall (JSON tool line) and BrainStreamParser (tool line, spoken lines, --- text)
      ToolRunner.swift         TurnPlan (what code does at the end of a turn), ToolRunner (copy, checks, notes)
      SystemActions.swift      Clipboard, FrontApp, SystemKeyboard (CGEvent keys, Accessibility insert, keystroke fallback)
      ThisContext.swift        ThisContext ("this": selection, box, Finder, terminal, browser tab; pure parts tested), SystemContextReader
      AppTargets.swift         AppTargets (spoken app names, checks; pure, tested), AppLauncher (find, open, bring to front)
      ActionLog.swift          ActionLog: what Beluga copied or typed in the last 10 min, follow-up words, hint (pure, tested)
      Lookups.swift            HistorySearch (find past turns), BlobStore (long text as cards, slices) (pure, tested)
      Timers.swift             TimeParser (spoken times), TimerCommands (set, cancel, list, dismiss; labels) (pure, tested)
      TimerStore.swift         TimerItem, TimerStore (timers.json, ticking, ringing)
    Runners/
      OpenAICompatibleClient.swift  /v1 chat (plain, streamed, JSON schema), transcriptions, speech; RunnerError
      ModelRunner.swift        RunnerKind, RunnerModel, ModelCapability, ModelRunner protocol, ModelClassifier
      LlamaCppRunner.swift     Finds and starts llama-server, lists and downloads GGUF models; LlamaCppInstaller; FileDownloader
      OllamaRunner.swift       Finds or opens Ollama, lists models with capabilities and voices, pulls models
      ModelCatalog.swift       ModelRole, the catalog of models per role and runner, picker choices
      ModelSetup.swift         Models window state: runner, selections, voices, speed, downloads, readiness, makeStack()
      BuiltInModels.swift      Kokoro, Whisper, Parakeet; voice lists; speed; whisper.cpp runner; built-in downloads
  Tests/VoiceAssistantTests/   XCTest unit tests
  scripts/make-app.sh          Builds and packages build/Beluga.app
  build.ts, package.json       Bun wrapper: clean, swift build, make-app.sh
  dependencies.ts              Every external dependency (Homebrew formula, why, version pin)
  prebuild.ts                  Runs before bun build: installs missing dependencies, never upgrades
  update.ts                    bun run update: upgrades dependencies and moves pins (--dry-run)
  .github/workflows/build.yml  CI file. Not active (see below)
```

## Commands

Run from `app/`. You need macOS with Xcode. The Speech, AVFoundation and AppKit frameworks do not exist on Linux, so you cannot build or test in a Linux container.

| Task | Command |
| --- | --- |
| Debug build | `swift build` |
| Release build | `swift build -c release` |
| Run tests | `swift test` |
| Run one test | `swift test --filter ModelCatalogTests` |
| Run the app (no bundle) | `swift run Beluga` |
| Build `.app` bundle | `./scripts/make-app.sh` (output: `app/build/Beluga.app`) |
| Bun build | `bun run build` (deletes `.build`, builds, then runs `make-app.sh`) |
| Learn demos, live | `open -n build/Beluga.app --args --test-home /tmp/bh --demo-test /tmp/demo.txt all` (or `write,edit`; quit Beluga first; the report has what was heard, the answers and the Brain's lines) |
| UI screenshots | `build/Beluga.app/Contents/MacOS/Beluga --snapshot /tmp/beluga-shots` |
| Wake word check | `open -n build/Beluga.app --args --wake-test /tmp/wake.txt` (quit Beluga first; say "Beluga, …" within 30 s) |
| Microphone check | `open -n build/Beluga.app --args --listen-test /tmp/listen.txt` (8 s with echo cancellation on, 8 s off; speak meanwhile) |
| One real turn | `open -n build/Beluga.app --args --talk-test /tmp/talk.txt` (quit Beluga first; speak within 7 s; timings in the latency log) |
| Turns from text | `open -n build/Beluga.app --args --test-home /tmp/bh --turns-test /tmp/out.txt "Remind me to call mom." "At six pm."` (real turns from text, one conversation; History and timers in `/tmp/bh`; add `--situation off` for A/B) |

Notes:

- `swift run` starts the app without a bundle. The menu bar shows the `mic.circle` SF Symbol, because `menubar.png` is not in `Bundle.main`. Microphone and speech prompts can fail without a bundle. Use `make-app.sh` and `open build/Beluga.app` to test permissions.
- `make-app.sh` tries a release build first and uses debug if that fails. It signs with `$BELUGA_SIGN_IDENTITY`, else the first "Apple Development" identity in the keychain, else ad-hoc. A stable identity keeps the microphone and speech permissions across rebuilds; ad-hoc signing changes the signature each build, so macOS asks again. Bundle ID: `ai.beluga.app`. `LSUIElement` is true (no Dock icon).
- **Dependencies go through prebuild and update.** `app/dependencies.ts` lists every external dependency (now `whisper-cpp`, pinned by `WHISPER_CPP_VERSION` in `make-app.sh`, and `llama.cpp`, not bundled). `bun run build` first runs `prebuild`, which installs each missing one with Homebrew and never upgrades, so builds stay pinned; it stops with a message if Swift (Xcode) or Homebrew is missing. `bun run update` upgrades them and moves the pins; `bun run update --dry-run` shows what it would do. A new dependency goes in `dependencies.ts`, nowhere else (make-app.sh bundles it into the app).
- `bun run test` only runs `swift build`. It does not run tests.
- `--test-home <folder>` runs a test mode on a copy of the user's settings (suite `ai.beluga.app.test`) with History and timers in that folder, so tests never touch the user's own (`Sources/App/TestHome.swift`). `--turns-test` warms the Brain first, waits 1.5 s per turn for the situation pre-warm (as if the user were speaking), and speaks the answers out loud.
- `--snapshot <folder>` writes `settings.png`, `models-llama.cpp.png`, `models-ollama.png`, `history.png`, `learn.png` and `notch-listening.png`, `notch-reaction.png`, `notch-thinking.png`, `notch-speaking.png`, `timer-small.png`, `timer-full.png`, `timer-ringing.png`, then quits. It starts the real runners to list models, switches runner for the second Models shot, then puts the user's choice back. It needs no screen-recording permission. It works on a copy of the user's settings (suite `ai.beluga.app.snapshot`, no history or timer files) and draws its windows off screen, so it never shows on the display or changes the user's runner. Use it to check UI changes yourself, and look at the PNGs before you say a UI change is done.
- A real conversation needs a person at the microphone. The first run asks for microphone and speech-recognition permission.
- Models are downloaded from the Models window. Do not download large models without asking the user.
- llama.cpp: Beluga keeps its models in `~/Library/Application Support/Beluga/models/<id>/` and its own llama.cpp install in `…/Beluga/llama.cpp/<tag>/`. Router mode also lists the shared Hugging Face cache (`~/.cache/huggingface/hub`).

## Architecture

`AppDelegate` owns one `VoiceAssistantModel`, which owns one `ModelSetup`. The menu, the windows and the notch overlay (`NotchOverlayController`) observe the model. `GlobalHotKey` calls `hotkeyPressed()` and `hotkeyReleased()`.

### Runners and models

- `ModelRunner` has two implementations. Both give an `OpenAICompatibleClient` for chat, transcription and speech.
  - `LlamaCppRunner` finds `llama-server` (Homebrew, /usr/local, PATH, then Beluga's own install). `ensureRunning()` starts it in router mode (`--models-dir`, free port) and owns the process; `shutdown()` stops it at quit (SIGTERM is turned into a normal quit). The pid goes in `Beluga/llama-server.pid`, so a server left by a crash is stopped at the next start, only if it serves Beluga's models folder and its parent is gone (a second Beluga, such as `--snapshot`, never stops the running one's server). Models come from `GET /v1/models`. llama.cpp only knows a model's abilities after loading it, so `ModelClassifier.llamaCppCapabilities` decides by name and hides models it cannot run (Parakeet fails with "unknown model architecture"). A download fetches the GGUF files (plus the `mmproj` file, which adds audio input) from Hugging Face into `models/<id>/`, then restarts the server. Delete unloads the model, removes `models/<id>/` and restarts the server; models in the shared Hugging Face cache are never deleted.
  - `OllamaRunner` uses the Ollama app's server and opens the app if it is not running. Capabilities and TTS voices come from `/api/show` (`completion` → chat, `audio` → transcription, `speech` → voice). Downloads use `/api/pull`, deletes use `DELETE /api/delete`.
  - `LlamaCppInstaller` installs llama.cpp from the newest GitHub release that has a `…-bin-macos-arm64.tar.gz` asset (the release tagged "latest" has none). Beluga does not install Ollama: Install opens ollama.com/download.
- Downloads and deletes run in `ModelSetup` (owned by the app), not the window. Closing the Models window does not stop them; reopening it shows their progress. Quitting Beluga stops a download (the `.partial` folder is left behind and the next download starts again).
- `ModelCatalog.options(for:runner:)` lists the catalog models per role, default first. Brain: Gemma 4 sizes, Gemma 3 4B and 12B, Qwen 3.5 4B and 9B, Llama 3.2 3B, Ministral 3 8B on Ollama. Each Ollama tag and Hugging Face file was checked to exist. The defaults:

| Role | Ollama | llama.cpp |
| --- | --- | --- |
| Listening | Automatic (default: Parakeet, else Whisper, else Mac speech); `gemma4:e2b` | Automatic (default, same order); `gemma-4-E2B-it` (Q4_0 + mmproj) |
| Brain | `gemma4` (default) | `gemma-4-E4B-it` (Q4_0 + mmproj, default) |
| Voice | Mac voice (default), Kokoro (built in), `phonon` (Apache 2.0) | Mac voice (default), Kokoro (built in) |

- Do not use the `phonon:40m-*` tags: they are CC BY-NC.
- Listening's default is "Automatic" (`ModelCatalog.autoID`): `autoListeningID` picks Parakeet if downloaded, else a downloaded Whisper, else Mac speech (also Mac speech without whisper.cpp); `makeStack()` resolves it. Mac speech is only the free fallback.
- Built-in models (`BuiltInModels`) are listed first in Listening and Voice, whatever the runner. Weights download on demand (`BuiltInStore`): Kokoro into `models/Kokoro-82M/` (so router mode serves it; hidden from the runner's own list), Whisper and Parakeet into `Beluga/speech/<id>/`. Kokoro needs llama.cpp 1.1.1 or newer (`LlamaCppRunner.supportsKokoro`); Beluga uses its own llama.cpp install when the system one is too old, and the Models window says so. Whisper and Parakeet need whisper.cpp. `make-app.sh` bundles it (step 4b): it copies the tools, their libraries, ggml's backends and libomp from the Homebrew install on the build Mac into `Contents/Helpers/whisper`, rewrites library paths to `@rpath` (`@loader_path`), blanks the Homebrew backend path built into `libggml` so the bundled backends are used, signs each file, and puts the licences (MIT, libomp Apache 2.0 with LLVM exception) in `Contents/Resources/Licenses`. The pinned version is `WHISPER_CPP_VERSION` in `make-app.sh` (1.9.6); the build warns when Homebrew has another. Building needs `brew install whisper-cpp` (`bun run build` installs it in `prebuild`); users need nothing. `WhisperCpp.candidatePaths` tries the bundled copy first, then Homebrew and PATH (for `swift run`); the window shows `brew install whisper-cpp` only when none is found. Folder names in `Contents/Helpers` must not contain a dot, or codesign takes them for bundles. Each turn runs the CLI on the turn WAV (any sample rate). Dave's Hugging Face cache has Parakeet GGUFs from another app: whisper.cpp cannot load them ("bad magic"), so Beluga downloads ggml-org's.
- Voice section: Provider (the Voice role choice), Voice (`ModelSetup.voiceOptions`, saved per provider as `voiceName.<choice id>`), Speed (`voice.speed`, 0.75…1.5) and Play sample. `ModelStack` carries a `ListeningEngine` (mac, runner, builtIn) and a `VoiceEngine` (mac voice, or a model with client, model, voice) plus speed.
- Runner choice: llama.cpp is the default. Until the user picks a runner (the `runner` key is unset), `pickReadyRunnerIfUnchosen()` runs at launch and picks Ollama when it already has a Brain model and llama.cpp has none (`RunnerKind.readyKind`). The automatic pick is not saved; a pick in the Models window is.
- Selections are saved per runner (`model.<runner>.<role>`). `ModelSetup.makeStack()` starts the runner and maps each selection to an installed model (`ModelStack`). The catalog id `gemma4` matches the installed `gemma4:latest`. No Brain → `RunnerError.noBrainModel`.
- Chat requests send `reasoning_effort: "none"`, so thinking models (Gemma 4, Qwen) answer at once.

### Conversation

`ConversationEngine` runs both listening modes.

1. `start()` gets the `ModelStack`, asks for microphone permission (and speech recognition only for Mac speech), warms it up in the background (`ModelStack.warmUp`: a 1-token chat to the Brain with its system prompt, and "Hi." to a model voice), picks the speaker (Mac voice or `ModelSentenceSpeaker`) and starts `LiveTranscriber`. The app also warms up at launch (`VoiceAssistantModel.warmUpModels`). A cold model takes 4 to 5 s to load; a warm Brain gives its first sentence in about 0.4 s.
2. Each turn: live partial transcripts (Apple Speech). If a Listening model is selected, the turn is also saved as a WAV file.
3. With a listening model (Parakeet, Whisper) Apple Speech is not used at all (`LiveTranscriber.usesSpeechRecognizer` false, no Speech permission): the turn audio is kept in memory and on each `shortPause` `transcribeOnPause()` writes the audio so far (`turnAudioSoFar()`) and transcribes it, then runs the pause check; if nothing is said after that, the end of turn reuses that text. With Mac speech, a live transcript that changes during a pause checks again.
   `PauseDetector` turns audio levels into `speechStarted`, `shortPause` (0.4 s) and `longSilence` (`PauseTimings.longSilence`, nil when "Respond after pauses" is Off). With "Respond automatically" (`ConversationConfig.detectEndOfTurn`), `shortPause` → `checkPause()`: the Brain streams a reply to the words so far plus `<pause>` (an `AnswerDraft` that keeps its pieces). `AnswerDraft.start` reads how it starts: "…" and an emoji is a wait (the emoji shows, the stream stops; with "Respond after pauses" on, `scheduleNextCheck` asks again every 2 s with one more `<pause>`); anything else is the answer, which ends the turn and is used as it streams if the words did not change. Code never overrides the Brain's decision. `longSilence` ends the turn. 10 s with no speech stops (also for follow-up and wake word turns, and turns of room noise with no words count as no speech: `lastWordsAt`). With neither (`endsTurnsAutomatically` false), no pause handling at all. A wake word conversation always ends turns by itself: `ConversationConfig.effectiveTimings` adds a 2 s silence (4 s beside the pause checks) when "Respond after pauses" is Off.
4. `finishTurn()` (toggle press, push-to-talk release, Stop listening) ends the turn at once and marks it as ended by the user. A release before the microphone is ready is remembered and ends the first turn.
5. End of turn: the WAV goes to the Listening model; if that fails, the live transcript is used. The transcript and the earlier exchanges (`ConversationMemory`, trimmed by estimated tokens, bytes ÷ 3.5: past `limit` it drops the oldest down to `trimTo` at once, so the cached start of the history changes only once in a while, then `prewarmHistory()` sends the trimmed history with 1 token in the background so the next turn is cached again; the sizes come from `PromptSpeed`, this Mac's milliseconds per uncached token, learned from llama.cpp's `timings` in the launch warm-up and each pre-warm (default 1 ms: trim at 4,000 tokens to 2,000, so a pre-warm takes about 2 s; a slower Mac trims sooner; measured 2026-12-14: cached history answers in under 100 ms up to 4,000 tokens); kept after listening stops for "Remember conversation" (`memoryMinutes`, 2 min by default, `ConversationMemory.memoryChoices` up to 60), so a new start within that time carries on; in memory only, so Quit forgets them) go to the Brain via `streamChat`; `SentenceSplitter` sends each sentence to the speaker (emoji in a line are shown on the notch as a reaction, not read out, and a line left with only "…" is not spoken: `PauseWords.splitEmoji`, `isSilent`, Dave 2026-12-14); the first piece may end at a comma, semicolon, colon or dash once it has 4 words, so speech starts sooner. `ModelSentenceSpeaker` asks for each sentence's audio as soon as it is queued and plays them in order; a failed sentence is spoken with the Mac voice.
6. After the answer, Beluga listens again when `continuesAfterAnswer`, or always when the spoken answer ends with a question (`ConversationEngine.asksUser`: a final "?", emoji after it ignored, "When? ⏰"; the Brain's prompt allows one short question only when it needs something): that answer turn (`ConversationConfig.answeringQuestion`) listens hands-free and ends by itself like a wake word turn, also after push to talk or with "Keep listening" off, and stops after 10 s with no speech. Otherwise: "Keep listening" on, and Toggle or a wake word start. Push to talk, "Keep listening" off and Stop listening (`finishTurn(stopAfterAnswer: true)`) stop. Talking over Beluga would interrupt only that hands-free conversation, but it is off while echo cancellation is off (`LiveTranscriber.voiceProcessing`, now always off: on a Mac, voice processing gives 9-channel input that Speech cannot read). With it on and Parakeet or Whisper listening, loudness alone never cuts in (Dave, 2026-12-14: no false cuts): a burst heard while Beluga thinks or speaks is recorded, transcribed after 0.5 s of quiet, and `BargeIn.decide` cuts in only for the wake word as a call or a dictation start ("copy this…"; Beluga listens, the burst kept as pre-roll), or a stop word alone ("stop", "enough", "be quiet") in a burst of 2 s or less (Beluga stops speaking and listens); a word Beluga says in this answer (`spokenThisAnswer`) never counts; a user-ended turn with no words says "I didn't catch that."; the hotkey interrupts in every mode, and Stop listening while thinking or speaking stops everything.
7. **Wake word** (`WakeWordListener`, `VoiceAssistantModel.updateWakeListening`): while "Listen for wake word" is on and no conversation runs, its own `AVAudioEngine` watches levels (a `PauseDetector` with a threshold that follows the room's noise floor). Each burst of speech (with 0.5 s pre-roll) is transcribed by Parakeet or Whisper (`WakeWord.model`: the Listening choice if it is one, else the Automatic pick): its first 2 s on the first short pause or after 1.6 s, then, if longer, the whole burst at its end (a rolling buffer of the last 10 s, in memory only). `WakeWord.matchesAnywhere` finds the word anywhere as a call ("OK so, Beluga, …"), not a description ("a beluga whale", "belugas are"; `describers`, `notCalls`). On a match the conversation starts with `start(wakeAudio:)`: the transcriber's microphone starts first, then `takeAudio()` stops the listener and the burst becomes the start of the first turn (`beginTurnRecording(preRoll:)`), so no words are lost. The hotkey stops the listener before it starts a conversation; it restarts when the conversation ends. Only the microphone permission is asked, when the setting is turned on. With no Parakeet or Whisper downloaded, Settings says so. `--wake-test <file>` listens without changing the setting, lets one conversation run, and quits.
8. Each turn logs its timings to `os.Logger` (subsystem `ai.beluga.app`, category `latency`): `log stream --predicate 'subsystem == "ai.beluga.app" AND category == "latency"'`.
9. Callbacks (`onPhaseChange`, `onEmoji`, `onError`) update `pipelineStatus`, `currentStatusEmoji` and `overlay` on the model.
10. **Tools** (`Sources/Library/Tools/`). Only code acts, and it does what the Brain's tool line says (see "Code follows, prompts decide"). `ToolRunner.validate` checks only keys.
    - On each pause `handleCommands()` runs `CommandMatcher` (under 1 ms) before the pause check. A dictation start ("copy this…", "take a note…", "clean this up and copy it…", "write this…", "type this…" in the first words, after only the wake word, fillers and polite words) sets `dictation`: the notch shows ✍️, the pause checks stop, and the turn ends on an end phrase ("done", "that's it"), the hotkey, Stop listening or `setNoteSilence` (2 s if `noteLooksFinished`, else 4 s, set on `detector.timings`, independent of the settings). "…copy all of that", "stop listening" and "press enter" end the turn at once; "off" and "turn off" stop only as the whole turn (`CommandMatcher.aloneStops`), checked at the end of the turn, not on a pause, so "turn off… the lights" is not cut short. Other wordings go to the Brain, which decides with its `stop` tool.
    - At the end of the turn `TurnPlan.decide` reads the words: a note, a copy back (this turn without the command words, or the last answer from `lastAnswerProvider`), stop, keys, a timer command, recall, or a Brain answer. **Only the Brain decides to act** (Dave, 2026-12-14: code fast paths guess wrong). `respond` turns code's reading into a hint after the words (`ToolPrompts.hint`, `noteHint` and `clipHint` (the whole reply as the example), `copyBackHint`, `keysHint`, `timerHint`, `copyHint` (the words say "copy": a written text goes on the clipboard, not typed; "write a birthday message for Grandma and copy it" went from 1 to 3 of 3): the note text, the time code read as `in` seconds, the timer list), and the Brain writes the tool line, its reply (one word or none), and after `---` the text (a note with clear mishearings fixed, or cleaned up for `.cleanUp`). Code copies or types exactly that text. With no tool line, nothing is done. A note is copied (`.copy`, `.cleanUp`), typed (`.write`), typed when the focused element takes text and copied otherwise (`.note`, from "take a note"; `KeyboardActions.focusTakesText`), or typed then sent with return (`.send`, from "send this…", or `CommandMatcher.sendPhrase`: "…, send it" as its own clause; the hint asks for `"x":"send"`, and code presses return only for that, never in a terminal). A note that opens with an instruction (`noteIsInstruction`: "in all caps", "as a list"…) goes to the Brain with no hint. `.stop` and `.dismissTimers` are hints too: the Brain uses `stop` (and says "Bye."), or `timer` with `"x":"dismiss"`. Only the hotkey acts with no model. Recall only adds search hits (read only).
    - **JSON reply** (Dave, 2026-12-14): the Brain always replies with one JSON object, `{"say":"…"}`, `{"do":{tool},"say":"…"}` or `{"wait":"👀"}`. On llama.cpp, `ToolPrompts.grammar` (GBNF, sent as `grammar` by `streamChat`) makes broken syntax impossible; Ollama gets no grammar and relies on the prompt. `BrainStreamParser` sees the first key and reads it with `ReplyJSON`: the tool as soon as its object closes, "say" streamed and decoded into the `SentenceSplitter`, "wait" as a reaction emoji; `AnswerDraft.start` reads `{"wait"` as a wait and `{"do"`/`{"say"` as an answer. Lookup and step results go back as `{"do":…,"say":""}`. Pause checks use that grammar; the end of a turn uses `ToolPrompts.answerGrammar`, the same with no "wait", because the user has finished (2026-12-14: "At six pm" got `{"wait":"👀"}` 2 of 3 times and the turn ended silent). A reply with nothing in it (a wait on Ollama, or empty) is asked once more, saying the user has finished. The older line format below is still read. Every Brain reply is logged word for word in History ("🧾 Brain wrote: …") so failures can be studied after days of use.
    - **Situation line** (Dave, 2026-12-14): `(Now Mon 04:57; front app Chrome ("GitHub"); text is selected; clipboard has text (12 words); timers: …)` goes before the user's words (`situationPrefix`). `takeSituation` reads it once per turn, in `beginTurn` (again on the first words if the turn waited over 20 s), never per pause, and pre-warms history plus the line in the background, so it is cached before the words arrive. Accessibility window title and selection only, never AppleScript; the clipboard as a word count only, never its text. Not kept in history. A/B on this Mac (2026-12-14, `--turns-test`, Gemma 4 E4B, 30 live turns each): on, 19 of 20 turns that need context (timers left, time and day, front app, page, site, selection, clipboard size, document name) and 9 of 10 that don't, median first words 0.34 s; off, 8 of 20 and 10 of 10, 0.36 s. So it stays on. `situation.enabled` false in the defaults turns it off for A/B tests (`ConversationConfig.situation`; `--situation off` with `--test-home`). Demo and test turns get it too (`runScripted` takes it first, so its pre-warm runs while the demo line is transcribed).
    - The Brain's system prompt is always the user's instruction plus the fixed `ToolPrompts.block` (`SystemPrompts.brain`), so it is identical on every turn and stays in llama.cpp's prompt cache (measured 2026-12-14 on Dave's Mac: a cached 900-token system prompt answers in about 40 ms, an uncached one costs about 1 ms per token; 4 slots per model, so change and clean-up calls do not evict the chat). Anything that changes goes at the end: history, then the new words. Drafts are skipped only for turns that code runs itself. `BrainStreamParser` reads the reply: a normal answer is spoken as before; a first line starting with `{` is a tool line (`{"t":"copy|type|keys|stop|emoji|timer|app|go|say|history|read","s":"turn|last|clip|none","c":"…","x":"…","k":[…],"e":"…"}`), then spoken lines (all spoken as written), then optionally `---` and text that is never spoken. The prompt asks for the text in the line itself (`"w"`, Dave 2026-12-14: Gemma put text after `---` wrongly or left it out); `"w"` wins over `---` text. A JSON line is never spoken, wherever it is: words after it on the same line are the reply, and a later JSON line is read as a tool line. When a reply is only a tool line that cannot be read, `respond` asks the Brain once more, saying so (Dave, 2026-12-14: it had read `{"t":"find","q":"Tokyo"}` out loud). The prompt has no emoji tool or `e` field any more (code still reads `e` if sent): the Brain replies with just an emoji for small things (✍️ after typing, 🌍 after going somewhere, 👍), and emoji in any reply are shown on the notch, not spoken (Dave, 2026-12-14). Other tools run after the stream (`runBrainTool`). On copy and type, `"c"` is a change to the text ("in French", "in all caps"; `ToolCall.edit`) and `"x"` how to type: `send`, `replace`, `again` (Dave's "type what I copied in French", 2026-12-14: with one key for both, Gemma wrote `"x":"replace"` and typed the English, 0 of 3; with `"c"`, 9 of 9). An older reply's change in `"x"` is still read. When the words mention the clipboard, `clipHint` says how long it is and, if the words say type/write/paste or copy, names that tool (`clipVerb`: "type my clipboard in all caps" went from 3 to 7 of 8).
    - Safety: clipboard text and changes go to a separate call with no tools (`ConversationEngine.change`), whose output is never parsed as a tool. Concealed or transient clipboard items are refused; reads stop at 20,000 characters. Typing and keys need Accessibility (asked on first use), the same front app as at the turn start (`FrontApp`), no secure input, and an unlocked screen (`FrontApp.screenIsLocked`, or the lock screen in front: secure input is not on there until its password box shows). Keys come only from `KeyChord.allowed`, must be named in the user's words (`KeyChord.isNamed`, checked in `ToolRunner.validate`; "send" names return), at most 3 a turn and 1 in a terminal. Typing uses the Accessibility selected-text attribute (Chrome and Electron apps first get `AXEnhancedUserInterface`/`AXManualAccessibility`, which turn their Accessibility on), else types the text as Unicode key events; it never pastes, so the clipboard is not touched (Dave, 2026-12-14).
10b. **Lookups** (`Tools/Lookups.swift`). "What was I saying about X?" (`CommandMatcher.recallQuery`) is `.recall`: code searches History (`HistorySearch`: word overlap, top 3 hits with one turn either side, a few hundred tokens) and the Brain answers from the hits. Otherwise the Brain can write a lookup line, `{"t":"history","q":…}` (past conversations only; a web search is `go` with `q`) or `{"t":"read","b":1,"q":…|"p":"start|end","n":…}`; `respond` runs it (`lookup`), adds the tool line and the results to the end of the same messages (so the cached prefix holds) and streams again, at most `maxLookups` (3) times, showing 🧠 (`OverlayEmoji.lookup`). Long text (over `BlobStore.threshold`, about 1,000 tokens) is a numbered blob; the Brain gets only a card (`#1 clipboard, about 9,000 words, starts "…"`) and reads slices (lines around search words, the start or the end, at most about 1,000 tokens). A long clipboard (when the user mentions it: "clipboard", "copied", "pasted") and long "this" text become cards (the hint shows the read line to use, `ToolPrompts.cardHint`: with the card alone the Brain said "I don't see shipping times" without reading; 4 of 4 read after); a short clipboard gets the hint `ToolPrompts.clipHint` instead, so the Brain uses `"s":"clip"`, and History gets a chip (`onAttachment`). "Read me all of it": the Brain writes `{"t":"say","b":1}` and code sends the card's words straight to the voice.
10b2. **Steps** (Dave, 2026-12-14: "copy the text, make it capitals, paste it again"). A tool line with `"more":true` is one step of several: `respond` runs it at once (`runBrainTool`), adds the line and its result to the end of the messages, and streams again for the next line, at most `maxSteps` (4). A failed step stops the chain and shows the error window. `{"t":"read","s":"clip"}` is a lookup that returns the clipboard (concealed items refused, first 4,000 characters). The step notes go into History.
10c. **"This"** (`Tools/ThisContext.swift`). When the words point at something (`ThisContext.mentioned`: "this", "these", "the selection", "page", "article", "website", "webpage", or "that" last or before a noun), `findThis` reads, in order: the selection (Accessibility `kAXSelectedText`), Finder's selected files (AppleScript; paths, plain text or PDF text, up to 3), a terminal's last 40 lines (Terminal, iTerm2), the front browser tab's title and URL (Safari, Chromium browsers, by AppleScript) followed by the page's words, the focused text box (`AXValue`), the front window's words (Mail, Notes, Slack, VS Code…; kind `.window`), else Beluga's last answer. Page and window words are read with Accessibility (`SystemContextReader.windowText`, no browser setting): Chromium and Electron apps get their Accessibility switched on first, then the first `AXWebArea` under the focused window (or the whole window) is walked depth first (`WindowText.collect`: static text, headings, text areas; a new line after each block; at most 200,000 characters, 20,000 elements, 300 ms). The Brain can also ask for it with the lookup `{"t":"read","s":"this"}` (long text comes back as a card plus its start). Long text becomes a card. The Brain gets it as a hint; for a selection or box and edit words (`ThisContext.editWords`: "make this nicer", "fix this") it types over it with `{"t":"type","s":"this","x":"<change>"}` (code takes "this" and changes it in the no-tools call, like `"s":"clip"`; nothing found says "Nothing is selected.") or with its own text, `{"t":"type","s":"none","x":"replace","w":…}` (a box is selected whole first: Accessibility range, else ⌘A). AppleScript needs `NSAppleEventsUsageDescription` (in `make-app.sh`); macOS asks for Automation on first use per app.
10d. **App targets** (`Tools/AppTargets.swift`). "Open this in VS Code", "write this in Claude Code", "send … to Slack": the Brain writes `{"t":"app","a":"VS Code","x":"open|write|send"}` (with `---` and text for write and send). `AppTargets.isNamed` (aliases such as "vscode") is only used to read the words. `runAppTool` finds the app (`AppLauncher.url`: aliases by bundle ID, else the Applications folders), opens it and waits until it is in front. Open: Finder files from "this" (`ThisContext.paths`), else the text saved to `Beluga/opened/…txt`. Write/send: types into the focused box (return for send, never in a terminal), else copies and says so. "Claude Code" means the Claude app.
10d2. **Go** ("open Chrome", "go to google.com", "search for flights to Cyprus", "open a new tab"): the Brain writes `{"t":"go","a":…|"u":…|"q":…|"x":"tab"}`. `runGoTool` switches to or opens the app, opens links and Google searches in the default browser (`AppLauncher.defaultBrowser`; a link does not wait for the browser to come to the front, which it can't while the screen is locked), or brings the browser to the front and presses ⌘T.
10e. **"A bit more"** (`Tools/ActionLog.swift`). The engine logs every copy (with the clipboard `changeCount`) and every typing (with the app) for 10 minutes (`actions`). When the words follow up (`ActionLog.isFollowUp`: "a bit more…", "make it shorter", "add…", "change that") and "this" found nothing, the last action goes to the Brain as a hint showing the whole reply (a copy only while the clipboard still holds it). "This" never falls back to a last answer that was only an emoji ("✍️"). The Brain rewrites the full text: a copy replaces the clipboard; typing (`"x":"again"`) first selects the text Beluga just typed (`selectBeforeCursor`, same app only), so the new text replaces it.
11. **Timers** (`TimerStore`, owned by `VoiceAssistantModel`, given to the engine as `timers`). `TurnPlan.decide` checks `TimerCommands.parse` when no other command matched: a time code can read (`TimeParser`: "in 5 minutes", "for an hour and a half", "at 3", "half past four", "7 am tomorrow"; "at 3" means the next 3 o'clock) goes to the Brain as a hint (the time and a label from the leftover words; for a clock time that is the next one, the whole tool line, `ToolPrompts.clockTool`: `{"t":"timer","at":"18:00","l":"call mom"}`, 12 of 12 against 2 of 6 with the bare time; a duration gets only `("in":300)`, because the whole line made Gemma skip "do", 2026-12-14), and the Brain sets it with its `timer` tool (`in` seconds or `at` "HH:MM", `l` label; the kind comes from the words, `TimerCommands.kind(of:)`); "cancel…" and "how long is left" give the Brain the store's list, and it cancels with `"x":"cancel"` and the label or "all". Times code cannot read go to the Brain with no hint. While a timer rings, a short "stop"/"OK thanks" turn is `.dismissTimers` (a hint; the Brain dismisses), and the hotkey only stops the ringing. `TimerOverlayController` shows every timer beside the notch: small, all times on one line (up to 3, then "+N"); in full for 4 s after one is added or clicked, and while one rings, one line per timer, ringing first (`TimerOverlayState.lines`), plays the Glass sound every 1.5 s for 60 s, and dismisses after 5 minutes. Timers that rang while Beluga was quit still ring at launch if under 10 minutes late. A timer set by the Brain keeps the conversation that set it (`TimerRequest.context`: the turn and up to two before, `timerContext`); when it rings, `TimerStore.onRing` (wired by the app with `announceTimersWhenTheyRing`) calls `announceTimer`, which asks the Brain for one line (`ringQuestion`) and says it, only while no conversation runs.
12. **Demo turns** (`runScripted(_:audio:)`, `say(_:)`): no microphone; with Parakeet or Whisper the demo voice's WAV is transcribed for real, else the text is used; then the normal turn plan, tools, Brain and voice. `isScripted` keeps them out of History (`onScriptedAnswer` instead of `onAnswer`) and stops after the answer. An answer to Beluga's own question ("At six pm" after "When?") is not read as a new timer (it has no label); a time in it is `.answerTime`: the Brain gets only the time (`{"t":"timer","at":"18:00"}` with a label for what it is for) and takes the label from the turn before (8 of 8; with no hint it set 6 or 15 minutes). `runScripted(_:audio:live:)` with `live` is a real turn from text (History, steps, tool errors): the `--turns-test` mode.
13. History: `onHeard` fires with the final words before the Brain answers (`HistoryStore.addTurn`), `onAnswer` with the full answer once it has streamed (`setAnswer`), and `conversationFailed` adds the error (`setError`). A barge-in keeps the words but not the cut-off answer.

Main thread rule: `ConversationEngine`, `LiveTranscriber`, the speakers and `ModelSetup` are used from the main queue. Audio and Speech callbacks hop to main. Async work hops back with `MainActor.run`. A `generation` counter drops results from cancelled turns.

`PipelineStatus` values: `idle`, `recording`, `thinking`, `speaking`, `error`.

### Settings

- All settings persist in `UserDefaults` (keys in `VoiceAssistantModel.Key` and `ModelSetup.Key`).
- "Respond automatically" is stored as the user set it (`detectEndOfTurn`). "Respond after pauses" is `respondAfterPauses` in seconds (0 = Off). `isDetectionActive` is the same as `detectEndOfTurn` (it needs only the Brain).
- System instructions: one editable box per model, defaults in `SystemPrompts`. "Reset to default" restores them. Only an edited instruction is saved, so a new default reaches everyone who never edited it; a saved copy of a past default (`SystemPrompts.pastMains`) counts as not set. When you change a default, add the old text to the past list.
- The hotkey is editable: `HotKeyRecorder` in Settings (click, press a combination with ⌘, ⌥ or ⌃; Esc cancels; Reset puts back ⇧⌘V). `VoiceAssistantModel.setHotkey` checks it and calls `hotkeyRegistrar`, which the app wires to `GlobalHotKey.change(to:)`; when `RegisterEventHotKey` fails the old shortcut stays and Settings shows "… is already in use". Saved as `hotkey.keyCode` and `hotkey.modifiers` (Carbon values). `HotKeyShortcut.displayString` uses the standard order ⌃⌥⇧⌘.
- An empty copy or type says why by source: "The clipboard is empty.", "Nothing is selected.", "I didn't hear any words to copy.", or "The Brain sent no text to type."
- A tool that could not act (no Accessibility, the front app changed, a password field, an app not found) calls `onToolFailed`: the same error window and ⚠️, and the conversation goes on. Never only a spoken line.
- Errors: `ConversationEngine.fail` → `VoiceAssistantModel.conversationFailed` → `errorPresenter` (the app wires it to `BelugaWindows.showError`): a window with the plain error, what Beluga heard (`ConversationEngine.heardText`) and "Copy input to clipboard". `--snapshot` writes `error.png`.
- `BelugaWindows` makes each window once and reuses it, because a sheet does not show reliably from a `MenuBarExtra`. Both windows are one grouped `Form`. Do not wrap them in `NavigationView`: on macOS that makes a thin sidebar column.

## Tests

- Framework: XCTest. Target: `VoiceAssistantTests`. Import with `@testable import VoiceAssistantLibrary`.
- Files:
  - `VoiceAssistantTests.swift`: model defaults, readiness, the detection rule, settings persistence, the "Keep listening" rule, wake word turn timings and settings.
  - `WakeWordTests.swift`: wake word matching (near misses from the 2026-12-13 test), custom words, tolerance, model choice, turn rules skipping the name.
  - `RunnerTests.swift`: `/v1` request bodies and reply parsing, Ollama tags/show/pull parsing, capability rules, llama.cpp model list, PATH search, release asset picking, default runner.
  - `ModelCatalogTests.swift`: catalog models always listed, labels, delete, choices per role, matching, Hugging Face URLs, `ModelSetup` selections and persistence per runner, `makeStack()`.
  - `ConversationTests.swift`: emoji check, pause-check start (`AnswerDraft.start`), `PauseDetector`, `SentenceSplitter`, prompts.
  - `HistoryTests.swift`: add, answer, error, limit, clear, save and load.
  - `TimerTests.swift`: time parsing with a fixed clock, set/cancel/list/dismiss, labels, the store, the Brain's timer tool.
  - `ToolTests.swift`: phrase rules, key chords, command stripping, tool line parsing, the Brain stream parser, validation, turn plans, clean-up replace (with `FakeClipboard` and `FakeKeyboard`).
  - `DemoTests.swift`: demo items, the plans their lines run, answers to Beluga's question going to the Brain, the other-gender demo voice, timer removal.
  - `LookupTests.swift`: recall phrases, history search with neighbours, find/read tool lines, blobs and slices.
  - `HotKeyTests.swift`: hotkey display string, modifier encoding, validity, persistence, "already in use".
  - `BuiltInModelTests.swift`: built-ins always listed, labels, Kokoro and Mac voice names, voice options per provider, speed, speech body, whisper.cpp arguments and output, llama.cpp version check.
  - `TestHelpers.swift`: `FakeRunner`, `makeTestDefaults()`, `ModelSetup.forTesting()`, `VoiceAssistantModel.forTesting()`. Always use them in tests.
- Tests never start a runner or use the network, the microphone or speech services. Keep it that way: use `FakeRunner`, and test pure functions (`PauseWords`, `AnswerDraft.start`, `PauseDetector`, `SentenceSplitter`, `ModelCatalog`, the `parse…` functions).

## Conventions

- Keep UI code in `Sources/App` or `VoiceAssistantView.swift`. Keep logic in `Sources/Library`.
- Mark library types `public` if the app target or tests need them.
- Use `async`/`await`. Wrap callback APIs with `withCheckedContinuation`. Resume a continuation one time only.
- Notch overlay motion: pulse speeds live in `NotchView.pulseScale`; status icons keep a gentle pulse and are smaller than reactions; a reaction pops to `NotchView.popPeak` (2×) and springs back, drawn outside the notch clip. Respect "Reduce motion".
- Errors shown to the user are `LocalizedError` with a short, plain `errorDescription` (`VoiceEngineError`, `RunnerError`).
- Runner failures must never block launch or crash the app.
- Use `// MARK: -` sections and `///` doc comments, as the existing files do.

## Repository hygiene

- `.gitignore` excludes build output (`app/.build/`, `app/build/`) and `.DS_Store`. Never commit build output.
- `app/.github/workflows/build.yml` does not run, because GitHub only reads `.github/workflows/` at the repo root. It also uses a local path (`/Users/dhoulb/...`) and the old binary name `VoiceAssistant` (the real name is `Beluga`).
- Do not add spec or planning files to the repo. Put intended features in `docs/feature-map.md` and how the code works in this file.
- Do not hard-code `/Users/dhoulb/...` paths. Use paths relative to `app/`.
