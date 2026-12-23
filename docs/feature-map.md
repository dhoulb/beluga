# Beluga feature map

The intended features of Beluga, and the status of each. Keep this file true: when a feature is added, changed or dropped, update this file in the same commit.

Status values: **Working** (checked on a Mac), **Built** (compiles and unit tests pass, not yet checked by real use), **Stub** (shows in the UI, does nothing yet), **Planned** (agreed, no code yet).

Last checked: 2026-12-14. The app builds and all 162 unit tests pass. The Models window, Settings and the notch overlay were checked with `--snapshot`. A real spoken conversation has not been tested yet.

## Principles

- Private and local. All models run on the Mac through llama.cpp, Ollama or LiteRT. No data leaves the Mac unless the user picks a cloud provider (planned).
- Natural pace of conversation, not "talk, stop, wait".
- Beluga is not human and does not pretend to be. Its emoji reactions show feedback and mood, like the coloured auras of the drones in Iain M. Banks' Culture novels.
- Short answers by default: one or two sentences, then stop.
- Use llama.cpp, Ollama or LiteRT for inference. Never write our own.
- Native macOS code only (Swift, SwiftUI, AppKit). No external dependencies.
- Every option that works offline says "(local)" in the UI.

## App shell

| Feature | Status | Notes |
| --- | --- | --- |
| Menu bar app, no Dock icon | Working | `LSUIElement`; `MenuBarExtra` |
| Menu bar icon shows state | Built | Grey ready, orange needs setup, green listening, other icons while working |
| Menu is exactly: Start listening / Stop listening, Models…, Settings…, History…, Quit | Built | Plain macOS menu (`.menuBarExtraStyle(.menu)`) |
| History window: each turn's time, what Beluga heard and its answer or error, each with Copy; Clear all | Built | Last 500 turns in `~/Library/Application Support/Beluga/history.json`, on this Mac only. The words are saved before the Brain answers, so an error or interruption never loses them. Not yet checked on a Mac |
| Start listening opens the Models window when setup is incomplete | Built | |
| Stop listening while listening sends the turn to the Brain, then stops; while thinking or speaking it stops everything | Built | |
| First run opens the Models window if Beluga cannot talk yet | Built | |
| Menu shows the current reaction emoji and last error | Built | |
| Works with no runner installed | Built | Errors show in the menu and the Models window, never crash |
| `.app` bundle with icon, signed with a stable identity (Apple Development if present, else ad-hoc) | Working | `scripts/make-app.sh`; permissions survive rebuilds |
| Global hotkey, ⇧⌘V by default | Built | Carbon hotkey, press and release, no Accessibility permission |
| `--snapshot` UI screenshots | Working | Settings, Models (both runners) and the notch states to PNG |

## Listening modes

| Feature | Status | Notes |
| --- | --- | --- |
| Toggle: press the hotkey to start, press again to send | Built | Default |
| Push to talk: hold the hotkey, release to send | Built | A release before the microphone is ready still sends |
| Sending skips the pause checks and goes straight to the Brain | Built | |
| Hotkey while Beluga thinks or speaks stops it and listens | Built | All modes |
| "Respond automatically" | Built | On each micro pause (0.4 s) the Brain gets the words and "<pause 0.4s>", and waits ("… 👀") or answers; while words wait for an answer, again at 2, 5, 10, 20, 40 s of silence, then every minute, each with the silence so far ("<pause 10s>"). It matches the user's pace ("a slow conversation"). Probe on this Mac: questions and finished thoughts answer at 0.4 s; "I was thinking we could maybe go to the beach this weekend" after "let's have a slow conversation" waited to 2, 10 and 20 s; a cut-off "I was thinking we could…" waits for more words however long the silence. Silence never ends a turn by itself. No emotion model (removed 2026-12-14: the Brain decides faster and better). Not yet checked on a Mac |
| "Respond after pauses" | Dropped | Dave, 2026-12-14: you sat waiting for the robot. Probe on this Mac: questions answer at the first check (0.2 to 0.4 s); "I was thinking we could…" waits through every check, so the turn stays open |
| "Stop listening after responses" (off by default; was "Keep listening", inverted) | Built | Off: Toggle and wake word starts listen again after the answer. On, Push to talk, or Stop listening: stops after the answer. Follow-up turns stop after 10 s without words (room noise does not count) |
| Beluga asks back: when its answer ends with a question, it listens for your answer | Built | Any mode, also push to talk, the wake word or "Keep listening" off; the answer turn runs the pause checks and stops after 10 s with no speech; Stop listening still stops. Code spots the final "?", so no tool line is needed. Not yet checked on a Mac |
| Wake word ("Listen for wake word", off by default; word "Beluga", editable) | Working | Parakeet or Whisper checks the start of each burst of speech (0.3 s), then a longer burst again at its end, so the word can come anywhere ("OK so, Beluga, …"; built 2026-12-14, not yet checked on a Mac), but not as a description ("a beluga whale"). One letter of slack per 5. Audio is kept in memory only (last 10 s). Words said right after it are kept. Its turns always run the pause checks. Checked on this Mac with `--wake-test` and `say`: wake, answer, follow-up, stop. Needs a downloaded Parakeet or Whisper |
| Respond automatically off: no pause checks | Built | Only the hotkey or Stop listening ends the turn (hands-free turns still check) |

