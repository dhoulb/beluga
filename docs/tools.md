# Beluga's tools

Every tool the Brain can use: its shape, what code checks, and the fixed line Beluga says when the tool fails. **Keep this file true.** When you add, change or drop a tool, change it here in the same commit, as for `docs/feature-map.md`.

Status words: **Now** is in the code today (`ToolPrompts.block` in `SystemPrompts.swift`, run by `runBrainTool` in `ConversationEngine.swift`). **Proposed** is the design under discussion (Dave, 2026-12-14) and not built yet.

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
- Typing goes through Beluga's input method only, and every write is read back. No keystroke typing, no paste, no fallback (Dave, 2026-12-14; see `docs/accessibility-and-what-this-means.md`).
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
| `send` | `box` or `cursor` (whichever the Brain names in `"into"`, `cursor` by default), then return | As `cursor`, and the words say send; never in a terminal | As `cursor`, plus "I didn't press send." when the words didn't say it |
| `app` | Opens `"a"` (an app name), then types into its focused box | App found, then as `cursor` | "I couldn't find VS Code." · "I couldn't open VS Code." · as `cursor` |

Multi-line text: typed with its line breaks, then read back. Open question for Dave: if a break went missing, undo and type it as one paragraph, or fail.

### Text examples

| The user says | Tool line |
| --- | --- |
| "Copy buy milk and eggs" | `{"t":"text","from":"words","w":"Buy milk and eggs","to":"clip"}` |
| "Copy that" (after an answer) | `{"t":"text","from":"last","to":"clip"}` |
| "Type see you at six" | `{"t":"text","from":"words","w":"See you at six.","to":"cursor"}` |
| "Send crack on" | `{"t":"text","from":"words","w":"Crack on.","to":"send"}` |
| "Send this" (a draft in the box) | `{"t":"keys","k":["return"]}` |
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

## Open questions

1. Line breaks that go missing when typed: undo and type one paragraph, or fail?
2. "Send this" with nothing after it: press return on the draft in the box (as above), or ask?
3. Should `screen` also cover "this conversation" in a chat app, read as the last few messages?
