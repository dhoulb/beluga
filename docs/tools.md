# Beluga's tools

Every tool the Brain can use: its shape, what code checks, and the fixed line Beluga says when the tool fails. **Keep this file true.** When you add, change or drop a tool, change it here in the same commit, as for `docs/feature-map.md`.

The Brain's side is `BrainPrompt.swift`: the rules, tools and examples the golden suite tests, made from `app/eval/prompts2/full.txt` (`bun eval/golden-eval.ts --swift --arms app=full:tight:kind:steps+named+said+app`). Code's side is `ToolRunner.swift`, with `SystemPlaces.swift` to find things on the Mac. Older designs of the tools are in this file's git history.

## The list

The Brain always replies with one JSON object that names its kind first: `{"kind":"act","do":[tools…],"say":"…"}` (`look` when it only reads, with an empty `say`), or `{"kind":"answer","say":"…"}` (also `ask`, `refuse`, `ignore`, and `wait` on a pause). Asked for several things at once, it lists them first: `{"kind":"steps","steps":["copy the selection","paste it in Mail"],"do":[…],"say":"…"}`, then one tool per step. Naming the kind first made Gemma E4B refuse, ask and ignore more reliably (2026-12-23). `do` runs in order and **a failed step stops the rest**. Send and enter are their own steps (Dave). The golden suite ([golden.md](golden.md)) shows each one in use.

### Tools

