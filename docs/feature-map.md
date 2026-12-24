# Beluga feature map

The intended features of Beluga, and the status of each. Keep this file true: when a feature is added, changed or dropped, update this file in the same commit.

Status values: **Working** (checked on a Mac), **Built** (compiles and unit tests pass, not yet checked by real use), **Stub** (shows in the UI, does nothing yet), **Planned** (agreed, no code yet).

Last checked: 2026-12-23. The app builds and all 212 unit tests pass. The Models window, Settings and the notch overlay were checked with `--snapshot`. A real spoken conversation has not been tested yet.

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
| "Respond automatically" | Built | On each micro pause (0.4 s) the Brain gets the words and "<pause 0.4s>", and waits (👀) or answers; while words wait for an answer, again at 2, 5, 10, 20, 40 s of silence, then every minute, each with the silence so far ("<pause 10s>"). It matches the user's pace ("a slow conversation"). Probe on this Mac: questions and finished thoughts answer at 0.4 s; "I was thinking we could maybe go to the beach this weekend" after "let's have a slow conversation" waited to 2, 10 and 20 s; a cut-off "I was thinking we could…" waits for more words however long the silence. Silence never ends a turn by itself. No emotion model (removed 2026-12-14: the Brain decides faster and better). Not yet checked on a Mac |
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
| Brain pause check on each short pause | Built | "Respond automatically" on only. A wait (`"kind":"wait"` and an emoji) or the answer |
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
| Test set of pauses for the Brain | Built | Part of the golden suite (`app/eval/golden-app.ts`): half-said sentences with `<pause 2s>` must wait, finished ones must not |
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
| LiteRT GPU runner: Gemma 4 E4B and E2B, with Install and Download | Built | Dave, 2026-12-23. Install, start and grammar replies checked on a Mac in a throwaway folder; not yet used in a real conversation. Timed on Dave's Mac with E4B and a prompt of about 8,600 tokens, against llama.cpp: reads it in 6.6 s against 7.2 s, writes 66 tokens a second against 57, about 18% less chip energy per token written. Picks tools a little less well: E4B got 451 of 494 golden turns right with 17 harmful replies, against 462 and 11 (2026-12-24); E2B 279 with 98, so not recommended yet |
| LiteRT Neural Engine runner: Gemma 4 E2B only | Built | Dave, 2026-12-23. Needs macOS 27; on an older Mac the Models window says so. On macOS 27.3.1 (2026-12-24), with Beluga's full prompt, it answered 6 of 6 test turns: follow-up questions, a timer, and a turn after a dropped request. Reads the prompt in about 11 s once, then first words in 0.1 to 1.2 s. Golden suite: 303 of 494 right with 89 harmful replies, against 337 and 60 for E2B on llama.cpp, so not recommended. A start can take 2.5 minutes when it compiles, which happened twice. A real conversation is not yet run. Google has published only E2B for it, and no steps for converting our own |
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

Beluga can act, not only talk. Only the Brain decides to act (Dave, 2026-12-14: code fast paths guess wrong). It gets one line about what is in front ("(Now: Mail, …)") and the words, and replies with one JSON object: the kind of reply, the tools in order, and what to say. Code does exactly that; it checks only harm that can't be undone. The tools, what each failure says and how each part works are in [tools.md](tools.md); how it should behave, turn by turn, is in [golden.md](golden.md).

The tools and prompt were replaced on 2026-12-23. "Built" below means: unit tests pass (a pretend Mac), and Gemma 4 E4B writes the right tool in the golden suite. **None of the new tools has run on real apps yet.** The old ones had (2026-12-14: copy, notes, clean up, timers, stop).