## Conversation

| Feature | Status | Notes |
| --- | --- | --- |
| Live speech to text with partial results | Built | Apple Speech, on-device when available |
| Better transcript from a Listening model at the end of the turn | Built | Turn saved as WAV, sent to the runner (`/v1/audio/transcriptions`) or to whisper.cpp; falls back to the live transcript |
| Pause detection from audio level | Built | Short pause (0.4 s) runs the Brain's pause check; long silence only for a note's end |
| Brain pause check on each short pause | Built | "Respond automatically" on only. A wait line ("…" and an emoji) or the answer |
| Long silence ends the turn | Built | Detection on only. About 2.5 s (medium) |
| Brain answers once per turn | Built | Transcript plus earlier exchanges, kept until a 2-minute break, streamed. The tool block is fixed in the cached system prompt |
| Conversation memory: kept by length in tokens, for "Remember conversation" after listening stops (2 min by default, up to 1 hour, in Settings) | Built | A new start within that time carries on; Quit forgets. Trimmed in one block past a limit sized to this Mac's speed (learned from llama.cpp timings; 4,000 tokens cut to 2,000 on Dave's Mac), then pre-warmed in the background so the next turn stays cached. Measured 2026-12-14 on Dave's Mac (Gemma 4 E4B): cached history under 100 ms to the first word up to 4,000 tokens, 0.2 s at 8,000; uncached about 1 ms a token. Compression (summary) not built: only worth it past about 8,000 tokens |
| Models warm up at launch and when listening starts | Built | Checked on a Mac: first answer's first sentence in 0.37 s instead of 5.5 s (cold load) |
| First spoken piece can end at a comma (4+ words) | Built | Speech starts before the first sentence is finished |
| Re-ask when Apple's live text arrives after the pause | Built | Before, "…on the" was judged and the turn never ended |
| Listening default "Automatic": Parakeet if downloaded, else a downloaded Whisper, else Mac speech | Built | The label shows the pick ("Automatic: Parakeet (local)"); a saved explicit choice wins. Checked with `--snapshot` |
| Listening model (Parakeet, Whisper) works hands-free | Built | Turn audio kept in memory; on each short pause the audio so far is transcribed (Parakeet 0.3–0.4 s), then the Brain's pause check. Checked on a Mac with `--talk-test`: 0.84 s from pause to first words, Mac speech 0.75–1.1 s (with the old emotion model) |
| Speech-recognition permission only when Mac speech is the listening model | Built | Microphone permission on the first Start listening; nothing at launch |
| The pause check's answer is the answer | Built | Once the words are known (Mac speech, or a listening model's pause transcript); used if the words did not change. Measured 2026-12-14 (one test server): decision in 232 ms, first sentence in 370 ms |
| Latency log per turn | Built | `os.Logger` category `latency` |
| Answer spoken sentence by sentence | Built | Mac voice or a voice model |
| Follow-up turns | Built | Toggle with detection only: listens again after each answer; 10 s of no speech ends the conversation |
| Barge-in: talk over Beluga to stop it | Off for now | The hotkey cuts in at once in every mode. Voice barge-in needs echo cancellation, which on a Mac gives 9-channel input that speech recognition cannot read, so it stays off. The logic is built for when it is on (with Parakeet or Whisper): only "stop"/"enough" alone in a short burst, the wake word, or "copy this…" cut in, never a word Beluga is saying. Not yet checked with echo cancellation on |
| Microphone heard and transcribed | Working | Checked on a Mac with `--listen-test`: echo cancellation off hears and transcribes; on hears nothing |
| Beluga's own voice heard back ("Yeah." right after an answer) is ignored | Built | A one-word filler within 1.5 s of the answer ending, unless Beluga asked a question. Found in the live test on 2026-12-14 |
| Error window on any conversation error: the plain error, what Beluga heard, "Copy input to clipboard" | Built | Checked with `--snapshot` (`error.png`); speech recognition errors included |
| "I didn't catch that." when a turn the user ended has no words | Built | Instead of stopping silently |
| Test set of example transcripts for the Brain's pause checks | Planned | Runs against a runner on a Mac; not part of unit tests |
| Audio end-of-turn model (for example Smart Turn) | Planned, only if needed | Add if text-only turn detection cuts users off |