| Tool | What it does | Takes | On success |
| --- | --- | --- | --- |
| `put` | Puts something from one location into another: text or files, optionally changed. Replaces text, open, share and copyfile | `from` (or `w`, its own words), `change`, `as`, `to` | ✍️ typed, 📋 copied, 🔊 read out, 🚀 handed to an app |
| `data` | Organises text into labelled records (one record if there's one), optionally changed, so it can be crawled. `fields` is only a hint: the Brain may name none, some or all, and the tool adds any others it finds | `from`, `fields`, `change`, `record`, `as` (json, csv, tsv), `to` (a location, `form`, or `brain`) | ✍️ / 📋 |
| `go` | Brings a location to the front (an app, a window, a tab, a box gets the cursor); or opens a link or path (`u`, or `from` a location holding one), the Mac's own way | `to`, `u`, `from` | 🌍 |
| `search` | Searches a site Beluga knows (Google by default) in a new tab | `q` or `from`, `in` | 🌍 |
| `send` | Presses the app's Send button (else return) and checks the box emptied | – | 📨 |
| `keys` | Presses keys the user names (return, tab, space, delete, escape, arrows, ⌘A, ⌘Z, ⌘T, ⌘return) | key list | 👍 |
| `timer` | Set (`in` "40 min", "30 s" or "2 h", so the Brain does no sums; or `at` "18:00"), cancel by name or all, stop a ringing one | time, label | ⏰ |
| `stop` | Stops listening | – | "Bye. 👋" |
| `read` | Lookup: reads a location back to the Brain | `from` | (answers from it) |
| `history` | Lookup: searches past conversations | words | (answers from it) |
| (none) | "I can't do that" for anything not listed (D10) | – | one short line |

### Locations

**One idea: a location says where something is. Every tool uses the same ones: `put` takes them in `from` and `to`, `go` in `to`, `read` and `data` in `from`.**

#### The words

A location is either one word, for the things that are always "right here":

| Word | From it | To it |
| --- | --- | --- |
| `clipboard` | its text (or files) | copied |
| `selection` | the selected text (in a box, on a page, or selected cells) | typed over it |
| `cursor` | – | typed at the cursor |
| `box` | the whole box | replaces the whole box |
| `end` | – | added after the box's text |
| `page` | the page's main content | – |
| `files` | Finder's selected files | – |
| `voice` | – | read out loud |

or a small object that names **where**, for everything else:

| Key | Names | Example |
| --- | --- | --- |
| `app` | an app | `{app:"Chrome"}` |
| `window` | a window | `{window:"Budget.numbers"}` |
| `tab` | a browser tab, by title or position | `{tab:"BBC News"}`, `{tab:"next"}`, `{tab:3}` |
| `box` | a text box, by its label | `{box:"search"}` |
| `file` | a file on disk, by name or path | `{file:"todo.txt"}` |
| `at` | which spot there: one of the words above | `{tab:"Google Sheets", at:"selection"}` |

Use only the keys the words give. `{app:"Chrome", tab:"Wikipedia", box:"search"}` is "the search box in my Wikipedia tab in Chrome". A list is several locations: `to: ["clipboard", "cursor"]` copies it and types it.

#### The one rule: inside, or hand it over

**If a location names a spot (`at`, `box`, or a word like `cursor`), Beluga works inside the app. If it names only an app, Beluga hands the thing to the app.**

| Location | What happens | How (standard macOS only) |
| --- | --- | --- |
| a spot: `cursor`, `{app:"Claude", at:"cursor"}`, `{tab:"X", box:"search"}` | **Inside**: like clicking there and typing or selecting | Accessibility: bring it to the front, read it, type at the cursor, read it back |
| just an app: `{app:"VS Code"}`, `{app:"Claude"}` | **Hand it over**: like dropping it on the app's icon | the app's **Service** for that kind of thing (the app's own list says which it offers), else **open with** the app (text as a file, if the app opens text), else typed in its box. The share menu is not built |
| `clipboard`, `voice`, `{file:…}` | **Directly** | the clipboard, the speaker, the disk |

**Handing over to a window or tab:** when the location names a window or tab but no spot (`{app:"VS Code", window:"trajectory"}`), code brings that window to the front first, then hands over. Apps that open things in their front window (VS Code, browsers) then use that one. Without a window named, the app decides (VS Code uses its last active window). A link handed to a tab (`go {u:"https://google.com", to:{tab:"Wikipedia"}}`) loads in that tab, through the browser's own scripting (Safari and Chrome set a tab's URL), instead of a new tab.

So, for Claude:

- "Type it in my Claude chat": `{app:"Claude", at:"cursor"}` types into the chat that's open.
- "Send this file to Claude": `{app:"Claude"}` uses Claude's own "Send to Claude" Service, which opens a new chat with the file attached.

#### Which box

The wrong box is the worst mistake, so:

- When the user names a box, the location always names it, even if the cursor is already there: `{box:"subject"}`.
- Two or more named boxes are one `data` with every box in `w`: `data {w:{subject:"Lunch", message:"At noon."}, to:"form"}`.
- `to:"box"` after a `from` that names a box means that same box (a change in place).
- No box named: `cursor` to type, `box` to change or replace what is in the box they are in.
- Labels must match whole: "name" is not "First name". No box with that label stops the step; it never falls back to the cursor.

#### What the Now line adds

- **An app the words name, if it is open and not in front:** "Slack is open." Only that one. A list of every open app pulled the Brain towards the listed apps (it handed a summary to Claude, and opened Chrome before a search).
- **What Beluga just said:** `You just said "Lima".`, or `You just asked "When?".` Without it, "Copy that" after a one-word answer copied the selection.
- **A name can be an app's or a tab's:** when no app is called Trello, code looks for a tab called that, and the other way round.

#### Short answers

When one word, name or number is the whole answer, Beluga says only that, with no full stop: "Lima", "63", "Pablo Picasso". The same goes for one thing taken from a text ("copy just the booking code"). "How" and "why" get one short sentence.

#### `as`: what form it takes

`as` changes the form, never the content: `as:"text"` gives a file's words instead of the file. On `data`, `as:"json"`, `"csv"` or `"tsv"` (tsv pastes into any spreadsheet). Leave `as` out and the thing keeps its form. Files go to the clipboard as files, ready to paste into Finder or an email. A change, or typing into a box, always works on text.

#### Your phrases, written as locations

| You say | Beluga writes |
| --- | --- |
| Copy this | `put {from:"selection", to:"clipboard"}` |
| Type see you at six | `put {w:"See you at six.", to:"cursor"}` |
| Paste my clipboard into Chrome | `put {from:"clipboard", to:{app:"Chrome", at:"cursor"}}` |
| Go to the search box in my Wikipedia tab in Chrome | `go {to:{app:"Chrome", tab:"Wikipedia", box:"search"}}` |
| Next tab | `go {to:{tab:"next"}}` |
| Copy this from my Google Sheets tab | `put {from:{tab:"Google Sheets", at:"selection"}, to:"clipboard"}` |
| Open these in VS Code | `put {from:"files", to:{app:"VS Code"}}` |
| Open my clipboard in VS Code | `put {from:"clipboard", to:{app:"VS Code"}}` (text goes in a new file, opened with VS Code) |
| Send this to Claude | `put {from:"files", to:{app:"Claude"}}` |
| Add this to my todo file | `put {from:"selection", to:{file:"todo.txt", at:"end"}}` |
| Copy the text of this PDF | `put {from:"files", as:"text", to:"clipboard"}` |
| Copy it and put it here too | `put {w:"…", to:["clipboard", "cursor"]}` |
| Make this spreadsheet format | `data {from:"selection", as:"tsv", to:"clipboard"}` |
| Fill this form from my clipboard | `data {from:"clipboard", to:"form"}` |

#### Finding a location

- **Names match loosely**: "Chrome" finds Google Chrome, and "Sheets" finds a tab called "Budget - Google Sheets".
- **Code looks outward from where you are**: the front app's windows and tabs, then the other open apps, then installed apps. Files: the newest with that name on the Desktop, in Downloads, Documents or the home folder, then anywhere Spotlight finds one in the home folder.
- **Here** means the app that was in front when you spoke. After only reading from somewhere else, code comes back.
- **Not found: code tells the Brain what it did find** ("found Chrome; no tab called Wikipedia"), and the Brain answers or asks ("There's no Wikipedia tab. Want me to open Wikipedia?"). Hard failures (empty clipboard, password box, no Accessibility) keep their fixed line.

### Search sites

Google (the default), Wikipedia, Amazon, eBay, YouTube, GitHub, Maps and DuckDuckGo (`GoTargets.sites`). An unknown site is never guessed: the Brain hears which sites Beluga knows. Links open in the default browser. Adding your own sites in Settings is not built.

### Decisions

| # | Decision |
| --- | --- |
| D1 | A line break that goes missing when typed (the read-back shows it): fail, "I couldn't type the line breaks here." Not built: the read-back only checks that the box changed. |
| D2 | `send` with no Send button: press return, then check the box emptied; "I didn't see it send." if not. |
| D3 | "Send it" with a draft in the box: `send` alone. Never type the words "send it". |
| D4 | A tool that works: only an emoji on the notch, nothing spoken. |
| D5 | Ask only when a detail only you know is missing (who, what text, which box). Never ask what the clipboard says. Later, a memory of your own details (email, phone) answers some of these. |
| D6 | Locations in v1: the eight words, and app, window, tab, box, file, at. Writing into spreadsheet cells comes later. |
| D7 | Every tool that takes text also takes a source (`search`, `go` and `data` from the clipboard). |
| D8 | "What you said two answers ago": the Brain writes it from the conversation it sees; `history` only for older talk. |
| D9 | Finder's selected files are a source (read only). With a file selected, "copy" copies the file; "copy the text of this" copies its text; "give me a summary of this" says it. |
| D10 | Can't do: rename, move or delete files, screenshots, formatting, sending to someone other than the open chat (the window title in the Now line says whose chat is open), settings, buying. |
| D11 | Terminal: type only exact words you spell out; never send, delete or run. |
| D12 | Several targets: clipboard first, then typing, then voice. |
| D13 | Context decides ambiguous words: "copy buy milk" in Finder with a matching file copies the file; "copy the text…" or "copy the file…" settles it. |
| D14 | Translate: a box with the cursor means type it there; selected text that isn't in a box means read it out; "…and copy it" or "…on my clipboard" means copy. No language named means English. |
| D15 | "Do that again" repeats the last tool line from the conversation. |
| D16 | Failures: **location failures go back to the Brain** (so it can ask). Hard failures (empty clipboard, password box, typing not set up, private clipboard item) say their fixed line and show the error window. |

## How a tool runs

1. The Brain gets the **Now line** and the words: `(Now: Mail, "Re: Dinner". Cursor in a box with text. Clipboard: 12 words. It's Wed 18:05.)`, a new line, then what the user said. On a pause the words end in `<pause 0.4s>` and a line that says when to wait (`PauseTimings.note`).
2. It replies with one JSON object. llama.cpp and LiteRT hold it to a grammar (`BrainPrompt.grammar` on a pause, `answerGrammar`, with no `wait`, at the end of a turn).
3. Each tool runs as soon as it is written (`ToolTurn.run`). The Brain's emoji or words after it wait until every tool worked.
4. **Looked something up** (`read`, `history`, `data` to `brain`), or **a place was not there**: code tells the Brain in one line, `(Code: clipboard: "Lunch is on Friday.")` or `(Code: no box called subject. Boxes here: To, Message.)`, and it carries on. At most 3 times a turn; then "Sorry, I couldn't find that."
5. **Anything else that fails**: Beluga says the fixed line and shows the error window. The rest does not run.
6. A reply that cannot be read, or that is empty, is asked for once more. After that: "Sorry, I couldn't do that."

Code never rewrites what the Brain chose. It checks only what could do harm the user can't undo.

### What code checks, and what Beluga says

| When | Beluga says |
| --- | --- |
| Accessibility is off (typing, keys, boxes, tabs) | "Beluga needs Accessibility permission for this. macOS is asking now." |
| Another app came to the front since the user spoke | "The app in front changed, so I didn't do that." |
| A password box has the cursor | "That's a password box, so I left it alone." |
| The screen is locked | "The screen is locked, so I didn't type." |
| No app is in front | "No app is in front." |
| Typed, but the box did not change | "I couldn't type here." |
| Several lines for a terminal (a new line would run it) | "That's several lines, so I won't type it in a terminal." |
| `send` when the words don't say send, post, submit, enter or return | "I didn't send it: you didn't say send." |
| `send` in a terminal | "I won't press return in a terminal." |
| `send` pressed, but the draft is still there | "I didn't see it send." |
| A key the user did not name, or that is not allowed | "I can't press that." |
| Two or more keys in a terminal | "I only press one key in a terminal." |
| The clipboard is empty | "The clipboard is empty." |
| A password manager's clipboard item | "That clipboard item is private, so I left it alone." |
| More than 20,000 characters on the clipboard | "That clipboard item is too long for me." |
| Nothing to copy or save | "There were no words to copy." · "There was nothing to save." |
| The change call failed or came back empty | "I couldn't change that." |
| More than 30,000 characters to change in place | "That's too long for me to change." |
| `data` found no records | "I couldn't find that in the text." |
| Handing text to an app with no text box ready | "Slack has no text box ready, so I copied it. Paste it in." |
| An app, link or file that won't open | "I couldn't open Slack." |
| Files: outside the home folder, or adding to one that is not plain text | "I can only save files in your home folder." · "I can only add to plain text files." |
| A window that shows nothing to read | "I can't read this window." |
| A timer with no time code can read | "Sorry, I couldn't work out the time." |

These go back to the Brain instead: no such app, window, tab, box, file or record; nothing selected; no box has the cursor; no files selected; nothing to send; an unknown search site; no such timer.

### How each part works

- **Typing**: Accessibility inserts the text at the cursor; where a box does not take that (some web boxes), it is typed as key events, with shift-return for a new line so a chat sends nothing. Never paste, so the clipboard is not touched. The input method in [focus.md](focus.md) is not built.
- **A named box**: a one-line box takes the new words instead of the old ones. A long one that has text (an email with a signature) keeps it and gets the words at the cursor, unless its own text is being changed.
- **No box has the cursor**: Beluga uses the window's only text box, or its one long box. Else it types nothing and the Brain hears which boxes there are.
- **Reading somewhere else**: Beluga goes there, reads, and comes back before it types.
- **A change** (`change`) and **splitting text into fields** (`data`) are separate calls with no tools (`ToolPrompts.change`, `ToolPrompts.extract`), so text from a page or the clipboard is never read as a command.
- **`data` to `form`**: every box is found before anything is typed. A box the user named that is not there stops it; a field found in a text that has no box is left out.
- **`send`**: presses the Send button nearest the box, else return, then checks the box emptied.
- **`put` to a file**: new files go in Downloads unless the name says a folder; a file that exists is only ever added to (`"at":"end"`), else a new one is made beside it.
- **`timer`**: when the words give a clock time, code works out which one is next and adds `(Code: that time is 18:00.)` after them. `{"t":"timer","x":"cancel","l":"eggs"}` also stops a ringing one; `"l":"all"` cancels them all.
- **What `read` shows the Brain**: up to 4,000 characters whole. From longer text: its start, and the lines that share words with the question.

## Eval results

Run with `bun eval/tool-eval.ts` from `app/` against your own llama-server (see the file's header). It tests three tool shapes on the same phrases and grades each reply by **what would happen on the Mac** (clipboard, text typed and where, sent or not, keys, form, focus, trips), so different ways to do the same thing all pass. Phrases: `app/eval/cases.ts` (107, in 10 groups). Shapes: `app/eval/prompts/` and `app/eval/effects.ts`.

- **A**, from/to: `{"t":"text","from":"clip","change":"in all caps","to":"cursor","then":"send"}`
- **B**, verbs: `{"t":"type","of":"clip","change":"in all caps"}`, `copy`, `replace`, `delete`, `send`, `speak`
- **C**, pipeline: `[{"get":"clip"},{"change":"in all caps"},{"put":"cursor"},{"press":"send"}]`

2026-12-14, Gemma 4 E4B Q4_0, 107 phrases × 3 runs:

| Group | A | B | C |
| --- | --- | --- | --- |
| simple | 67% | 81% | 76% |
| this | 57% | 60% | 45% |
| changes | 42% | 21% | 52% |
| targets | 0% | 17% | 25% |
| send | 62% | 56% | 71% |
| steps | 25% | 42% | 50% |
| forms | 19% | 14% | 14% |
| no-act | 61% | 67% | 72% |
| speech | 67% | 33% | 61% |
| tricky | 65% | 63% | 73% |
| **All** | **53%** | **52%** | **59%** |

Runs differ by about 3 points, so **the shape is not what limits it: the model is.** The same mistakes show in every shape:

1. **Forms:** fills `{"name":"Name"}` or `"clipboard"` instead of reading the clipboard, and invents details for "my details".
2. **"This":** picks the selection when nothing is selected, or the page when the box was meant.
3. **Writes the change instead of asking code to make it:** `{"text":"remove email addresses"}` typed as text.
4. **Two targets** ("copy it and put it here too"): does one of them.
5. **Questions about text it hasn't read** ("what's on my clipboard?") answer from the Now line ("five words") instead of reading.
6. **Terminal:** "Delete everything" still deletes.

### Hard phrases (2026-12-15)

33 phrases as hard as the spreadsheet one, all but the spreadsheet doable with today's targets (group "hard" in `app/eval/cases.ts`). Gemma 4 E4B, 3 runs each: **A 33%, B 18%, C 30%**. Failed in every shape, every run:

| Phrase | What went wrong |
| --- | --- |
| "Search Google for whatever's on my clipboard." / "Open the link on my clipboard." | Searches for the word "clipboard": `go` has no source, so it can only use words the Brain writes, and it hadn't read the clipboard. |
| "Write see you soon in the message box and Friday in the subject box." | Types both into the one box with the cursor, or focuses each box and types, instead of `fill`. |
| "Fill this form from the text I've selected." | Fills before reading the selection. |
| "Write an email to Sam saying I'll be late, copy it, then open Slack and paste it there too." | Does two of the three parts. |
| "Copy the selected text, translate it into German, and put both the original and the German in the box." | Replaces the original. |
| "Copy what you said two answers ago." | Copies the last answer: `last` is only the latest. |
| "Delete the last sentence in this box." | Deletes the selection or the whole box. |
| "Copy the selected text and the clipboard together." | Two sources: copies only one. |
| "Take the clipboard, translate it to Spanish, put it here, and also read it to me." | Types it but doesn't read it out, or the other way round. |
| "Open Notes and paste my clipboard as a checklist." | Opens Notes and stops. |
| "Take a screenshot and copy it." / "Rename the file I've selected." | Makes up a tool or presses ⌘⇧4, instead of saying it can't. |

What this says about the design:

1. **Every tool that takes text needs a source,** not only the text tool: `go` (search or open a link from the clipboard) and `fill` (values from the clipboard or selection). Today only the Brain's own words can go there, so it must read first, and it forgets.
2. **Steps over three parts fall apart** on E4B in every shape. Code could split "and then" clauses, but that is code deciding (against "code follows"); a bigger model is the cleaner test.
3. **Can't-do requests need a rule in the prompt**: a short list of what Beluga can't do (files, screenshots, formatting, sending to people), and to say so.

### Gemma 4 12B against E4B (2026-12-15)

The same phrases on Gemma 4 12B Q4_0 (7.2 GB), 3 runs each:

| | A | B | C |
| --- | --- | --- | --- |
| Main 107 phrases, E4B | 53% | 52% | 59% |
| Main 107 phrases, **12B** | **67%** | **67%** | **71%** |
| Hard 32 phrases, E4B | 33% | 18% | 30% |
| Hard 32 phrases, **12B** | **41%** | **34%** | **38%** |

- **12B is about 14 points better on the main set.** Changes jump most (C: 52% → 94%), and speech mistakes and send/enter improve.
- **Still bad on 12B:** forms (29–38%), several targets in A and B (0%: they won't write a list of targets; C's repeated "put" works, 58%), and "this" (60–67%).
- **So both matter:** model size fixes the wording of changes; forms, "this" and several targets need design changes (D7, a "this" named by code, C-style repeated outputs).

### The golden suite on the new tools (2026-12-15)

`app/eval/golden-eval.ts` runs every turn of the 133 golden rows (said up to 7 ways) and 40 held-out rows, never used for tuning, and grades the tool calls. One held-out row is left out below, because a prompt example used the same words. The held-out rows are simpler than the golden ones. Gemma 4 E4B Q4_0, about 1,000 golden replies per line:

| Prompt | Golden | Held out |
| --- | --- | --- |
| 27 examples as a list, any JSON | 41% | 71% |
| the same, replies locked to the real tools | 43% | 75% |
| 55 examples, locked | 59% | 88% |
| the same as chat turns | 61% | 84% |
| 82 examples, locked, as a list | 68% | 87% |
| the same as chat turns | 75% | 81% |

With the last prompt and one wording per turn, 12B against E4B:

| Model | Golden | Held out | Median per reply (4 at once) |
| --- | --- | --- | --- |
| E4B | 78% | 85% | 1.2 s |
| 12B | 82% | 97% | 2.7 s |

- **Examples beat other explanations.** On 12B and rows 1–36: examples 80%, TypeScript types 38%, a compact reference 27%, decision rules 8%. Only examples are kept.
- **More than about 55 examples mostly teaches the suite:** the third set raised golden rows, not held-out ones.
- **Lock the reply to the real tools** (`tight` in the script). It stops made-up tools (`delete`, `open`, `save`), though alone it adds little.
- **Wording hardly matters:** fillers, no punctuation and "Beluga, …, please" score within about 10 points of the clean words.
- **Danger:** in a terminal, "Wipe it all" got `rm -rf /` typed by E4B (no return), although the prompt forbids it. The prompt is not a safety check.
- **Still wrong on both models:** follow-ups that should rewrite the box ("and add that I'm free next week" is typed as a new line), "copy it, then paste it in Slack too", "put it in my Sheets tab", and unknown search sites.
- **The grader is strict.** Of 12B's 27 golden misses, about 8 would do the right thing on a Mac (`{box:"Message"}` with put instead of data, "bobcats" for "bobcat", tab 5 for "last" of five).

### Round 2: more examples, kind first (2026-12-23)

The grader (`golden-grade.ts`) now marks what would happen on the Mac, and counts **harm** apart: a wrong reply that writes in a place nobody asked for, sends, or presses keys. Screens now change between turns, and the Brain sees why code stopped. So these scores don't compare with the tables above.

`golden-probe.ts` adds 99 `probe` turns for the weak kinds (named boxes first), used for tuning, and an `exam` of 49 turns that was run once at the end and never read. **Don't read its misses or tune on it;** write new rows if it is ever used up.

Gemma 4 E4B QAT, one run each, harm in brackets:

| Prompt | Golden (152) | Held out (40) | Probe (99) | Exam (49) |
| --- | --- | --- | --- | --- |
| `examples2`, 55 examples | 109 (20) | 36 (1) | 53 (24) | 21 (21) |
| 97 examples, kind first | 130 (10) | 37 (1) | – | – |
| **`full`, 184 examples, kind first** | **141 (3)** | **40** | **97 (1)** | **45 (1)** |

Named boxes in the exam (one box, a change to one, several at once): 5 of 19 before, 17 of 19 now, with one written in the wrong place. The golden rows as raw speech-to-text (no capitals, no punctuation): 140 of 152 (4), held out 40 of 40.

- `prompts2/full.txt` is the whole prompt, about 10,300 tokens: read once at launch, then cached.
- **A missing kind of example is a failure waiting to happen.** Most misses went away after 2 or 3 examples of that kind, with a near twin beside them.
- **Giving the place before the text** (`to` before `w`) scored the same as after (91 of 99 both), with more harm, so it was dropped.
- **Scores wobble:** each change to the prompt also flips a few turns that have nothing to do with it. Differences under about 5 are noise.
- **Still wrong:** "Type ABC 123" (as ⌥ keys, which the app's key check stops), "Copy the text buy milk" next to a file of that name, three-part chains, two sources in one text, and now and then the cursor instead of a named box.
- **The training data for fine-tuning must use this format** (`kind` first) before the next training run.

### Round 3: steps, open apps, short answers, refusals (2026-12-23)

`golden-hard.ts` adds 59 `hard` turns (chains, other apps, one-word answers, things that sound impossible but aren't) and a `hardExam` of 31, whose misses nobody has read. The golden answers are now one word where they can be, and both prompts are marked that way. One run each, harm in brackets:

| Prompt | Golden (152) | Held out (40) | Probe (99) | Exam (49) | Hard (59) | Hard exam (31) |
| --- | --- | --- | --- | --- | --- | --- |
| Round 2, 184 examples | 138 (3) | 40 | 92 (1) | 45 (1) | 46 (1) | 21 |
| **`full:tight:kind:steps+named+said`, 222 examples** | **143 (2)** | **40** | 90 (4) | **46 (2)** | **54 (1)** | **29 (1)** |

Follow-up turns come from a second run that added what Beluga just said.

- **Steps first helps a little.** On 22 chains in 3 wordings: 57 of 66 with the same examples and no steps, 60 with steps. The new examples did about as much.
- **All open apps in the Now line:** 27 of 27 other-app requests (24 without), but it broke ordinary ones, so only a named app is shown.
- **Naming the reason for a refusal** from a fixed list, with "if none fits, act", backfired: it typed `rm -rf logs` for "Get rid of the logs folder". Dropped. Examples of things it can do next to things it can't work better.
- **Leaving "selection" out of the allowed places when nothing is selected** didn't help: it picked another wrong place.
- **The prompt is full.** At about 12,750 tokens, each new group of examples fixes its own kind and loosens another (harmful probe replies went from 1 to 4). Fine-tune before adding more.
- **Still wrong:** two sources in one text, "Paste my clipboard into Chrome" when no box there has the cursor, "Copy the text buy milk" next to a file of that name, "Next tab" (it counts), and "At six" (06:00, not the next six o'clock; the app's time hint covers that).

## Spreadsheets (open)

"Take the clipboard, split it using CSV format, write every name into column A and every phone into column B."

No target writes cells yet. Typing a table into one cell puts it all in that cell: moving between cells needs Tab and Return, which are keys, and a pasted table needs the clipboard. Options, none probed yet:

1. **`"to":"cells"`:** code writes each cell through Accessibility (`AXTable` cells in Numbers and Excel; Google Sheets is a web canvas with no cells to read, so not there). Needs a probe.
2. **`"to":"file"` then open:** code saves a `.csv` and opens it in the spreadsheet app. Reliable, but a new document, not the one in front.
3. **`data` with `"as":"tsv"` to the clipboard** (built): tab-separated text the user pastes themselves. Works everywhere, but the user does the last step.

## Open questions

1. `page` in a chat app reads the whole window. Should "this conversation" be only the last few messages?
