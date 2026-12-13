# Beluga feature map

The intended features of Beluga, and the status of each. Keep this file true: when a feature is added, changed or dropped, update this file in the same commit.

Status values: **Working** (checked on a Mac), **Built** (compiles and unit tests pass, not yet checked by real use), **Stub** (shows in the UI, does nothing yet), **Planned** (agreed, no code yet).

Last checked: 2026-12-13. The app builds and all 63 unit tests pass. A real spoken conversation has not been tested yet.

## Principles

- Private and local. All models run on the Mac through Ollama. No data leaves the Mac unless the user picks a cloud provider (planned).
- Natural pace of conversation, not "talk, stop, wait".
- Beluga is not human and does not pretend to be. Its emoji reactions show feedback and mood, like the coloured auras of the drones in Iain M. Banks' Culture novels.
- Short answers by default: one or two sentences, then stop.
- Use Ollama (or later llama.cpp) for inference. Never write our own.
- Native macOS code only (Swift, SwiftUI, AppKit). No external dependencies.

## App shell

| Feature | Status | Notes |
| --- | --- | --- |
| Menu bar app, no Dock icon | Working | `LSUIElement`; `MenuBarExtra` |
| Menu bar icon shows state | Built | Grey idle, green listening, other icons while working |
| Menu: Start Listening / Done Talking / Stop / End Conversation | Built | Button title follows the state |
| Menu shows the current reaction emoji and last error | Built | |
| Works without Ollama | Built | Model list stays "Automatic"; errors show in the menu, never crash |
| `.app` bundle with icon, ad-hoc signed | Working | `scripts/make-app.sh` |
| Global hotkey (Cmd+Shift+V) | Planned | Shown in Settings only |
| `--snapshot` UI screenshots | Working | Renders Settings and the notch states to PNG, for checking UI without screen recording |

## Conversation (default mode)

| Feature | Status | Notes |
| --- | --- | --- |
| Live speech to text with partial results | Built | Apple Speech, on-device when available |
| Pause detection from audio level | Built | Short pause and long silence; times set by "Pause detection" (low, medium, high) |
| Emotion model on each short pause | Built | Small Ollama model, JSON schema output: `turn` (continue or respond) and one `emotion` emoji |
| Emotion model decides end of turn | Built | `respond` sends the full transcript to the main model |
| Long silence always ends the turn | Built | About 2.5 s (medium) |
| Main model answers once per turn | Built | Full transcript plus the last exchange |
| Answer streamed and spoken sentence by sentence | Built | `AVSpeechSynthesizer` |
| Barge-in: talk over Beluga to stop it | Built | Echo cancellation on the microphone |
| Follow-up turns | Built | Listens again after each answer; 10 s of no speech ends the conversation |
| Works with no emotion model | Built | Silence timeout only, no reactions |
| Test set of example transcripts to compare emotion models | Planned | Runs against Ollama on a Mac; not part of unit tests |
| Audio end-of-turn model (for example Smart Turn) | Planned, only if needed | Add if text-only turn detection cuts users off |

## Emoji reactions

| Feature | Status | Notes |
| --- | --- | --- |
| Any single emoji allowed | Built | Code checks it is exactly one emoji |
| Recommended set in the emotion prompt | Built | Online, Gen Z tone: 💀 😭 😂 🫠 👀 💯 🤌 🗿 🧢 🔥 ❤️ 🙏 👍 and more |
| Prefer non-face emojis | Built | Faces only when they are the natural online reaction |
| Thinking is always 💭 | Built | 🤔 is replaced with 💭 |

## Notch overlay

| Feature | Status | Notes |
| --- | --- | --- |
| Black panel drops down from the MacBook notch | Working | Shape and position checked with `--snapshot`; spring animation, click-through, all Spaces not yet checked live |
| Pill under the menu bar on screens without a notch | Built | |
| 👂 listening, slow pulse | Built | |
| Reaction emoji pops in, then pulses slowly | Built | |
| 💭 thinking, faster pulse | Built | |
| 🔵 speaking, gentle pulse | Built | |
| ⚠️ error, hides after 3 s | Built | |
| Respects "Reduce motion" | Built | Fades in place of scale animations |

## Push to talk (optional mode)

| Feature | Status | Notes |
| --- | --- | --- |
| Record, press Stop, get a spoken answer | Built | Restored after the broken streaming change |
| STT engine: macOS built-in | Working | |
| STT engines: whisper.cpp, LFM3 audio | Stub | Throw "not implemented" |
| TTS engine: macOS built-in | Working | |
| TTS engines: Phonon, LFM3 Omni | Stub | Throw "not implemented" |

## Models

| Feature | Status | Notes |
| --- | --- | --- |
| Main model "Automatic" | Built | Largest installed Gemma that is not tiny and not over 20 GB; else gemma → llama → qwen → first |
| Emotion model "Automatic" | Built | `gemma3:1b`, then `gemma3:270m`, `qwen3.5:0.8b`, `granite4:1b`; else off. Needs `ollama pull gemma3:1b` |
| Pick any installed Ollama model for either role | Built | "Refresh models from Ollama" in Settings |
| Emotion model "Off" | Built | |
| Cloud providers (OpenAI-compatible) for the main model | Planned | Base URL, model, API key in the Keychain; clear warning that transcripts leave the Mac; emotion model stays local |

## Settings

| Feature | Status | Notes |
| --- | --- | --- |
| One full-width grouped form | Working | Replaced the thin `NavigationView` column; checked with `--snapshot` |
| Sections: Models, Speech, Listening, System instructions | Working | |
| Editable system instruction per model, with Reset | Built | Defaults in `SystemPrompts.swift` |
| All settings saved between launches | Built | `UserDefaults` |
| Mode: Conversation or Push to talk | Built | Conversation is the default |
