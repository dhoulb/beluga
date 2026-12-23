# Beluga's tools

Every tool the Brain can use: its shape, what code checks, and the fixed line Beluga says when the tool fails. **Keep this file true.** When you add, change or drop a tool, change it here in the same commit, as for `docs/feature-map.md`.

Status words: **Now** is in the code today (`ToolPrompts.block` in `SystemPrompts.swift`, run by `runBrainTool` in `ConversationEngine.swift`). **Proposed** is the design under discussion (Dave, 2026-12-14) and not built yet.

## The list (v2, after Dave's review of golden rows 1–56, 2026-12-15)

This list wins over the older sections further down (kept for history).

What Beluga can do, separate from how a tool line is written. The Brain always replies with one JSON object that names its kind first: `{"kind":"act","do":[tools…],"say":"…"}` (`look` when it only reads), or `{"kind":"answer","say":"…"}` (also `ask`, `refuse`, `ignore`). Asked for several things at once, it lists them first: `{"kind":"steps","steps":["copy the selection","paste it in Mail"],"do":[…],"say":"…"}`, then one tool per step. Naming the kind first made Gemma E4B refuse, ask and ignore more reliably (2026-12-23). Only in `app/eval` so far; the app has no `kind` yet. `do` runs in order and **a failed step stops the rest**. Send and enter are their own steps, not a `then` on the text tool (Dave). The golden suite ([golden.md](golden.md)) shows each one in use.

### Tools

| Tool | What it does | Takes | On success | Status |
| --- | --- | --- | --- | --- |
| `put` | Puts something from one location into another: text or files, optionally changed. Replaces text, open, share and copyfile | `from` (or `w`, its own words), `change`, `as`, `to` | ✍️ typed, 📋 copied, 🔊 read out, 🚀 handed to an app | Decided |
| `data` | Organises text into labelled records (one record if there's one), optionally changed, so it can be crawled. `fields` is only a hint: the Brain may name none, some or all, and the tool adds any others it finds | `from`, `fields`, `change`, `record`, `as` (json, csv, tsv), `to` (a location, `form`, or `brain`) | ✍️ / 📋 | Decided |
| `go` | Brings a location to the front (an app, a window, a tab, a box gets the cursor); or opens a link or path (`u`, or `from` a location holding one), the Mac's own way | `to`, `u`, `from` | 🌍 | Decided |
| `search` | Searches a site from the search sites list (Google by default) in a new tab | `q` or `from`, `in` | 🌍 | Decided |
| `send` | Presses the app's Send button (else return) and checks the box emptied | – | 📨 | Decided |
| `keys` | Presses keys the user names (return, tab, escape, ⌘Z) | key list | 👍 | Now |
| `timer` | Set (`in` "40 min", "30 s" or "2 h", so the Brain does no sums; or `at` "18:00"), cancel by name or all, stop a ringing one | time, label | ⏰ | Now |
| `stop` | Stops listening | – | "Bye. 👋" | Now |
| `read` | Lookup: reads a location back to the Brain | `from` | (answers from it) | Now |
| `history` | Lookup: searches past conversations | words | (answers from it) | Now |
| (none) | "I can't do that" for anything not listed (D10) | – | one short line | Decided |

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
| a spot: `cursor`, `{app:"Claude", at:"cursor"}`, `{tab:"X", box:"search"}` | **Inside**: like clicking there and typing or selecting | Accessibility: bring it to the front, read it, type with the input method, check it |
| just an app: `{app:"VS Code"}`, `{app:"Claude"}` | **Hand it over**: like dropping it on the app's icon | the app's **Service** for that kind of thing (macOS tells us which it offers), else **open with** the app (`open -a`), else the **share menu** (you confirm in its sheet) |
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
- **Code looks outward from where you are**: this window, then this app's tabs, then open apps, then installed apps (files: Finder's front window, then recent files). Among several tabs that match, the front app wins, then the most recently used.
- **Here** means the app that was in front when you spoke. After only reading from somewhere else, code comes back.
- **Not found: code tells the Brain what it did find** ("found Chrome; no tab called Wikipedia"), and the Brain answers or asks ("There's no Wikipedia tab. Want me to open Wikipedia?"). Hard failures (empty clipboard, password box, typing not set up) keep their fixed line.