## Emoji reactions

| Feature | Status | Notes |
| --- | --- | --- |
| Any single emoji allowed | Built | Code checks it is exactly one emoji |
| Emoji in a spoken answer show on the notch, not read out | Built | Kokoro read 🥚 as a laugh |
| Reaction emoji from the Brain's wait line | Built | Group-chat style, never 🤔. Seen in a live test: 👀 ✈️ 🌴 |
| Prefer non-face emojis | Built | Faces only when they are the natural online reaction |
| Thinking is always 💭 | Built | 🤔 is replaced with 💭 |

## Notch overlay

| Feature | Status | Notes |
| --- | --- | --- |
| Black panel drops down from the MacBook notch | Working | Shape and position checked with `--snapshot`; spring animation, click-through, all Spaces not yet checked live |
| Pill under the menu bar on screens without a notch | Built | |
| 🐋 listening, slow pulse (Dave, 2026-12-14: the whale, not 👂) | Built | Also shown while the runner starts. Status icons (🐋 💭 💬) are drawn smaller (17 pt) than reactions (22 pt) |
| Reaction emoji pops to twice its size, springs back, then pulses slowly | Built | Size checked with `--snapshot`; the pop itself (an animation) still needs a look on the Mac. Off with Reduce motion |
| 💭 thinking, faster pulse | Built | |
| 💬 speaking, gentle pulse | Built | |
| ⚠️ error, hides after 3 s | Built | |
| Respects "Reduce motion" | Built | Fades in place of scale animations |

## Models window