| Feature | Status | Notes |
| --- | --- | --- |
| One prompt, tested as the app uses it | Built | Made from `app/eval` (`BrainPrompt.swift`). The golden suite has 494 turns, 64 of them as the app sends them. On Dave's Mac with the app's model, 2026-12-23: 462 of 494 right, 142 of the 152 main turns (118 on 2026-12-22), 11 harmful misses |
| Copy: "copy this", "copy all of that", "copy your last answer", "copy just the booking code" | Built | The Brain says where the text is and code copies it word for word; only new or changed words go through the Brain |
| Dictation: "copy this…", "take a note…", "write this…", "jot this down…" | Built | Notch shows ✍️. Questions in the note do not end it. Ends on an end phrase ("done", "that's it"), the hotkey, Stop listening, or its own silence (2 s if the note looks finished, else 4 s) |
| Type at the cursor, over the selection, in place of the box, or after its text | Built | Accessibility insert (Chrome and Electron apps have theirs switched on first), else typed as keystrokes; never pastes. Only into the app the user is in or named; never into password boxes or while the screen is locked. Read back after. Asks for Accessibility on first use |
| Typing through an input method, like Apple Dictation | Planned | Dave, 2026-12-14. Research in [focus.md](focus.md) |
| Named boxes: "write Lunch in the subject box" | Built | The whole label must match ("name" is not "First name"). A box that is not there stops the tool and the Brain asks; it never types somewhere else (Dave, 2026-12-23: the wrong box is the worst mistake) |
| Change text: "make this nicer", "translate my clipboard into French and type it" | Built | A separate call with no tools changes the text (up to 30,000 characters in place) |
| Fill a form: "fill this in from my clipboard" | Built | The text is split into fields, every box is found first, then each is filled |
| Text to records: "make this a spreadsheet", "get the names and emails as JSON" | Built | json, csv or tsv, copied, typed or saved |
| Send: "send it", "type I'm late and send it" | Built | Presses the Send button nearest the box, else return, and checks that the box emptied. Only when the words say send, post, submit, enter or return (2026-12-14: "Yeah, do it." sent a message); never in a terminal |
| Press keys: "press enter", "select all", "undo" | Built | Fixed list of keys (no ⌘Q or ⌘W), named in the words, at most 3 a turn, 1 in a terminal |
| Go: "open Chrome", "next tab", "go to the Budget window", "go to google.com", "open the link on my clipboard" | Built | Apps, windows, tabs, boxes, files and links. Other tabs and windows need Accessibility; loading a link in the tab in front asks for Automation |
| Search: "search Wikipedia for beluga whales", "search for this" | Built | Google (default), Wikipedia, Amazon, eBay, YouTube, GitHub, Maps, DuckDuckGo |
| Hand over to an app: "open these in VS Code", "send this to Claude" | Built | The app's own Service if it has one, else opens the files or text with it, else types in its box; with no box it copies and says so |
| Read places: "what's on my clipboard?", "sum up this page", "what does my Notes window say?" | Built | Selection, box, page, window, tab, files, clipboard, a terminal's last lines. Up to 4,000 characters whole; from longer text the start and the lines that fit the question |
| Read out: "read me this page", "read me all of it" | Built | Goes straight to the voice, not through the Brain |
| Files: "save this to my desktop as plan.txt", "add this to my todo file" | Built | Home folder only. Never replaces a file: adds to the end, or makes a new one beside it |
| Several things in one turn: "copy this, make it capitals and type it back" | Built | The Brain lists the steps first, then one tool for each. A failed step stops the rest. Hard ones: 56 of 59 |
| Something not found goes back to the Brain | Built | "no box called subject. Boxes here: To, Message." It asks or tries again, at most 3 rounds |
| "A bit more", "do that again", "make it shorter" | Built | The Brain sees its own past tools and what it said in the conversation |
| Can't do: rename, move or delete files, screenshots, formatting, buying | Built | One short line that it can't. The most common harmful miss is acting when it should refuse (2 of the 152 main turns) |
| Stop listening: "stop listening", "go away now", "Beluga, off" | Built | Same as the menu's Stop listening. Code ends the turn at once on these words, then the Brain decides, so "turn off the lights" is not a stop |
| Timers, alarms and reminders: "set a timer for 5 minutes for the pasta", "remind me at 3 about my doctor's appointment", "wake me at 7" | Built | The Brain sets them; when the words give a clock time, code tells it which one is next. Shown beside the notch: every timer's time on one line ("⏰ 45s · 4m · 9m +1"); when one is added, clicked or rings, one line per timer drops down ("⏰ Pasta (9 min)"), ringing ones first in orange. Rings with a sound and an orange pulse until clicked, the hotkey, or "stop". Saved in `Beluga/timers.json`, so they survive a restart |
| "Remind me to call mom" → "When?" → "At six pm" | Built | |
| Cancel and check timers: "cancel the pasta timer", "how long is left?" | Built | The Now line lists the timers |
| When a timer rings, Beluga says a line that fits ("Pasta's done, drain it now.") | Built | The Brain gets the turn that set it and up to two turns before it, then speaks one line over the ringing. Only when no conversation runs. Does not listen for a reply yet |

## Beluga window and Learn

| Feature | Status | Notes |
| --- | --- | --- |
| One Beluga window with Settings, Models, History and Learn tabs; the menu items open their tab | Built | Not yet checked on a Mac |
| Learn tab "Try it here" box: select text and say "make this nicer", or click in it and say "write this…" | Built | The edit, type and "a bit more" demos use it live. Not yet checked on a Mac |
| Learn tab: each feature with an example line and "Demo it!"; "Demo all" (Stop while playing) | Built | Beluga announces each demo, a second voice of the other gender says the line, Beluga hears it with its real listening model and answers live with your settings. Demo turns stay out of History; demo timers are removed. "Demo all" ran end to end on this Mac (2026-12-14, `--demo-test`, screen locked): question, follow-up, facts, timer and cancel, "Remind me to call Sam" → "When?" → 18:00, copy, write and copy, clean up, search, joke and stop all right. The edit, type and "a bit more" demos need the "Try it here" box focused, so check them by hand |

## Lookups and long text

| Feature | Status | Notes |
| --- | --- | --- |
| Now line each turn: front app and window, cursor, selection, clipboard size, timers, time | Built | Dave, 2026-12-14: saves lookups ("how long is left", "what time is it"). The first version, live on this Mac: on 28 of 30 turns right, off 18 of 30, no slower. New wording 2026-12-23, with what Beluga just said and the open app the words name |
| History search: "What was I saying about blueberries?" | Built | The Brain searches History (500 turns) with its `history` tool, never for facts, and answers from the hits. 🧠 shows while it looks. Not yet checked on a Mac |
| Chunked summary of very long text, kept for follow-ups | Planned | |
| History as a live log: every step of each turn (pauses, emoji, decisions, what the Brain wrote, what it looked up, actions, timings) | Built | "Now" shows the turn in progress; recent turns show their steps open. Not yet checked on a Mac |
| Text cards and files in History as chips | Built | A file chip shows the file in Finder; a text chip opens the text (saved in `Beluga/history-texts/`) and has Copy. Clear all deletes the saved texts. Not yet checked on a Mac |

