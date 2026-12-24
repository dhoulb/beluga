# AGENTS.md

Instructions for coding agents that work in this repository.

## Project

Beluga is a macOS menu bar voice assistant. It listens to your voice, turns the speech into text, sends the text to a local model, and speaks the answer. Models run in a local **runner**: llama.cpp (the default), Ollama or LiteRT.

- Language: Swift 5.9, Swift Package Manager. No Swift package dependencies.
- Platform: macOS 13 or later (`Package.swift` sets `.macOS(.v13)`).
- Frameworks: SwiftUI (`MenuBarExtra`), AppKit, AVFoundation, Speech, Carbon (global hotkey).
- Runners: llama.cpp (`llama-server` in router mode, started by Beluga on a free local port), Ollama (`http://127.0.0.1:11434`), or LiteRT (Google's, in a small Python server Beluga installs and starts). Beluga talks to all of them through an OpenAI-compatible `/v1` API, except chat with Ollama, which needs Ollama's own `/api/chat` to set the context length.
- Built-in models (listed whatever the runner): Kokoro (voice) runs in Beluga's own `llama-server`; Whisper and Parakeet (listening) run in whisper.cpp's `whisper-cli` and `parakeet-cli`, bundled inside Beluga.app (`Contents/Helpers/whisper`, about 11 MB). llama.cpp cannot run Whisper or Parakeet, which is why whisper.cpp is used for those.

## Feature map

[`docs/feature-map.md`](docs/feature-map.md) lists every intended feature and its status. **Keep it true:** when you add, change or drop a feature, or confirm one works on a Mac, update the feature map in the same commit.

## Tools

[`docs/tools.md`](docs/tools.md) lists every tool the Brain can use, its shape and the fixed line said when it fails. **Keep it true** in the same commit as any tool change.

## Purpose and requirements

Beluga is a private voice assistant. You talk to it and it answers out loud. All AI runs locally (llama.cpp, Ollama or LiteRT). No data goes to the cloud. The goal is a natural pace of conversation, not "talk, stop, wait".

Core requirements:

- Menu bar app only (no Dock icon). The icon shows the state: grey = ready, orange = needs setup, green = listening, other icons while it works.
- Menu, exactly: Start listening / Stop listening, Models…, Settings…, History…, Quit. Models…, Settings… and History… open one **Beluga window** on that tab; its tabs are Settings, Models, History and Learn (`BelugaWindows.show(_:for:)`, `BelugaMainView`). No model picking, no status lines. Start listening with incomplete setup opens the Models window.
- **Models window**: one section per role: Listening, Brain, Voice, each with a "Model" picker. Only the Brain needs a runner, so its section starts with "Runner", a dropdown (Dave, 2026-12-23: "for space reasons"; llama.cpp, Ollama, LiteRT Neural Engine or LiteRT GPU, with Install). Listening lists only speech models (Automatic, Mac speech, Parakeet, Whisper), never a chat model that takes audio; Voice only voice models (Mac voice, Kokoro, a voice-only runner model such as Phonon). A model not yet downloaded shows its download size ("Gemma 4 E4B · 5.15 GB (local)"). One model is listed once (`CatalogModel.matches` also matches the same files under another llama.cpp name). Each list shows a short catalog of good models (always listed, with a Download button when missing) plus every other suitable installed model. Downloaded models say "(local, downloaded)" and have a Delete button (with a confirmation). Every option that works offline says "(local)". No "(recommended)" labels: the default selection is enough.
- **Learn tab**: every feature with an example line and "Demo it!", and "Demo all" at the top (Stop while playing; the hotkey also stops it). Beluga announces each demo in its own voice, a second voice of the other gender (Kokoro Michael or Heart, else a Mac voice) says the user's line out loud, Beluga transcribes that audio with its real listening model (Parakeet or Whisper) and answers live with the user's settings, tools and voice. Demo turns stay out of History; timers a demo sets are removed after it, and the user's clipboard is put back when the demos end; the wake word listener pauses while a demo plays. A "Try it here" text box (`Playground`) sits above the demos: when it has focus, Beluga's own window counts as the front app (`FrontApp.belugaIsTarget`) and the tools edit the box directly (`PlaygroundKeyboard`, `PlaygroundContextReader`), because Beluga cannot drive its own window through Accessibility. The edit, type and "a bit more" demos put text in it first (`DemoItem.playgroundText`, `selectAll`).
- **History tab**: the last 500 turns, newest first: time, what Beluga heard, its answer or the error, each with Copy, and Clear all (with a confirmation). Each turn has a live log of its steps (`HistoryStep`, from `ConversationEngine.trace`/`onTrace`: pauses with the words so far, the Brain's pause checks (wait with its emoji, or answer), dictation, how the turn ended, what was heard and how fast, code's note to the Brain, what the Brain wrote, lookups, what was done, time to first words); steps before the words are final show under "Now" (`pendingSteps`) and move to the turn when it is saved; recent turns show them open. Demo turns log nothing. Long text and files a turn used show as chips (`HistoryAttachment`: a file shows in Finder; a text, saved in `Beluga/history-texts/`, opens or copies). Kept on the Mac only.
- **Settings tab** (Dave, 2026-12-14), each description below its box (`Described`, a footer), never inside: **Listening** (starting to listen): Hotkey mode, Hotkey, Enable wake word (off by default) and Wake word (Beluga). **Responding**: Respond automatically, Stop listening after responses (off by default; stored inverted as `keepListening`). **Brain**: System instructions, Remember conversation (Off, 1, 2 (default), 5, 10, 15, 30 min, 1 hour; "Silence for this long starts a fresh conversation"). Kept, not made automatic (2026-12-14 probe: with old turns always passed and a "(20 min later)" gap marker, "Translate it into French" with text selected translated the old answer in 5 of 10, against 2 of 10 wrong with no history, also after a prompt tweak).
- **Wake word**: saying it starts listening, like the hotkey. It only starts: turns of a wake word conversation always run the pause checks, since no hotkey press ends them.
- Global hotkey, ⇧⌘V by default and editable in Settings. Two listening modes on the same hotkey: **Toggle** (press to start, press again to send) and **Push to talk** (hold, release to send). Sending skips the pause checks and goes straight to the Brain.
- **Respond automatically** (`detectEndOfTurn`): on each micro pause (0.4 s) the Brain gets the words so far and `<pause>`, and either waits ("… 👀": the emoji shows as a reaction) or answers, which ends the turn. Off: no pause checks. There is no emotion model (Dave, 2026-12-14: the Brain alone decided in 232 ms and got 9 of 10 right; Gemma 3 1B took 325 ms and got 4 of 10).
- **No forced end** (Dave, 2026-12-14: "Respond after pauses" made you sit waiting for the robot; the setting is gone). While words of this turn have no answer, the Brain is asked at 0.4, 2, 5, 10, 20 and 40 s of silence, then every minute, with no end (`PauseTimings.checkTimes`). Each check ends the words with one tag giving the silence so far, "<pause 5s>" (`PauseTimings.tag`; words first, tag last, so the words stay cached). After the tag comes one line on how to wait (`PauseTimings.note`), only on a pause: as a rule in the system prompt it made replies to finished turns worse. New words start over. The turn stays open as long as it takes (the 10 s no-speech stop applies only when nothing was said), and the hotkey still sends. The Brain stays loaded (llama-server is started without `--sleep-idle-seconds`; Ollama is asked to keep it for an hour) and the last check left the words in the prompt cache, so a late "What do you think?" answers at once. Silence never ends a turn by itself (`PauseTimings.automatic`, no `longSilence`), except a note's own end (`setNoteSilence`).
- The hotkey ends listening on key down (Toggle) or key up (Push to talk) and goes straight to the Brain. With "Stop listening after responses" off, Toggle and wake word conversations listen again after each answer; Push to talk, that setting on and Stop listening stop after the answer.
- The app must start and work without a runner. Runner errors must never crash or block it. If Beluga cannot talk yet, Start listening and the hotkey open the Models window.
- Every model has a default system instruction that the user can edit in Settings. The Brain answers in one or two short sentences, spoken sentence by sentence.
- Use llama.cpp, Ollama or LiteRT for all models. Do not write our own inference code.

### Beluga is not human

Beluga must not pretend to be human. Its emoji reactions give feedback and mood, like the drones in Iain M. Banks' Culture novels, which show their mood with coloured auras.

- Tone: an online, Gen Z group-chat sense of humour (💀 😭 😂 🔥 💯 👀 🫠).
- Prefer a non-face emoji when a good one exists (❤️ 🙏 👍 👂 💭 ✨ 💡). Use a face when it is the natural online reaction, for example 😂 😭 🫠.
- Thinking is always 💭, never 🤔.
- Any emoji is allowed (🐶 🚀). Code checks only that the result is one emoji.
- Prompts must not tell the LLM to act human or to claim feelings. Beluga speaks as Beluga.

### UI wording

Short, friendly, sentence case. Spell names correctly: llama.cpp, Ollama, LiteRT, Phonon, Whisper, Gemma. Put "(local)" after every option that works offline.

### Code follows, prompts decide

Dave, 2026-12-14: code never alters what goes into a model or what comes out. It reads the words, gives the model facts as a short hint, and follows the model's reply.

- No code rules over a model's decision (turn ends, tools), no guessing a missing tool line, no swapping or trimming replies, no echo filters.
- Fix wrong behaviour in the prompt, briefly. Keep prompts short and tight: local models read slowly and every token is a token less for history.
- Check only what could do harm the user can't undo: keys (`KeyChord.allowed`, at most 3, 1 in a terminal), the front app and secure input before typing, concealed clipboard items. The user can see and undo the rest, so other tools need no checks.

## Current state

2026-12-23: the Brain's prompt, reply format and tools were replaced with the ones the golden suite tests. The package builds on Dave's Mac (macOS 27.3.1) and all 212 unit tests pass. Golden suite there, with the app's own model (Gemma 4 E4B Q4_0): 462 of 494 turns right, 11 of the misses harmful (wrong place, sent, or keys). The new tools have not yet run on real apps, so the live results below are the old tools'.

2026-12-14 (overnight, on Dave's Mac, Gemma 4 E4B on llama.cpp): real text turns ran through the whole app with `--turns-test` and the Learn demos with `--demo-test` (heard with Parakeet from the demo voice):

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
docs/tools.md                  Every Brain tool: shape, checks, fixed failure lines (keep up to date)
docs/golden.md                 Golden suite: numbered scenarios of how Beluga should behave (made from app/eval/golden.ts)
docs/focus.md                  How Beluga knows which object "this", "the box", "the clipboard" mean; what it can read and write per app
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
      BrainPrompt.swift        The Brain's rules, tools, examples and grammars. Made by app/eval (never edit by hand)
      BrainStream.swift        ToolCall (one tool), BrainStreamParser and ReplyJSON (read the streamed JSON reply) (pure, tested)
      Place.swift              Place (where something is: a spot, app, window, tab, box, file), PlaceName (matches spoken names) (pure, tested)
      Screen.swift             Screen (what is in front), NowLine ("(Now: …)"), ToolText, GoTargets (links, search sites) (pure, tested)
      ToolProtocols.swift      Clipboard, KeyboardActions, Places (what the tools need from the Mac), StepError, ActionBlock
      ToolRunner.swift         ToolRunner, ToolActions, ToolTurn (runs one turn's tools), DataRecord, FileNames (tested on a pretend Mac)
      SystemPlaces.swift       The real Mac: finds, reads and goes to apps, windows, tabs, boxes and files
      Accessibility.swift      Small Accessibility helpers: focus, boxes, labels, tabs, selection, page words
      AppLauncher.swift        Finds apps by spoken name, opens them, Services, default browser
      SystemActions.swift      SystemClipboard, FrontApp, SystemKeyboard (Accessibility insert, else key events)
      CommandMatcher.swift     Phrase rules on a pause: dictation start and end, finished commands (pure, tested)
      KeyChord.swift           Allowed keys and the words that name them (pure, tested)
      WindowText.swift         WindowText (words of a page or window from Accessibility; pure, tested)
      Lookups.swift            HistorySearch (find past turns) (pure, tested)
      Timers.swift             TimeParser (spoken times), TimerCommands (times, kinds, how timers show) (pure, tested)
      TimerStore.swift         TimerItem, TimerStore (timers.json, ticking, ringing)
    Runners/
      OpenAICompatibleClient.swift  /v1 chat (plain, streamed, JSON schema), transcriptions, speech; RunnerError
      ModelRunner.swift        RunnerKind, RunnerModel, ModelCapability, ModelRunner protocol, ModelClassifier
      LlamaCppRunner.swift     Finds and starts llama-server, lists and downloads GGUF models; LlamaCppInstaller; FileDownloader
      OllamaRunner.swift       Finds or opens Ollama, lists models with capabilities and voices, pulls models
      LiteRTRunner.swift       Starts Beluga's LiteRT server, downloads .litertlm models; LiteRTInstaller (pinned Python and library)
      LiteRTServer.swift       The Python server's source: prompt reuse, grammar to regular expression, cancelling
      ModelCatalog.swift       ModelRole, the catalog of models per role and runner, picker choices
      ModelSetup.swift         Models window state: runner, selections, voices, speed, downloads, readiness, makeStack()
      HuggingFaceCache.swift   HuggingFaceCache (finds cached files), LlamaCppDownload (downloads into the cache)
      BuiltInModels.swift      Kokoro, Whisper, Parakeet; voice lists; speed; whisper.cpp runner; built-in downloads
  Tests/VoiceAssistantTests/   XCTest unit tests
  scripts/make-app.sh          Builds and packages build/Beluga.app
  eval/                        The golden suite and the Brain's prompt (Bun; needs a llama-server, not Beluga's)
    prompts2/full.txt          The Brain's rules, tools and examples: the source of BrainPrompt.swift
    golden.ts, golden-*.ts     The turns (main, probe, hard, held-out, app-style), the runner (golden-eval.ts) and the marking
    reply-format.ts            The reply format and its grammar, shared with train-data.ts (fine-tuning data)
    speed.ts                   Times a conversation with the real prompt against fresh server flags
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
| Golden suite | `bun eval/golden-eval.ts --arms app=full:tight:kind:steps+named+said+app --out /tmp/r.jsonl` (see the file's header; `--swift` writes `BrainPrompt.swift` instead of running) |
| Prompt speed | `bun eval/speed.ts --model <gguf> --runs 2 -- <llama-server flags>` |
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
- `--snapshot <folder>` writes `settings.png`, `models-llama.cpp.png`, `models-ollama.png`, `models-litert.png`, `history.png`, `learn.png` and `notch-listening.png`, `notch-reaction.png`, `notch-thinking.png`, `notch-speaking.png`, `timer-small.png`, `timer-full.png`, `timer-ringing.png`, then quits. It starts the real runners to list models, switches runner for the other Models shots, then puts the user's choice back. It needs no screen-recording permission. It works on a copy of the user's settings (suite `ai.beluga.app.snapshot`, no history or timer files) and draws its windows off screen, so it never shows on the display or changes the user's runner. Use it to check UI changes yourself, and look at the PNGs before you say a UI change is done.
- A real conversation needs a person at the microphone. The first run asks for microphone and speech-recognition permission.
- Models are downloaded from the Models window. Do not download large models without asking the user.
- llama.cpp: new models go in the shared Hugging Face cache; older downloads and Kokoro are in `~/Library/Application Support/Beluga/models/<id>/` and its own llama.cpp install in `…/Beluga/llama.cpp/<tag>/`. Router mode also lists the shared Hugging Face cache (`~/.cache/huggingface/hub`).

## Architecture

`AppDelegate` owns one `VoiceAssistantModel`, which owns one `ModelSetup`. The menu, the windows and the notch overlay (`NotchOverlayController`) observe the model. `GlobalHotKey` calls `hotkeyPressed()` and `hotkeyReleased()`.

### Runners and models

- `ModelRunner` has two implementations. Both give an `OpenAICompatibleClient` for chat, transcription and speech.
  - `LlamaCppRunner` finds `llama-server` (Homebrew, /usr/local, PATH, then Beluga's own install). `ensureRunning()` (calls at the same time share one start) starts it in router mode (`--models-dir`, free port) and owns the process; `shutdown()` stops it at quit (SIGTERM is turned into a normal quit). The pid goes in `Beluga/llama-server.pid`, so a server left by a crash is stopped at the next start, only if it serves Beluga's models folder and its parent is gone (a second Beluga, such as `--snapshot`, never stops the running one's server). Models come from `GET /v1/models`. llama.cpp only knows a model's abilities after loading it, so `ModelClassifier.llamaCppCapabilities` decides by name and hides models it cannot run (Parakeet fails with "unknown model architecture"). A download goes into the Hugging Face cache (`LlamaCppDownload`: a second, short-lived `llama-server` does it through `POST /models`, with the byte counts from `GET /models/sse`, with `mmproj` only when the catalog lists one), then the main server restarts; an older llama.cpp without that endpoint downloads into `models/<id>/`. The main server runs `--offline`, because loading a cached model otherwise asks Hugging Face for a newer version and downloads it. Delete unloads the model, removes `models/<id>/` and restarts the server; in the shared Hugging Face cache only models Beluga downloaded can be deleted (`llamaCpp.cacheDownloads`), through `DELETE /models` (the `mmproj` file first, unless another size of the model uses it).
  - `OllamaRunner` uses the Ollama app's server and opens the app if it is not running. Capabilities and TTS voices come from `/api/show` (`completion` → chat, `audio` → transcription, `speech` → voice). Downloads use `/api/pull`, deletes use `DELETE /api/delete`.
  - `LlamaCppInstaller` installs llama.cpp from the newest GitHub release that has a `…-bin-macos-arm64.tar.gz` asset (the release tagged "latest" has none). Beluga does not install Ollama: Install opens ollama.com/download.
  - `LiteRTRunner` (Dave, 2026-12-23) is two runners, Brain only, on Apple silicon: "LiteRT GPU" (`.litert`: Gemma 4 E4B and E2B) and "LiteRT Neural Engine" (`.litertNeuralEngine`: E2B only). They share one install and one models folder. `LiteRTInstaller` puts a Python of its own (python-build-standalone) and Google's `litert-lm-api` wheel in `Beluga/litert/<version>/`; both are pinned with their SHA-256, about 40 MB to download. Models are single files in `Beluga/litert/models/`, and any `.litertlm` file put there is listed: under the Neural Engine if its name has "coreai", else under the GPU. Things to know before changing `LiteRTServer`:
    - Google's own `litert-lm serve` keeps LiteRT's ring buffers on, so each branch of a chat (every pause check) reads the whole prompt again, 3 to 12 s. With them off a branch starts in 0.2 s.
    - LiteRT reads nothing until a chat's first message, and on the Neural Engine a copy of an unread chat breaks every later request ("rolled back more than one token"). So the server makes each chat read its messages before it is copied (`read()`: the C library's `has_pending_message`, which Google's Python library does not offer). Past answers are added the same way. It needs a chat template with `is_appending_to_prefill`: `CHAT_TEMPLATE`, which must write the same text as the model files' own.
    - LiteRT takes regular expressions, not GBNF. The server converts Beluga's grammar, so no rule in it may call itself (`LiteRTTests` checks).
    - A copy of a chat that can hold a grammar takes about 1 s to make, so the server keeps 3 ready.
    - LiteRT crashes at exit ("Python quit unexpectedly") if a chat or the engine is still open. Close them first.
    - Golden suite, full prompt, no randomness, 494 turns (2026-12-24; harmful replies in brackets): E4B on LiteRT GPU 451 (17), on llama.cpp 462 (11). E2B on the Neural Engine 303 (89), on LiteRT GPU 279 (98), on llama.cpp 337 (60). Google's LiteRT files are not the same as llama.cpp's Q4_0, which may be why. So LiteRT is not recommended yet. The server answers with no randomness unless a request sends a temperature.
    - The Neural Engine needs macOS 27 (`RunnerKind.minimumMacOS`, `macProblem`): on an older Mac the Models window says so, with no Install. Google has published only E2B for it.
    - Its extra part is `libLiteRtDispatch_AppleCoreAI.dylib` (1 MB), pinned with its SHA-256. Google ships it only inside a 598 MB archive, so the installer fetches just its bytes (`neuralEngineBytes`); a new version needs a new range. Google's `coreai-core` package is not installed: its SDK says that is for compiling models.
    - Run on macOS 27.3.1 (M4 Pro, 2026-12-24) with the full prompt: it takes the grammar, copies chats and reuses the prompt. The first load ever took 138 s (it compiles), later ones about 11 s with the prompt; then first words in 0.1 s with a spare copy, about 1.1 s without. It uses Google's own settings, ring buffers on. The next day's first load took 152 s again, as if it compiled again; the cause is not known.
- Downloads and deletes run in `ModelSetup` (owned by the app), not the window. Closing the Models window does not stop them; reopening it shows their progress. Quitting Beluga stops a download. One into the Hugging Face cache carries on from there when asked for again; the others start again.
- `ModelCatalog.options(for:runner:)` lists the catalog models per role, default first. Brain: Gemma 4 sizes, Gemma 3 4B and 12B, Qwen 3.5 4B and 9B, Llama 3.2 3B, Ministral 3 8B on Ollama, Inkling 2 Mini, Qwen 3.8 27B, and Qwen 3.8 Flash Next on llama.cpp. `ModelCatalog.leadingIDs` puts the big ones first on Macs with 64 or 128 GB; the default does not change. `minimumMemoryGB` and `minimumBuild` stop a download that could not run (`ModelSetup.catalogProblem`). Each Ollama tag and Hugging Face file was checked to exist. The defaults:

| Role | Ollama | llama.cpp | LiteRT GPU | LiteRT Neural Engine |
| --- | --- | --- | --- | --- |
| Listening | Automatic (default: Parakeet, else Whisper, else Mac speech); built-ins only | Same | Same | Same |
| Brain | `gemma4` (default) | `gemma-4-E4B-it` (Q4_0 + mmproj, default) | `gemma-4-E4B-it-gpu` (default) | `gemma-4-E2B-it_coreai_4k_32k` (default) |
| Voice | Mac voice (default), Kokoro (built in), `phonon` (Apache 2.0) | Mac voice (default), Kokoro (built in) | Same as llama.cpp | Same as llama.cpp |

- Do not use the `phonon:40m-*` tags: they are CC BY-NC.
- Listening's default is "Automatic" (`ModelCatalog.autoID`): `autoListeningID` picks Parakeet if downloaded, else a downloaded Whisper, else Mac speech (also Mac speech without whisper.cpp); `makeStack()` resolves it. Mac speech is only the free fallback.
- Built-in models (`BuiltInModels`) are listed first in Listening and Voice, whatever the runner. Weights download on demand (`BuiltInStore`): Kokoro into `models/Kokoro-82M/` (so router mode serves it; hidden from the runner's own list), Whisper and Parakeet into `Beluga/speech/<id>/`. Kokoro needs llama.cpp 1.1.1 or newer (`LlamaCppRunner.supportsKokoro`); Beluga uses its own llama.cpp install when the system one is too old, and the Models window says so. Whisper and Parakeet need whisper.cpp. `make-app.sh` bundles it (step 4b): it copies the tools, their libraries, ggml's backends and libomp from the Homebrew install on the build Mac into `Contents/Helpers/whisper`, rewrites library paths to `@rpath` (`@loader_path`), blanks the Homebrew backend path built into `libggml` so the bundled backends are used, signs each file, and puts the licences (MIT, libomp Apache 2.0 with LLVM exception) in `Contents/Resources/Licenses`. The pinned version is `WHISPER_CPP_VERSION` in `make-app.sh` (1.9.6); the build warns when Homebrew has another. Building needs `brew install whisper-cpp` (`bun run build` installs it in `prebuild`); users need nothing. `WhisperCpp.candidatePaths` tries the bundled copy first, then Homebrew and PATH (for `swift run`); the window shows `brew install whisper-cpp` only when none is found. Folder names in `Contents/Helpers` must not contain a dot, or codesign takes them for bundles. Each turn runs the CLI on the turn WAV (any sample rate). Dave's Hugging Face cache has Parakeet GGUFs from another app: whisper.cpp cannot load them ("bad magic"), so Beluga downloads ggml-org's.
- Voice section: Model (the Voice role choice), Voice (`ModelSetup.voiceOptions`, saved per provider as `voiceName.<choice id>`), Speed (`voice.speed`, 0.75…3 in steps of 0.25; the Mac voice tops out at 2×, its fastest rate) and Play sample. `ModelStack` carries a `ListeningEngine` (mac, runner, builtIn) and a `VoiceEngine` (mac voice, or a model with client, model, voice) plus speed.
- Runner choice: llama.cpp is the default. Until the user picks a runner (the `runner` key is unset), `pickReadyRunnerIfUnchosen()` runs at launch and picks Ollama when it already has a Brain model and llama.cpp has none (`RunnerKind.readyKind`). LiteRT is never picked automatically. The automatic pick is not saved; a pick in the Models window is.
- Selections are saved per runner (`model.<runner>.<role>`). `ModelSetup.makeStack()` starts the runner and maps each selection to an installed model (`ModelStack`). The catalog id `gemma4` matches the installed `gemma4:latest`. No Brain → `RunnerError.noBrainModel`.
- Every chat goes out with temperature 0, as in the golden suite: with a model's own randomness LiteRT got 111 of 152 golden turns right, without it 136 (2026-12-23). Ollama gets `num_ctx` 32,768 (`OpenAICompatibleClient.ollamaBody`): its default on a Mac with less than 24 GB for models is 4,096 tokens, and it cuts a longer prompt without an error. A text change on Ollama uses the same single slot as the conversation, so the next turn reads the whole prompt again (10 s or more).
- Chat requests send `reasoning_effort: "none"`, so thinking models (Gemma 4, Qwen) answer at once. Inkling 2 opens each reply with two header tokens, so `OpenAICompatibleClient.grammar(_:for:)` allows them at the start of the grammar; without that every reply is empty. With the grammar it does not think first; without one it does.

### Conversation

`ConversationEngine` runs both listening modes.

1. `start()` gets the `ModelStack`, asks for microphone permission (and speech recognition only for Mac speech), warms it up in the background (`ModelStack.warmUp`: a 1-token chat to the Brain with its system prompt, and "Hi." to a model voice), picks the speaker (Mac voice or `ModelSentenceSpeaker`) and starts `LiveTranscriber`. The app also warms up at launch (`VoiceAssistantModel.warmUpModels`). A cold model takes 4 to 5 s to load, then about 12 s to read the prompt (M4 Pro); a warm Brain gives its first sentence in about 0.4 s.
2. Each turn: live partial transcripts (Apple Speech). If a Listening model is selected, the turn is also saved as a WAV file.
3. With a listening model (Parakeet, Whisper) Apple Speech is not used at all (`LiveTranscriber.usesSpeechRecognizer` false, no Speech permission): the turn audio is kept in memory and on each `shortPause` `transcribeOnPause()` writes the audio so far (`turnAudioSoFar()`) and transcribes it, then runs the pause check; if nothing is said after that, the end of turn reuses that text. With Mac speech, a live transcript that changes during a pause checks again.
   `PauseDetector` turns audio levels into `speechStarted`, `shortPause` (0.4 s) and `longSilence` (`PauseTimings.longSilence`, only for a note's end). With "Respond automatically" (`ConversationConfig.detectEndOfTurn`), and always in hands-free turns (`checksPauses`), `shortPause` → `checkPause()`: the Brain streams a reply to the words so far plus `<pause>` (an `AnswerDraft` that keeps its pieces). `AnswerDraft.start` reads the reply's kind: `wait`, or `ignore` (said to someone else), is a wait (its emoji shows, the stream stops; `scheduleNextCheck` asks again at the next of `checkTimes`); anything else is the answer, which ends the turn and is used as it streams if the words did not change. Code never overrides the Brain's decision. 10 s with no speech stops (also for follow-up and wake word turns, and turns of room noise with no words count as no speech: `lastWordsAt`). With no pause checks (`endsTurnsAutomatically` false), no pause handling at all.
4. `finishTurn()` (toggle press, push-to-talk release, Stop listening) ends the turn at once and marks it as ended by the user. A release before the microphone is ready is remembered and ends the first turn.
5. End of turn: the WAV goes to the Listening model; if that fails, the live transcript is used. The transcript and the earlier exchanges (`ConversationMemory`, trimmed by estimated tokens, bytes ÷ 3.5: past `limit` it drops the oldest down to `trimTo` at once, so the cached start of the history changes only once in a while, then `prewarmHistory()` sends the trimmed history with 1 token in the background so the next turn is cached again; the sizes come from `PromptSpeed`, this Mac's milliseconds per uncached token, learned from llama.cpp's `timings` in the launch warm-up and each pre-warm (default 1 ms: trim at 4,000 tokens to 2,000, so a pre-warm takes about 2 s; a slower Mac trims sooner; measured 2026-12-14: cached history answers in under 100 ms up to 4,000 tokens); kept after listening stops for "Remember conversation" (`memoryMinutes`, 2 min by default, `ConversationMemory.memoryChoices` up to 60), so a new start within that time carries on; in memory only, so Quit forgets them) go to the Brain via `streamChat`; `SentenceSplitter` sends each sentence to the speaker (emoji in a line are shown on the notch as a reaction, not read out, and a line left with only "…" is not spoken: `PauseWords.splitEmoji`, `isSilent`, Dave 2026-12-14); the first piece may end at a comma, semicolon, colon or dash once it has 4 words, so speech starts sooner. `ModelSentenceSpeaker` asks for each sentence's audio as soon as it is queued and plays them in order; a failed sentence is spoken with the Mac voice.
6. After the answer, Beluga listens again when `continuesAfterAnswer`, or always when the spoken answer ends with a question (`ConversationEngine.asksUser`: a final "?", emoji after it ignored, "When? ⏰"; the Brain's prompt allows one short question only when it needs something): that answer turn (`ConversationConfig.answeringQuestion`) listens hands-free with pause checks like a wake word turn, also after push to talk or with "Stop listening after responses" on, and stops after 10 s with no speech. Otherwise: "Stop listening after responses" off, and Toggle or a wake word start. Push to talk, that setting on and Stop listening (`finishTurn(stopAfterAnswer: true)`) stop. Talking over Beluga would interrupt only that hands-free conversation, but it is off while echo cancellation is off (`LiveTranscriber.voiceProcessing`, now always off: on a Mac, voice processing gives 9-channel input that Speech cannot read). With it on and Parakeet or Whisper listening, loudness alone never cuts in (Dave, 2026-12-14: no false cuts): a burst heard while Beluga thinks or speaks is recorded, transcribed after 0.5 s of quiet, and `BargeIn.decide` cuts in only for the wake word as a call or a dictation start ("copy this…"; Beluga listens, the burst kept as pre-roll), or a stop word alone ("stop", "enough", "be quiet") in a burst of 2 s or less (Beluga stops speaking and listens); a word Beluga says in this answer (`spokenThisAnswer`) never counts; a user-ended turn with no words says "I didn't catch that."; the hotkey interrupts in every mode, and Stop listening while thinking or speaking stops everything.
7. **Wake word** (`WakeWordListener`, `VoiceAssistantModel.updateWakeListening`): while "Listen for wake word" is on and no conversation runs, its own `AVAudioEngine` watches levels (a `PauseDetector` with a threshold that follows the room's noise floor). Each burst of speech (with 0.5 s pre-roll) is transcribed by Parakeet or Whisper (`WakeWord.model`: the Listening choice if it is one, else the Automatic pick): its first 2 s on the first short pause or after 1.6 s, then, if longer, the whole burst at its end (a rolling buffer of the last 10 s, in memory only). `WakeWord.matchesAnywhere` finds the word anywhere as a call ("OK so, Beluga, …"), not a description ("a beluga whale", "belugas are"; `describers`, `notCalls`). On a match the conversation starts with `start(wakeAudio:)`: the transcriber's microphone starts first, then `takeAudio()` stops the listener and the burst becomes the start of the first turn (`beginTurnRecording(preRoll:)`), so no words are lost. The hotkey stops the listener before it starts a conversation; it restarts when the conversation ends. Only the microphone permission is asked, when the setting is turned on. With no Parakeet or Whisper downloaded, Settings says so. `--wake-test <file>` listens without changing the setting, lets one conversation run, and quits.
8. Each turn logs its timings to `os.Logger` (subsystem `ai.beluga.app`, category `latency`): `log stream --predicate 'subsystem == "ai.beluga.app" AND category == "latency"'`.
9. Callbacks (`onPhaseChange`, `onEmoji`, `onError`) update `pipelineStatus`, `currentStatusEmoji` and `overlay` on the model.
10. **Tools** (`Sources/Library/Tools/`; what each does and says is in [`docs/tools.md`](docs/tools.md)). Only code acts, and it does what the Brain wrote (see "Code follows, prompts decide").
    - **The prompt is made, not written here.** `BrainPrompt.swift` comes from `app/eval/prompts2/full.txt`: change the prompt there, run the golden suite, then `bun eval/golden-eval.ts --swift --arms app=full:tight:kind:steps+named+said+app`. The wording of the Now line (`NowLine`), of code's notes (`ToolPrompts.code`) and of the clock hint is what the suite tests too (`app/eval/golden-app.ts`): change both together.
    - The Brain's system prompt is always `BrainPrompt.rules`, the user's instruction, then `BrainPrompt.examples` (`SystemPrompts.brain`; with the instruction first, more tool replies went wrong), about 14,000 tokens, identical on every turn so it stays in the runner's prompt cache. Anything that changes goes at the end: history, the Now line, then the new words.
    - **Now line** (`(Now: Mail, "Re: Dinner". Cursor in a box with text. Clipboard: 12 words. It's Mon 04:57.)`, `NowLine`, Dave 2026-12-14): `takeSituation` reads it once per turn (`Places.screen()`, off the main thread), in `beginTurn` (again on the first words if the turn waited over 20 s), never per pause, and pre-warms history plus the line, so it is cached before the words arrive. Accessibility only, never AppleScript, and never asks for permission; the clipboard as a word count only. After it come what Beluga just said (`justSaid`, so "copy that" and "yes" point at something) and the open app the words name (`named`). A full list of open apps pulled Gemma towards them (2026-12-23). `situation.enabled` false in the defaults turns the line off for A/B tests (`--situation off` with `--test-home`).
    - On each pause `handleCommands()` runs `CommandMatcher` (under 1 ms) before the pause check. It decides only when a turn ends. A dictation start ("copy this…", "take a note…", "write this…" in the first words, after only the wake word, fillers and polite words) sets `isDictating`: the notch shows ✍️, the pause checks stop, and the turn ends on an end phrase ("done", "that's it"), the hotkey, Stop listening or `setNoteSilence` (2 s if `noteLooksFinished`, else 4 s, set on `detector.timings`, independent of the settings). "…copy all of that", "stop listening" and "press enter" end the turn at once.
    - `respond` sends the messages and follows the reply as it streams (`BrainStreamParser`): each tool runs as soon as its object closes (`ToolTurn.run`), and the emoji or words after it wait until the tools worked. `ToolReply` keeps what came of them. What a lookup found, or a place that was not there (`StepError.notFound`), goes back to the Brain as `(Code: …)` at the end of the same messages (so the cached prefix holds), at most `maxRounds` (3) times. `StepError.failed` is a fixed line: spoken, and shown in the error window. A reply that cannot be read, or an empty one, is asked for once more. Every Brain reply is logged word for word in History ("🧾 Brain wrote: …").
    - `answerGrammar` (the end of a turn) has no "wait", because the user has finished. Ollama gets no grammar and relies on the prompt; a "wait" there is asked once more.
    - `ConversationMemory` keeps each exchange's messages word for word (Now line, tools, code's notes), so they are still in the cache; only notes over 600 characters are cut.
- Safety: a change to text and splitting it into fields are separate calls with no tools (`ToolPrompts.change`, `extract`), whose output is never parsed as a tool. Concealed or transient clipboard items are refused; clipboard reads stop at 20,000 characters. Typing and keys need Accessibility (asked on first use), the app the user is in or that the Brain named (`ToolTurn.here`), no secure input, and an unlocked screen. Every typing is read back. Keys come only from `KeyChord.allowed` and must be named in the user's words, at most 3 a turn and 1 in a terminal. `send` needs the user's own words (`KeyChord.userAsksToSend`), whatever the Brain wrote (2026-12-14: "Yeah, do it." sent a message), never runs in a terminal, and checks that the box emptied.
10b. **Places** (`Places`, `SystemPlaces`). Every tool names where with a `Place`. Boxes match on their whole label ("name" is not "First name"), and a named box that is not there never falls back to the cursor: the wrong box is the worst mistake (Dave, 2026-12-23). Page and window words are read with Accessibility: Chromium and Electron apps get their Accessibility switched on first, then the first `AXWebArea` under the front window (or the whole window) is walked depth first (`WindowText.collect`: at most 200,000 characters, 20,000 elements, 300 ms). AppleScript only for Finder's selected files and for loading a link in the front tab; it needs `NSAppleEventsUsageDescription` (in `make-app.sh`), and macOS asks for Automation on first use per app.
10c. **History lookup** (`Tools/Lookups.swift`): `history` searches History (`HistorySearch`: word overlap, top 3 hits with one turn either side, a few hundred tokens).
11. **Timers** (`TimerStore`, owned by `VoiceAssistantModel`, given to the engine as `timers`). The Brain sets them with its `timer` tool: `in` ("40 min") or `at` ("18:00"). When the words give a clock time ("at 3", "half past four", "after lunch"; `TimeParser`, where "at 3" means the next 3 o'clock), code adds `(Code: that time is 15:00.)` after them (`ToolPrompts.clockHint`), because Gemma cannot tell which one is next. `TimerCommands.date` turns the tool into a date (the day comes from the words when they give the same time), and `TimerCommands.kind(of:)` reads timer, alarm or reminder from the words. `x: cancel` cancels, or stops a ringing one (`cancelTimer`). The Now line lists the timers and says when one rings. The hotkey stops the ringing with no model. `TimerOverlayController` shows every timer beside the notch: small, all times on one line (up to 3, then "+N"); in full for 4 s after one is added or clicked, and while one rings, one line per timer, ringing first (`TimerOverlayState.lines`), plays the Glass sound every 1.5 s for 60 s, and dismisses after 5 minutes. Timers that rang while Beluga was quit still ring at launch if under 10 minutes late. A timer set by the Brain keeps the conversation that set it (`TimerRequest.context`: the turn and up to two before, `timerContext`); when it rings, `TimerStore.onRing` (wired by the app with `announceTimersWhenTheyRing`) calls `announceTimer`, which asks the Brain for one line (`ringQuestion`) and says it, only while no conversation runs.
12. **Demo turns** (`runScripted(_:audio:)`, `say(_:)`): no microphone; with Parakeet or Whisper the demo voice's WAV is transcribed for real, else the text is used; then the normal Brain, tools and voice. `isScripted` keeps them out of History (`onScriptedAnswer` instead of `onAnswer`) and stops after the answer. An answer to Beluga's own question ("At six pm" after "When?") gets the clock hint too. `runScripted(_:audio:live:)` with `live` is a real turn from text (History, steps, tool errors): the `--turns-test` mode.
13. History: `onHeard` fires with the final words before the Brain answers (`HistoryStore.addTurn`), `onAnswer` with the full answer once it has streamed (`setAnswer`), and `conversationFailed` adds the error (`setError`). A barge-in keeps the words but not the cut-off answer.

Main thread rule: `ConversationEngine`, `LiveTranscriber`, the speakers and `ModelSetup` are used from the main queue. Audio and Speech callbacks hop to main. Async work hops back with `MainActor.run`. A `generation` counter drops results from cancelled turns.

`PipelineStatus` values: `idle`, `recording`, `thinking`, `speaking`, `error`.

### Settings

- All settings persist in `UserDefaults` (keys in `VoiceAssistantModel.Key` and `ModelSetup.Key`).
- "Respond automatically" is stored as the user set it (`detectEndOfTurn`). `isDetectionActive` is the same as `detectEndOfTurn` (it needs only the Brain).
- System instructions: one editable box per model, defaults in `SystemPrompts`. "Reset to default" restores them. Only an edited instruction is saved, so a new default reaches everyone who never edited it; a saved copy of a past default (`SystemPrompts.pastMains`) counts as not set. When you change a default, add the old text to the past list.
- The hotkey is editable: `HotKeyRecorder` in Settings (click, press a combination with ⌘, ⌥ or ⌃; Esc cancels; Reset puts back ⇧⌘V). `VoiceAssistantModel.setHotkey` checks it and calls `hotkeyRegistrar`, which the app wires to `GlobalHotKey.change(to:)`; when `RegisterEventHotKey` fails the old shortcut stays and Settings shows "… is already in use". Saved as `hotkey.keyCode` and `hotkey.modifiers` (Carbon values). `HotKeyShortcut.displayString` uses the standard order ⌃⌥⇧⌘.
- Every fixed line for a tool that fails is in [`docs/tools.md`](docs/tools.md).
- A tool that could not act (no Accessibility, the front app changed, a password box) calls `onToolFailed`: the same error window and ⚠️, and the conversation goes on. Never only a spoken line.
- Errors: `ConversationEngine.fail` → `VoiceAssistantModel.conversationFailed` → `errorPresenter` (the app wires it to `BelugaWindows.showError`): a window with the plain error, what Beluga heard (`ConversationEngine.heardText`) and "Copy input to clipboard". `--snapshot` writes `error.png`.
- `BelugaWindows` makes each window once and reuses it, because a sheet does not show reliably from a `MenuBarExtra`. Both windows are one grouped `Form`. Do not wrap them in `NavigationView`: on macOS that makes a thin sidebar column.

## Tests

- Framework: XCTest. Target: `VoiceAssistantTests`. Import with `@testable import VoiceAssistantLibrary`.
- Files:
  - `VoiceAssistantTests.swift`: model defaults, readiness, the detection rule, settings persistence, the "Stop listening after responses" rule, hands-free pause checks and settings.
  - `WakeWordTests.swift`: wake word matching (near misses from the 2026-12-13 test), custom words, tolerance, model choice, turn rules skipping the name.
  - `RunnerTests.swift`: `/v1` request bodies and reply parsing, Ollama tags/show/pull parsing, capability rules, llama.cpp model list, PATH search, release asset picking, default runner.
  - `ModelCatalogTests.swift`: catalog models always listed, labels, delete, choices per role, matching, Hugging Face URLs, `ModelSetup` selections and persistence per runner, `makeStack()`.
  - `ConversationTests.swift`: emoji check, pause-check start (`AnswerDraft.start`), `PauseDetector`, `SentenceSplitter`, prompts.
  - `HistoryTests.swift`: add, answer, error, limit, clear, save and load.
  - `TimerTests.swift`: time parsing with a fixed clock, the Brain's timer times, stopping and cancelling, the store.
  - `ToolTests.swift`: phrase rules, key chords, places and names, the Brain's reply and its tools, the Now line, the clock hint, the grammar.
  - `ToolRunnerTests.swift`: every tool on a pretend Mac (`ToolFakes.swift`: `FakeClipboard`, `FakeKeyboard`, `FakeMac` with apps, tabs, boxes and files), and every refusal.
  - `ConversationTurnTests.swift`: whole turns: words in, a fake Brain's replies (`FakeBrain`, a `URLProtocol`), tools on the pretend Mac, what is said.
  - `DemoTests.swift`: demo items, the other-gender demo voice, timer removal, timer kinds.
  - `LookupTests.swift`: history search with neighbours, page and window words, a terminal's last lines.
  - `HuggingFaceCacheTests.swift`: cache folder, cached files, download request and states, build number.
  - `LiteRTTests.swift`: LiteRT model names, catalog, the macOS 27 rule, which runners take a grammar, no loops in the grammar.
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