| Feature | Status | Notes |
| --- | --- | --- |
| Beluga's llama-server stops when Beluga quits, is killed, or crashed last time | Built | Checked on a Mac: quit and `kill` both stop it; pid file catches crashes (only servers whose Beluga is gone) |
| Pick the runner that's ready: until the user picks a runner, Ollama is chosen when it already has a Brain model and llama.cpp has none | Built | `RunnerKind.readyKind`, run at launch; the automatic pick is not saved |
| Runner: llama.cpp (local, default), Ollama (local), LiteRT Neural Engine (local) or LiteRT GPU (local), a dropdown in the Brain section | Working | Only the Brain needs it (Dave, 2026-12-14). Checked with `--snapshot`; both detected on this Mac |
| llama.cpp is the default, unless only Ollama is installed | Built | |
| Beluga starts and stops its own llama.cpp server | Working | Router mode on a free port; seen starting and stopping with the app |
| Install llama.cpp from GitHub releases | Built | Newest release with a macOS archive, into Application Support. Not yet run for real |
| Install Ollama | Built | Opens ollama.com/download |
| LiteRT GPU runner: Gemma 4 E4B and E2B, with Install and Download | Built | Dave, 2026-12-23. Install, start and grammar replies checked on a Mac in a throwaway folder; not yet used in a real conversation. Timed on Dave's Mac with E4B and a prompt of about 8,600 tokens, against llama.cpp: reads it in 6.6 s against 7.2 s, writes 66 tokens a second against 57, about 18% less chip energy per token written. Picks tools less well: golden set 136 of 152 right with 5 harmful replies, against 145 and none, so not recommended yet |
| LiteRT Neural Engine runner: Gemma 4 E2B only | Built | Dave, 2026-12-23. Needs macOS 27; on an older Mac the Models window says so. The install was checked, but it has never answered: not yet run on macOS 27. Google has published only E2B for it, and no steps for converting our own |
| Cloud services for the Brain "coming soon" | Stub | A line in the Brain description |
| Banner until a runner and Brain are installed | Working | Checked with `--snapshot` |
| Listening: only speech models (Automatic, Mac speech, Parakeet, Whisper) | Built | Dave, 2026-12-14: chat models that take audio (Gemma E2B) are no longer listed |
| Listening: Parakeet, Whisper Large v3 Turbo, Whisper Small (English), always listed whatever the runner | Built | Run by whisper.cpp (`parakeet-cli`, `whisper-cli`) bundled in Beluga.app (pinned 1.9.6, about 11 MB; checked working with Homebrew blocked); weights downloaded on demand into `Beluga/speech/`. CLI checked on this Mac: Parakeet 0.3 to 0.6 s, Whisper Turbo 0.8 to 1.1 s per clip including load. Not yet used in a real conversation |
| Brain: any chat model | Working | Catalog of 11 models (Gemma 4 default), always listed, plus other installed chat models; shows Downloaded with Ollama on this Mac |
| Brain: Inkling 2 Mini, Qwen 3.8 27B, Qwen 3.8 Flash Next (llama.cpp only) | Built | Dave, 2026-12-22. On a Mac with 64 GB, Inkling then Qwen 27B lead the list; with 128 GB, Flash Next leads. The default stays Gemma 4 E4B. A model the Mac cannot run stays listed with "needs 128 GB of memory" and no download; one that needs a newer llama.cpp says so. Inkling timed on Dave's Mac 2026-12-22 against Gemma 4 E4B (median, 24 replies each): first text 0.57 s against 0.04 s, first sentence 1.28 s against 0.25 s, 21 GB of memory against 7; right 24 of 24 against 22. It needs its header allowed in the grammar, and then does not think first; calls with no grammar (clipboard changes, a ringing timer's line) still think for about 3 s. The Qwens have not been run |
| Brain on another machine (DeepSeek V4.1 Flash, GLM-5.3 Flash on two DGX Sparks) | Planned | Neither fits a Mac. Needs a runner entry with a server address, model name and optional key |
| Voice: Model (Mac voice, Kokoro, voice-only runner models such as Phonon) | Built | Checked with `--snapshot` |
| Voice: Kokoro (local), always listed whatever the runner | Built | Runs in Beluga's own llama-server (needs llama.cpp 1.1.1 or newer; this Mac has 1.0.0, so not yet heard). 270 MB from ggml-org, downloaded on demand. Shows "Kokoro needs llama.cpp 1.1.1 or newer" when too old |
| Voice picker per provider | Built | Mac voices by name with (Enhanced)/(Premium), 28 English Kokoro voices ("Heart (US, female)"), Phonon voices from `/api/show` |
| Speed slider, 0.75× to 3× | Built | Steps of 0.25. The Mac voice tops out at 2×. Mac `rate`; `speed` in `/v1/audio/speech` for model voices |
| Play sample | Built | Speaks one line with the chosen provider, voice and speed |
| Download button with size and progress | Working | Ollama `/api/pull`; llama.cpp GGUF files from Hugging Face. Gemma 3 1B downloaded for real through llama.cpp |
| Models in the Hugging Face cache are used, not downloaded again | Built | Brain models: listed by llama.cpp and picked for the matching choice. Whisper, Parakeet, Kokoro: Download links the cached file. The server runs `--offline`, so loading one never contacts Hugging Face |
| llama.cpp downloads go into the Hugging Face cache, shared with other apps | Working | By llama.cpp's own downloader. Checked on a Mac 2026-12-22 with a 48 MB model: progress, stop and carry on, chat, delete. An older llama.cpp downloads to Beluga's folder as before |
| Downloads keep going when the Models window is closed | Working | Run in `ModelSetup`, not the window; quitting Beluga stops them |
| "(local, downloaded)" label on downloaded models, download size on the others ("· 5.15 GB"); no "(recommended)" labels; each model listed once | Built | Checked with `--snapshot` |
| Delete button for downloaded models, with a confirmation | Built | Ollama `DELETE /api/delete`; llama.cpp removes Beluga's own `models/<id>/`, or a model Beluga downloaded into the Hugging Face cache (never one another app put there), and restarts the server. Not yet run for real |
| Choices saved per runner | Built | |
| Refresh | Built | |
| Cloud providers (OpenAI-compatible) for the Brain | Planned | Base URL, model, API key in the Keychain; clear warning that transcripts leave the Mac |
| Smaller, faster fine-tuned Brain: Gemma 4 E2B trained (LoRA, MLX) on Beluga's JSON reply format | Planned, only if needed | Dave, 2026-12-14: try if the grammar alone is not enough or answers need to be faster; about 1.5–2× faster than E4B; retrain for each new Gemma |