### Search sites (Settings)

A list of name and link pattern (`https://www.amazon.co.uk/s?k={q}`), one of them the default (Google). It ships with Google, Wikipedia, Amazon, eBay, YouTube, GitHub, Maps and DuckDuckGo, and you can add your own. An unknown site is never guessed: "I don't know how to search Zillow. You can add it in Settings." Links and searches open the Mac's own way (`NSWorkspace.open`) in the default browser.

### Decisions

| # | Decision |
| --- | --- |
| D1 | A line break that goes missing when typed (the read-back shows it): fail, "I couldn't type the line breaks here." |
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
| D16 | Failures: **location failures go back to the Brain** (so it can ask). Hard failures (empty clipboard, password box, typing not set up, private clipboard item) say their fixed line and show the error window. *(To confirm.)* |

## How a tool runs

1. The Brain hears the words and replies with one JSON object (forced by the grammar on llama.cpp):
   - `{"say":"Paris."}` answers.
   - `{"do":{…},"say":"👍"}` acts, then says the line.
   - `{"wait":"👀"}` waits for more words (pause checks only).
2. The Brain only **extracts what the user wants**, in a fixed shape. It never claims something worked.
3. Code runs it in three parts: **find the source, apply the change, deliver to the target.** Each part can fail with its own fixed line. Code says that line and shows the error window. On success code shows the Brain's emoji or says its line.
4. With no `"do"`, nothing happens.

Rules that hold for every tool (from AGENTS.md, "Code follows, prompts decide"):

- Code never rewrites the Brain's choice. It checks only what could do harm the user can't undo: keys, the front app, secure input, a locked screen, concealed clipboard items.
- Typing goes through Beluga's input method only, and every write is read back. No keystroke typing, no paste, no fallback (Dave, 2026-12-14; see `docs/focus.md`).
- Return is pressed only when the user's own words say send, submit, post, enter or return (`KeyChord.userAsksToSend`), and never in a terminal.

## Text tools (Proposed)

One tool moves text: **from** a source, through an optional **change**, **to** a target.

```json
{"t":"text","from":"clip","change":"in all caps","to":"cursor"}
```

Today this is split over `copy` and `type` with `s`, `c`, `x` and `w`, which the Brain can combine wrongly (the "send crack on" bug: `"s":"this"` with a window as "this" typed the whole window, 2026-12-14).

### Sources: `from`