## Settings window

| Feature | Status | Notes |
| --- | --- | --- |
| One full-width grouped form | Working | Checked with `--snapshot` |
| Sections (Dave, 2026-12-14): Listening (Hotkey mode, Hotkey, Enable wake word, Wake word), Responding (Respond automatically, Stop listening after responses), Brain (System instructions, Remember conversation: Off, 1 min … 1 hour) | Working | Every description below its box. Checked with `--snapshot` |
| Editable system instruction per model, with Reset | Built | Defaults in `SystemPrompts.swift` |
| All settings saved between launches | Built | `UserDefaults` |
| Change the hotkey: shortcut recorder in Settings, Reset to ⇧⌘V, "already in use" error | Built | Checked with `--snapshot`; needs ⌘, ⌥ or ⌃; re-registers at once and is saved |

## Tools

Beluga can act, not only talk. Only the Brain decides to act (Dave, 2026-12-14: code fast paths guess wrong). Code reads the words with plain phrase rules and gives the Brain what it noticed as a short hint after the words ("the user dictated a note to copy: …", the time it read, the timers that exist). The Brain's reply may start with a JSON tool line, then the line to speak, then `---` and the text to copy or type. Code follows the tool line as written and copies or types exactly the Brain's text; it checks only keys (Dave, 2026-12-14: code follows, prompts decide). Even "stop listening" and stopping a ringing timer go through the Brain (Dave, 2026-12-14). Only the hotkey acts with no model. The command words are never copied or typed. The model writes what Beluga says: one word ("Copied.", "Set.") or, for typing and going somewhere, only an emoji (✍️, 🌍).

| Feature | Status | Notes |
| --- | --- | --- |
| Tool framework: phrase rules, turn plan, tool line in the Brain's stream, command stripping, checks | Built | Code in `Sources/Library/Tools/`. History keeps the spoken line and a short note ("copied 42 words to the clipboard") |
| Copy to clipboard: "copy all of that" at the end, middle or start of the turn; "copy your last answer" | Working | The Brain writes the text (fixing clear mishearings, "by milk" → "buy milk"), then code copies it and shows ✅. The last answer is copied as it is Live 2026-12-14: copy this, write … and copy it, take a note, copy that: 2 of 2 each. |
| Dictation: "copy this…", "take a note…", "make a note…", "jot this down…" | Built | Notch shows ✍️. Questions in the note do not end it. Ends on an end phrase ("done", "that's it"), the hotkey, Stop listening, or its own silence (2 s if the note looks finished, else 4 s), whatever "Respond after pauses" says |
| Writing dictation: "write this…", "type this…", "write this down…" | Built | Types the words at the cursor. "Take a note…" also types when a text box has focus, else copies. The check uses Accessibility: a text field, text area, search field or combo box role, or settable selected text. Chrome and Electron apps hide their text boxes until asked, so Beluga sets `AXManualAccessibility` on the front app (Electron), then `AXEnhancedUserInterface` for a Chromium browser, and checks again |
| Send: "send this…", or "…, send it" at the end of a writing note | Built | Types the words, then presses return. "Send it" must be its own clause at the end, so "tell him I'll send it" is not a send. Checks again before return; never in a terminal. "Send it" alone presses return |
| Notes that open with an instruction ("copy this in all caps: …", "as a list…") | Built | Go to the Brain, which makes the text, then copies or types it |
| Clean up, then copy | Working | The Brain writes the tidy note, then code copies it. Live 2026-12-14: 3 of 3. |
| Read the clipboard, change it, put it back | Built | Clipboard text goes to a separate call with no tools, and is never spoken. Password-manager items are refused. Limit 20,000 characters |
| Type or copy what you copied, changed: "type what I copied in French", "type my clipboard in all caps" | Working | The change goes in its own key (`"c"`). Live on this Mac (TextEdit, 2026-12-14): French 9 of 9, all caps 2 of 3 before the tool-naming hint. Typing never touches the clipboard Live 2026-12-14: translate to English and copy, capitals: 2 of 2. |
| Type at the cursor | Built | Accessibility insert (Chrome and Electron apps have their Accessibility switched on first), else typed as keystrokes; never pastes. Only into the app that was in front when the turn started; never into password fields. Asks for Accessibility permission on first use. With Accessibility off it says so and does nothing (no copy fallback) Refused while the screen is locked (keys would reach the lock screen). |
| Press keys | Built | "Press enter", "hit tab then enter", "select all", "undo". Fixed list of chords (no ⌘Q or ⌘W), at most 3 a turn, 1 in a terminal |
| Stop listening tool: "stop listening", "end listening"; "off", "turn off", "switch off" only as the whole turn ("Beluga, off") | Working | Same as the menu's Stop listening. Code ends the turn at once on these words, then the Brain decides with its `stop` tool, so "turn off the lights" is not a stop; while a timer rings, the Brain stops the ringing with `{"t":"timer","x":"dismiss"}` Live 2026-12-14: "stop listening", "go away now", "Beluga off": 2 of 2. |
| Emoji tool | Built | The Brain may show one emoji |
| Timers, alarms and reminders: "set a timer for 5 minutes for the pasta", "remind me at 3 about my doctor's appointment", "wake me at 7" | Working | Code reads the time and gives it to the Brain, which sets the timer with its tool line. Shown beside the notch: every timer's time on one line ("⏰ 45s · 4m · 9m +1"); when one is added, clicked or rings, one line per timer drops down ("⏰ Pasta (9 min)"), ringing ones first in orange. Rings with a sound and an orange pulse until clicked, the hotkey, or "stop". Saved in `Beluga/timers.json`, so they survive a restart. Times code cannot read ("after lunch") go to the Brain's timer tool Live 2026-12-14: two minutes for the eggs, wake me at 7 am, remind me in ten minutes, remind → "When?" → 6 pm: 2 of 2 each. |
| When a timer rings, Beluga says a line that fits ("Pasta's done, drain it now.") | Built | The Brain gets the turn that set it and up to two turns before it (what conversation memory still holds), then speaks one line over the ringing. Only when no conversation runs. Does not listen for a reply yet. Not yet checked on a Mac |
| "Remind me to call mom" → "When?" → "At six pm" | Built | Code reads the time in the answer and gives the Brain the "at" tool line; live 3 of 3 (2026-12-14) |
| Cancel and check timers: "cancel the pasta timer", "how long is left?" | Working | Code gives the Brain the timer list; the Brain answers, or cancels with `{"t":"timer","x":"cancel","l":…}` Live 2026-12-14: cancel one, cancel all, how long is left: 2 of 2. |
| "This" means the selection, Finder's selected files, the terminal's output, the browser tab and its page text, the focused box, the front window's text, or the last answer | Built | Only when "this", "these" or "that …" is said. Long text becomes a card. "Make this nicer" types over the selection, or over the whole box. Browser: title and URL only. Asks for Automation (Finder, Terminal, browser) on first use. Page text: live in Chrome on Wikipedia (8,800 words as a card; "does this page say what belugas eat?" read the diet part and answered, "find Arctic" read that sentence). Safari not yet checked live (the screen locked during the test) |
| "Edit this to be nicer" | Built | Part of "this": the Brain writes the new text and code types it over the selection or the box (⌘Z undoes it) |
| App targets: "open this in VS Code", "write this in Claude Code", "send this to Slack" | Built | The Brain names the app; code opens it and brings it to the front, then opens the files or text, or types (and sends). If no text box takes the text, it is copied. "Claude Code" means the Claude app. Not yet checked on a Mac |
| Go: "open Chrome", "go to google.com", "search for flights to Cyprus", "open a new tab" | Built | Through the Brain's `go` tool. Links and searches use the default browser. A new tab needs Accessibility (⌘T). Learn demo: search. Not yet checked on a Mac |
| "A bit more": add to or change a recent note or typed text | Built | Code logs every copy and typing for 10 minutes and gives the Brain only the last one. A copy counts while the clipboard still holds it; typed text is selected back (same app) and replaced. Not yet checked on a Mac |
| Return only when the user says send / post / submit / enter | Built | Code check on the user's words, whatever the Brain wrote (2026-12-14 live bug: "Yeah, do it." sent a message). Unit-tested |
| "Clear it" empties the focused box; "edit that" means the box, not the clipboard | Built | Probe on this Mac: 10/10 each; not yet tried live (Dave was at the Mac) |
| Edit the focused text box | Built | Part of "this": "make this nicer" in a box with no selection selects all (Accessibility, else ⌘A) and types the new text. Not yet checked on a Mac |