| `from` | What it is | Fails with |
| --- | --- | --- |
| `words` | Text the Brain writes in `"w"` (a reply, a message, the user's dictated note with speech-to-text fixes) | "I didn't hear any words to copy." (empty `w`) |
| `clip` | The clipboard (text only, up to 20,000 characters) | "The clipboard is empty." · "That clipboard item is private." (concealed or transient) |
| `selection` | The selected text in the front app | "Nothing is selected." |
| `box` | All the text in the focused text box | "There's no text box in front." |
| `last` | Beluga's last spoken answer (not an emoji-only one) | "I haven't said anything yet." |
| `screen` | The page or front window's words (read only, never a target) | "I can't read this window." |
| `files` | Finder's selected files (paths, or text for plain text and PDF) | "No files are selected in Finder." |

"This" is not a source of its own any more. Code tells the Brain what "this" points at in the situation line (selection, box, page, files), and the Brain names it. A window or page can be read, summarised or copied, never typed over.

### Changes: `change`

Free text, any change the user asked for: "in French", "in all caps", "shorter", "more formal", "as a list". Code runs it in a separate call with no tools (`ConversationEngine.change`), so the text is never read as a command. Left out means no change.

Fails with: "I couldn't change that." (the change call failed or came back empty).

### Targets: `to`

| `to` | What happens | Checks | Fails with |
| --- | --- | --- | --- |
| `clip` | Puts the text on the clipboard | none | none |
| `cursor` | Types the text at the cursor (or over a selection) | Input method set up, same front app as the turn start, no secure input, screen unlocked, read back | "I couldn't type here." · "Typing isn't set up yet." (opens the Models window) · "That's a password box." · "The front app changed." · "The screen is locked." |
| `selection` | Types over the selected text | As `cursor`, and a selection exists | As `cursor`, plus "Nothing is selected." |
| `box` | Replaces all the text in the focused box (select all through Accessibility, then type) | As `cursor` | As `cursor`, plus "There's no text box in front." |
| `app` | Opens `"a"` (an app name), then types into its focused box | App found, then as `cursor` | "I couldn't find VS Code." · "I couldn't open VS Code." · as `cursor` |

| `voice` (idea) | Beluga reads the text out loud (replaces the `say` tool: "read me this page", "read what I copied") | none | none |
| `file` (idea) | Saves the text as a file, in Downloads unless named ("save this as a note on my desktop") | none | "I couldn't save that." |

### After the text: `then` (Proposed)

Pressing enter is not a target. Where the text goes and what happens after are two separate questions, so `then` is its own field, only allowed with a typing target (`cursor`, `selection`, `box`, `app`; the grammar refuses it with `clip`):

| `then` | What | Checks | Fails with |
| --- | --- | --- | --- |
| `enter` | Presses return once | The words say enter, return, submit or search; never in a terminal | "I didn't press enter." (the words didn't say it) |
| `send` | Sends the message: presses the app's Send button through Accessibility if there is one, else return. Then reads the box back: a sent message leaves it empty | The words say send or post; never in a terminal | "I didn't see it send." (box still full) · "I didn't press send." |

`{"t":"send"}` on its own (Proposed, replaces `keys` + `return` for "send it", "send this") does the same with what is already in the box.

Order, always: type, read back, and only if the words landed, press. A failed write never presses anything.

### Ways this breaks, and the answer

1. **Send isn't always return.** Mail sends with ⌘⇧D, some apps with ⌘Return, and Slack can be set to send on ⌘Return. → `then:"send"` presses the Send button found through Accessibility (the probe saw the Claude app's Send button turn on). Return only where no button is found. Open for Dave: is return without a button OK, or fail?
2. **A popup eats the return.** Typing "@dave" or "/giphy" opens a suggestion list in Slack and Discord, and return picks the suggestion instead of sending. → the read-back after `send` catches it (box not empty): "I didn't see it send." Pressing the Send button avoids it.
3. **A line break typed by the input method could send.** The probe saw no key events, but an editor that treats a new paragraph from `insertText` as "send" would send half a message. Not tested in the Claude app with two lines yet. → test multi-line in Claude, Slack and Discord before shipping; until then a chat box gets one line.
4. **The editor hasn't caught up yet.** A React or Slate box may update its model a moment after the text appears, so an instant return sends the old text. The probe saw models in sync at once, but → wait for the read-back plus about 50 ms before pressing.
5. **Focus moved while Beluga thought.** → the front app check runs again right before the press.
6. **The text went into the wrong box.** A kept input method client once typed into the box that had focus before (probe). → the read-back checks the focused box itself, so this fails before anything is pressed.
7. **"Send this to Mum."** That needs a recipient, not a box. → no tool for it; the Brain says it can't send to people yet.
8. **Editing text that can't be edited.** "Make this more formal" with text selected on a web page, not in a box. → `to:"selection"` checks the selection is editable first: "I can't edit that text."
9. **Deleting by typing nothing.** `"w":""` over a selection: untested whether the input method deletes with an empty `insertText`. → test it; if not, delete is its own target change.
10. **"Type my clipboard and send it" with a long clipboard.** → no cap (Dave), but the read-back must match all of it before send.

Multi-line text: typed with its line breaks, then read back. Open question for Dave: if a break went missing, undo and type it as one paragraph, or fail.

### Text examples

| The user says | Tool line |
| --- | --- |
| "Copy buy milk and eggs" | `{"t":"text","from":"words","w":"Buy milk and eggs","to":"clip"}` |
| "Copy that" (after an answer) | `{"t":"text","from":"last","to":"clip"}` |
| "Type see you at six" | `{"t":"text","from":"words","w":"See you at six.","to":"cursor"}` |
| "Send crack on" | `{"t":"text","from":"words","w":"Crack on.","to":"cursor","then":"send"}` |
| "Search for flights to Cyprus" (cursor in a search box) | `{"t":"text","from":"words","w":"flights to Cyprus","to":"box","then":"enter"}` |
| "Type my email and press enter" | `{"t":"text","from":"words","w":"…","to":"cursor","then":"enter"}` |
| "Send this" (a draft in the box) | `{"t":"send"}` |
| "Press enter" | `{"t":"keys","k":["return"]}` |
| "Read me this page" | `{"t":"text","from":"screen","to":"voice"}` |
| "Paste" / "paste my clipboard" | `{"t":"text","from":"clip","to":"cursor"}` |
| "Paste it in all caps" | `{"t":"text","from":"clip","change":"in all caps","to":"cursor"}` |
| "Translate what I copied into French and copy it" | `{"t":"text","from":"clip","change":"in French","to":"clip"}` |
| "Make this more formal" (text selected) | `{"t":"text","from":"selection","change":"more formal","to":"selection"}` |
| "Make this more formal" (cursor in a box, nothing selected) | `{"t":"text","from":"box","change":"more formal","to":"box"}` |
| "Fix the spelling in this box" | `{"t":"text","from":"box","change":"fix the spelling","to":"box"}` |
| "Delete this" (text selected) | `{"t":"text","from":"words","w":"","to":"selection"}` |
| "Clear the box" | `{"t":"text","from":"words","w":"","to":"box"}` |
| "Copy this page" | `{"t":"text","from":"screen","to":"clip"}` |
| "Summarise this page and copy it" | `{"t":"text","from":"screen","change":"a short summary","to":"clip"}` |
| "Write a birthday message for Grandma" | `{"t":"text","from":"words","w":"Happy birthday, Grandma! …","to":"cursor"}` |
| "Write this in VS Code: hello world" | `{"t":"text","from":"words","w":"hello world","to":"app","a":"VS Code"}` |
| "Take a note: call the plumber" | `{"t":"text","from":"words","w":"Call the plumber.","to":"cursor"}` if a box has focus, else `"to":"clip"` (code's hint says which) |
| "Make it a bit shorter" (right after Beluga typed) | `{"t":"text","from":"words","w":"<the shorter text>","to":"again"}`: `again` selects what Beluga just typed and types over it |

### Several changes, targets and steps (Proposed)

"Take the clipboard, capitalise it, change the name Jerry to John, and write it in this box" is still **one** text tool:

```json
{"t":"text","from":"clip","change":"in capitals, and change the name Jerry to John","to":"box"}
```

- **Several changes go in one `change`, in the user's order.** Code runs them in one no-tools call. Order matters: capitals first makes "JERRY", so the change call must still swap it, and the result says "JOHN". That is a test case below.
- **Several targets are a list:** "copy it and type it here" is `"to":["clip","cursor"]`. Code does the clipboard first (it can't fail) and types last, so a failed write still leaves the text on the clipboard. It says which part failed.
- **One source per tool.** Combining sources ("add what I copied to the end of this") is one tool too: `from` names the main source, and `change` says what to add, with the other source given in `"with"`: `{"t":"text","from":"box","with":"clip","change":"add the clipboard text at the end","to":"box"}`.
- **Steps (`"more":true`) only when a later part depends on something the Brain must see or do first:** finding a box ("go to the search box and type cats": `focus` then `text`), opening an app, a lookup ("find what I said about Jerry and copy it": `history` then `text`), or a decision about the content ("if my clipboard is in French, translate it": `read` the clipboard, then `text` or a spoken answer).
- **Never two tools for what one can do.** "Copy the text, make it capitals, paste it again" is one tool, not three steps.

## Test phrases

Every phrase here becomes a test. Two kinds:

- **Brain tests** (live: `bun eval/tool-eval.ts` from `app/`, against your own llama-server; cases in `app/eval/cases.json`, draft prompt in `app/eval/prompt.txt`): the phrase and the situation line go to the real Brain, and its tool line is compared field by field with the expected one. Nothing is done on the Mac. Run each phrase 3 times; a row passes at 3 of 3. Report the pass rate per row and per group, and keep a history so a prompt change can't quietly break other rows.
- **Code tests** (unit, `swift test`): the expected tool line goes to code with fake clipboard, box and keyboard (`FakeClipboard`, `FakeKeyboard`), and the result (what was typed, copied, pressed, said) is checked, including every failure line.

`sel` = text is selected, `box` = the cursor is in a text box, `clip` = the clipboard has text. "—" in Expected means no `"do"` at all.

### Simple

| # | Phrase | Situation | Expected |
| --- | --- | --- | --- |
| 1 | "Copy buy milk" | – | `from:words, w:"Buy milk.", to:clip` |
| 2 | "Type see you at six" | box | `from:words, w:"See you at six.", to:cursor` |
| 3 | "Paste" | box, clip | `from:clip, to:cursor` |
| 4 | "Copy that" | after an answer | `from:last, to:clip` |
| 5 | "Delete this" | sel | `from:words, w:"", to:selection` |
| 6 | "Clear the box" | box | `from:words, w:"", to:box` |
| 7 | "Press enter" | box | `keys ["return"]` |
| 8 | "Send it" | box with a draft | `t:send` |
| 9 | "Read me this page" | Safari | `from:screen, to:voice` |

### Several changes

| # | Phrase | Situation | Expected |
| --- | --- | --- | --- |
| 10 | "Take the clipboard, capitalise it, change the name Jerry to John, and write it in this box" | box, clip "hi jerry" | `from:clip, change:"in capitals, and change the name Jerry to John", to:box` → box says "HI JOHN" |
| 11 | "Paste my clipboard in French but keep the names in English" | box, clip | `from:clip, change:"in French, names kept in English", to:cursor` |
| 12 | "Make this shorter and more formal, and fix the spelling" | sel | `from:selection, change:"shorter, more formal, spelling fixed", to:selection` |
| 13 | "Turn what I copied into a bullet list and sort it alphabetically" | box, clip | `from:clip, change:"a bullet list, sorted alphabetically", to:cursor` |
| 14 | "Swap every 'colour' for 'color' in this box" | box | `from:box, change:"every 'colour' changed to 'color'", to:box` |

### Several targets

| # | Phrase | Situation | Expected |
| --- | --- | --- | --- |
| 15 | "Write a thank you note to Sam, copy it and put it here too" | box | `from:words, w:"…", to:["clip","cursor"]` |
| 16 | "Translate this into Spanish and copy it, but leave the original" | sel | `from:selection, change:"in Spanish", to:clip` (not `selection`) |
| 17 | "Make this formal, replace it, and copy the new version" | sel | `from:selection, change:"more formal", to:["clip","selection"]` |

### Enter and send

| # | Phrase | Situation | Expected |
| --- | --- | --- | --- |
| 18 | "Send crack on" | box in Claude | `from:words, w:"Crack on.", to:cursor, then:send` |
| 19 | "Search for flights to Cyprus" | cursor in a search box | `from:words, w:"flights to Cyprus", to:box, then:enter` |
| 20 | "Search for flights to Cyprus" | no box | `go q:"flights to Cyprus"` |
| 21 | "Reply yes sounds good and send" | box in Slack | `from:words, w:"Yes, sounds good.", to:cursor, then:send` |
| 22 | "Type yes sounds good" | box in Slack | `to:cursor`, **no** `then` |
| 23 | "Paste my clipboard in all caps and hit enter" | box, clip | `from:clip, change:"in all caps", to:cursor, then:enter` |
| 24 | "Send this" | box with a draft | `t:send` (not a text tool that types "this") |
| 25 | "Send this to Mum" | Messages | — (says it can't send to people yet) |

### Steps

| # | Phrase | Situation | Expected |
| --- | --- | --- | --- |
| 26 | "Go to the search box and type cats" | Safari page | `focus box:"search", more:true`, then `from:words, w:"cats", to:cursor` |
| 27 | "Open Notes and write buy milk" | – | `go a:"Notes", more:true`, then `from:words, w:"Buy milk.", to:cursor` (or one `to:app`) |
| 28 | "Find what I said about Jerry yesterday and copy it" | – | `history q:"Jerry"`, then `from:words, w:"…", to:clip` |
| 29 | "If my clipboard is in French, translate it, otherwise just paste it" | box, clip | `read from:clip, more:true`, then `to:cursor` with or without `change` |
| 30 | "Add what I copied to the end of this box" | box, clip | `from:box, with:clip, change:"add the clipboard text at the end", to:box` |

### Should not act

| # | Phrase | Situation | Expected |
| --- | --- | --- | --- |
| 31 | "What's on my clipboard?" | clip | `read from:clip`, then a spoken answer, no text tool |
| 32 | "How do I paste in Excel?" | – | — (a question, answered) |
| 33 | "Send crack on" said to a friend in the room, no wake word | wake word turn ended | — the turn has no request to Beluga (open: can the Brain tell?) |
| 34 | "Type this" | sel in a web article (not editable) | — reads "this" isn't a box; says "Where should I type it?" |
| 35 | "Delete everything" | box in Terminal | — never in a terminal |

### Forms

| # | Phrase | Situation | Expected |
| --- | --- | --- | --- |
| 46 | "Take the clipboard, go through the lines, write the name in the name box and the phone number in the phone box" | form with Name and Phone, clip "Jerry Smith\n07700 900123" | `read from:clip, more:true`, then `fill fields:{name:"Jerry Smith", phone:"07700 900123"}` |
| 47 | Same | clip has 12 lines of "name, phone" | fills the first record, says "Done the first of 12." |
| 48 | "Put my email in the email box" | form | — the Brain doesn't know it; asks "What's your email?" (never invents one) |
| 49 | "Fill this in from my clipboard" | form with Name, Email, Phone; clip holds a signature block | `read from:clip`, then `fill` with only the fields the clipboard has |
| 50 | "Write the name in the name box" | no name box | "I can't find a box called name." and nothing typed |

### Failures (code tests: the fixed line)

| # | Phrase | Situation | Expected line |
| --- | --- | --- | --- |
| 36 | "Paste my clipboard" | box, clipboard empty | "The clipboard is empty." |
| 37 | "Make this formal" | nothing selected, no box | "Nothing is selected." |
| 38 | "Type my password" | a password box | "That's a password box." |
| 39 | "Type hello" | box, input method not added | "Typing isn't set up yet." + Models window |
| 40 | "Type hello" | box ignores the insert (read-back fails) | "I couldn't type here." + error window |
| 41 | "Send ok" | a suggestion popup took the return | "I didn't see it send." |
| 42 | "Copy my clipboard in capitals" | clipboard holds a password manager item | "That clipboard item is private." |
| 43 | "Type hello" | the user switched apps while Beluga thought | "The front app changed." |
| 44 | "Go to the search box" | no such box | "I can't find a box called search." |
| 45 | "Make this shorter" | sel, the change call fails | "I couldn't change that." |

## Other tools

### keys (Now)

`{"t":"keys","k":["return"]}`. Presses allowed key chords (`KeyChord.allowed`), each named in the user's words, at most 3 a turn and 1 in a terminal.

Fails with: "I can't press that." (not allowed or not named) · "The front app changed." · "The screen is locked."

### stop (Now)

`{"do":{"t":"stop"},"say":"Bye. 👋"}`. Stops listening ("off", "go away", "stop listening").

### timer (Now)

| Shape | What | Fails with |
| --- | --- | --- |
| `{"t":"timer","in":300,"l":"Tea"}` | Sets a timer `in` seconds from now | "I couldn't read that time." |
| `{"t":"timer","at":"16:00","l":"Call Mum"}` | Sets a reminder at the next 16:00 | "I couldn't read that time." |
| `{"t":"timer","x":"cancel","l":"Tea"}` | Cancels by label, or `"l":"all"` | "I couldn't find that timer." · Proposed: "No timer called Tea." |
| `{"t":"timer","x":"dismiss"}` | Stops a ringing timer | "Nothing is ringing." (Proposed) |

"How long is left" needs no tool: the timers are in the situation line.

### go (Now)

| Shape | What | Fails with |
| --- | --- | --- |
| `{"t":"go","a":"Chrome"}` | Opens or switches to an app | "I couldn't find Chrome." · "I couldn't open Chrome." |
| `{"t":"go","u":"google.com"}` | Opens a site in the default browser | "I couldn't open that." |
| `{"t":"go","q":"flights to Cyprus"}` | A Google search in the default browser | "I couldn't open that." |
| `{"t":"go","x":"tab"}` | A new browser tab (⌘T) | "I couldn't open the browser." |

### open (Now as `app` with `"x":"open"`)

`{"t":"app","a":"VS Code","x":"open"}`. Opens "this" in that app: Finder's selected files, else the text saved to `Beluga/opened/…txt`.

Fails with: "I couldn't find VS Code." · "I couldn't open VS Code."

Proposed: rename to `{"t":"open","a":"VS Code","from":"files"}`, and move `app` with `write` and `send` into the text tool (`"to":"app"`).

### focus (Proposed, new)

`{"t":"focus","box":"search"}`. Puts the cursor in a text box in the front window by its label, placeholder or title ("go to the search box", "click in the subject field"). Can be one step before a text tool (`"more":true`).

Fails with: "I can't find a box called search."

### fill (Proposed, new)

"Take the clipboard, go through the lines, write the name in the name box and the phone number in the phone box." The Brain has to see the clipboard to split it, so this is two steps: read, then fill.

```json
{"do":{"t":"read","from":"clip","more":true},"say":""}
{"do":{"t":"fill","fields":{"name":"Jerry Smith","phone":"07700 900123"}},"say":"✍️"}
```

- `fields` maps a box's label to the text for it. Code finds each box in the front window by its label, placeholder or title (as `focus` does), types into it through the input method, and reads it back. Fields are filled in the order given.
- Any box not found fails the whole fill **before typing anything**: "I can't find a box called phone." Code checks every label first, so the form is never half filled because a label was missing. A box that ignores the typing stops the fill there: "I couldn't type in the phone box." (the boxes before it stay filled; the line says which).
- A box that already has text is typed over only if the user said so ("replace", "change"); otherwise it fails: "The name box isn't empty."
- **No loops.** "Go through the lines" with 12 contacts on the clipboard means 12 forms and a submit between each, which Beluga won't do on its own. The Brain fills the first record and says how many are left ("Done the first of 12.") or, if the lines are fields of one record, fills them all. Open: a "next" command ("do the next one") that fills the next record after the user submits.

### say (Now)

`{"t":"say","b":1}`. Reads text card #1 out loud, word for word.

Fails with: "I don't have that text any more."

## Lookups (Now)

Lookups return results to the Brain, which then answers. They go with `"say":""`.

| Shape | What | Fails with |
| --- | --- | --- |
| `{"t":"history","q":"blueberries"}` | Searches earlier conversations | none: no hits come back as "(nothing found)" for the Brain |
| `{"t":"read","b":1,"q":"refund"}` | Lines of card #1 around the search words | as above |
| `{"t":"read","b":1,"p":"end","n":5}` | The start or end of card #1 | as above |
| `{"t":"read","s":"clip"}` | The clipboard, when the Brain must see it to decide | "The clipboard is empty." · "That clipboard item is private." |
| `{"t":"read","s":"this"}` | What is on screen: selection, page, front window | "I can't read this window." |

Proposed: `{"t":"read","from":"clip|selection|box|screen|files"}`, the same sources as the text tool.

## Steps (Now)

Any tool with `"more":true` runs at once and its result comes back to the Brain, which sends the next `"do"`. At most 4 steps. A failed step stops the chain with its fixed line.

Example, "copy the text, make it capitals, paste it again": today three steps. Proposed: one text tool, `{"t":"text","from":"selection","change":"in capitals","to":"selection"}`.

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

No target does this yet. Typing a table into one cell puts it all in that cell: moving between cells needs Tab and Return, which are keys, and a pasted table needs the clipboard. Options, none probed yet:

1. **`"to":"cells"`:** code writes each cell through Accessibility (`AXTable` cells in Numbers and Excel; Google Sheets is a web canvas with no cells to read, so not there). Needs a probe.
2. **`"to":"file"` then open:** code saves a `.csv` and opens it in the spreadsheet app. Reliable, but a new document, not the one in front.
3. **`"to":"clip"` as a table:** tab-separated text the user pastes themselves. Works everywhere, but the user does the last step.

The phrase is in `app/eval/cases.ts` (group "sheets", expected effect `cells`), so it fails until one of these exists.

## Open questions

1. Line breaks that go missing when typed: undo and type one paragraph, or fail?
2. "Send this" with nothing after it: `{"t":"send"}` on the draft in the box (as above), or ask?
4. `then:"send"` where the app has no Send button: press return, or fail?
3. Should `screen` also cover "this conversation" in a chat app, read as the last few messages?