## Beluga window and Learn

| Feature | Status | Notes |
| --- | --- | --- |
| One Beluga window with Settings, Models, History and Learn tabs; the menu items open their tab | Built | Not yet checked on a Mac |
| Learn tab "Try it here" box: select text and say "make this nicer", or click in it and say "write this…" | Built | The edit, type and "a bit more" demos use it live. Not yet checked on a Mac |
| Learn tab: each feature with an example line and "Demo it!"; "Demo all" (Stop while playing) | Built | Beluga announces each demo, a second voice of the other gender says the line, Beluga hears it with its real listening model and answers live with your settings. Demo turns stay out of History; demo timers are removed. "Demo all" ran end to end on this Mac (2026-12-14, `--demo-test`, screen locked): question, follow-up, facts, timer and cancel, "Remind me to call Sam" → "When?" → 18:00, copy, write and copy, clean up, search, joke and stop all right. The edit, type and "a bit more" demos need the "Try it here" box focused, so check them by hand |

## Lookups and long text

| Feature | Status | Notes |
| --- | --- | --- |
| Situation line each turn: time, front app and window, selection, timers | Working | Dave, 2026-12-14: saves lookups ("how long is left", "what time is it"). Live A/B on this Mac: on 28 of 30 turns right, off 18 of 30, no slower (0.34 s against 0.36 s to first words) |
| Several steps in one turn ("copy this, make it capitals, type it back") | Built | The Brain adds `"more":true` to a tool line, gets the result, and writes the next one (up to 4); `{"t":"read","s":"clip"}` reads the clipboard. Not yet checked on a Mac |
| History search: "What was I saying about blueberries?" | Built | Code searches History (500 turns) and the Brain answers from the hits; the Brain can also search with a `history` line (never for facts; a web search is the `go` tool). 🧠 shows while it looks. Not yet checked on a Mac |
| Long text as cards (blobs): the Brain sees a one-line card and reads only slices (search words, start, end) | Built (clipboard) | A long clipboard becomes a card when you mention the clipboard; long "this" text (selection, box, files, terminal) does too |
| "Read me all of it" straight to the voice | Built | The Brain writes `{"t":"say","b":1}` and code sends the card's words to the voice; they never pass through the Brain. Not yet checked on a Mac |
| Chunked summary of very long text, kept for follow-ups | Planned | |
| History as a live log: every step of each turn (pauses, emoji, decisions, code's notes, Brain tool lines used or ignored, actions, timings) | Built | "Now" shows the turn in progress; recent turns show their steps open. Not yet checked on a Mac |
| Text cards and files in History as chips | Built | A file chip shows the file in Finder; a text chip opens the text (saved in `Beluga/history-texts/`) and has Copy. Clear all deletes the saved texts. Not yet checked on a Mac |

