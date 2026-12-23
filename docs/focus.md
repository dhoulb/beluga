# Focus: how Beluga knows what you mean

When you talk about things in the abstract ("this", "that", "the box", "the page", "what I copied", "the selection"), Beluga has to work out which real object on your Mac you mean, read it, and sometimes write to it. This doc is how it does that, and what macOS lets it read and write in each app.

What Beluga can read and do in other apps with the macOS Accessibility permission, how it decides what "this" means, and why typing is hard in Chrome and Electron apps. Facts come from Chromium's source and a probe on Dave's Mac (2026-12-14: macOS 26.6.2, Chrome 159.0.8154.58, Claude 19.9903.1; second probe the same evening: Safari, Firefox, TextEdit and five web editors). The typing code is `SystemKeyboard` in [`SystemActions.swift`](../app/Sources/Library/Tools/SystemActions.swift); finding and reading things is [`SystemPlaces.swift`](../app/Sources/Library/Tools/SystemPlaces.swift). The input method and the write plan below are not built.

## Rules

- Beluga writes with Accessibility only. No clipboard. Keys only when the user says "type" or "press" and the focus is not an editable box (Dave, 2026-12-14).
- Never type a new line as Return.
- Accessibility is one permission for all apps. What Beluga can do depends on how each app supports it.
- While the screen is locked, Accessibility shows no web content and Chrome lists no windows. Accessibility also lists only windows on the current Space: an app on another Space shows 0 windows. The app still gives its front one as `AXFocusedWindow` and `AXMainWindow`, with its tabs, so Beluga adds those (`Accessibility.windows(of:)`; Chrome, 2026-12-23).

## What "this" means

Check in this order. The first match wins. Focus wins over an old page selection.

| What Accessibility shows | "This" is | Beluga can write back |
| --- | --- | --- |
| Focus in an editable area (`AXEditableAncestor` is set) and a selection longer than 0 | The selected text | Yes: rebuild the box text with the selection replaced, write the whole `AXValue`, check |
| Focus in an editable area and only a cursor (length 0) | The whole box: `AXHighestEditableAncestor` and its `AXValue` | The whole box |
| Not in an editable area, but text is selected | The selected text, read only | No: copy it or answer about it |
| Nothing selected | The window's document: `AXDocument` (a file path in native apps, the page URL in a browser), Finder's selected files, else the page text | No |

The Brain picks which of these to use (`selection`, `box`, `page`, `files`) from the Now line; code only reads it. When it is not there, code tells the Brain, which asks and does not guess.

To check: an empty box with only a cursor may mean the text around it, not the empty box.

## Chrome and Electron (probe results)

Before reading a Chromium or Electron app, Beluga sets `AXManualAccessibility` on the app, and `AXEnhancedUserInterface` on Chromium browsers. Without this, the app shows no web content. Chrome answers -25208 to the second one, but it works. Chrome then takes 1 to 3 s to show the page, so Beluga switches a Chromium browser on as soon as it comes to the front (`Accessibility.switchOnBrowsersEarly`), and other apps on the first turn there (VS Code goes into its screen reader mode). The first turn in an app waits until a box shows, or 0.25 s after the page does, at most 1 s: 150 ms was too short for the Claude app (2026-12-23). With no `AXWebArea` a browser gives no boxes, because the one left would be the address bar. When the Mac's own focused element fails (-25204, now and then on macOS 27.3), Beluga asks the front app for it.

Tested on a page with an input, a textarea, a plain `contenteditable`, a `contenteditable` with `role="textbox"`, a ProseMirror-style box (`<p>` paragraphs), and a plain paragraph.

| Ability | Attribute | Result |
| --- | --- | --- |
| In an editable area? | `AXEditableAncestor`, `AXHighestEditableAncestor` | Yes. Set inside every box, also on the text within it. Not set on page text. With no box focused, the focused element is the page. |
| Read the whole text | `AXValue` | Yes, line breaks as `\n`. |
| Read the selection | `AXSelectedText`, `AXSelectedTextRange` | Yes: the text, and its start and length. |
| Set the selection | `AXSelectedTextRange` | Yes. Offsets match `AXValue`, across line breaks too. In a box with `<p>` paragraphs, each paragraph shifts the offset by 1: `AXValue` has a `\n` between paragraphs that the range does not count. Check with `AXStringForRange` before replacing. |
| Focus a box | `AXFocused` | Yes, it moves the real focus. |
| Write over the selection | `AXSelectedText` | **No.** Returns success, changes nothing, in all 5 boxes, also after 1 s. |
| Write the whole box | `AXValue` | **Yes** in all 5, and in the Claude app's real editor (see below). Shows after about 100 ms and keeps line breaks. |
| Read a page selection | `AXSelectedText` on the page or focused element | Yes. |
| Change a page selection | `AXSelectedTextRange`, `AXSelectedTextMarkerRange` on the page | No. Returns success, does nothing. |
| The page | `AXDocument` on the window | The page URL. |

### Finding and focusing boxes

- Find: `AXUIElementsForSearchPredicate` with `AXTextFieldSearchKey` on the page returned all 5 test boxes in under 1 ms, each with its label (`AXDescription`), placeholder, DOM class, text and `AXFrame`. A walk for elements that are their own `AXEditableAncestor` found the same 5 and no plain text.
- Choose: code lists the boxes with their labels; the Brain picks one ("the search box", "the reply box"). Skip boxes whose `AXFrame` is off screen.
- Focus: setting `AXFocused` moved the real focus 5 of 5 times. It does not bring the app to the front: activate the app first.
- Limits: only the front tab of each Chrome window is in the tree, and only windows on the current Space. Not yet measured on heavy pages (Gmail, Notion).

### Write, then check

- Compare with the exact expected text, and poll for about 300 to 500 ms: a write shows after about 100 ms, and at 0 ms all 5 boxes still read unchanged. Beluga's current check reads at once.
- "Unchanged" after the wait is reliable. Check once more before any other route, so a late write does not land twice.
- "Changed" is reliable for input and textarea, and for the Claude app's editor (its Send button turned on). Other rich editors (Lexical, Slate, Draft.js) are untested: a second read after about 500 ms catches a revert.

Claude app (read only, message box): an `AXTextArea` with DOM class `tiptap ProseMirror`. It shows the same as Chrome's boxes: `AXEditableAncestor` and `AXHighestEditableAncestor` are the box itself; `AXFocused`, `AXValue`, `AXSelectedText`, `AXSelectedTextRange` and `AXSelectedTextMarkerRange` all report settable (Chrome's boxes did too, and the `AXSelectedText` write did nothing); `AXTextOperation` is not offered; the window has `AXDocument`. Setting `AXManualAccessibility` succeeds; `AXEnhancedUserInterface` fails (-25208) and is not needed. Expect the 1-per-paragraph offset shift, as it uses `<p>` paragraphs. Writes to the real editor are not tested yet.

Claude app writes (2026-12-14, real Tiptap box, Send never pressed): an `AXValue` write showed at 100 ms, was still there at 3 s, hid the placeholder and turned the Send button from disabled to enabled, so the editor's own model took it. Two paragraphs became two real paragraphs, and setting the selection afterwards worked. Clearing with `AXValue` "" turned Send off again. `AXSelectedText` and `AXReplaceRangeWithText` did nothing.

### Undo, formatting and editors (second probe)

Test page with an input, a textarea, a plain `contenteditable` with bold and a link, and the real editors TipTap (ProseMirror), Quill, Lexical and Slate, each holding "Hello **bold** and [link]". Beluga's write: cursor after "Hello", then the whole box with " NEW" inserted.

| Box | Chrome `AXValue` | ⌘Z after it | Formatting |
| --- | --- | --- | --- |
| input, textarea | Works | **Does nothing** | None to lose |
| Plain `contenteditable` | Works | **Does nothing** | **Lost**: bold and link gone |
| TipTap (ProseMirror), also the Claude app's box | Works, the editor's model takes it | **Undoes it** (Claude app too) | **Broken**: bold runs on over the rest, the link is gone |
| Quill | Works, model takes it | Undoes it | Lost |
| Lexical (WhatsApp, Messenger) | **Ignored**: the editor puts its text back at once | – | Kept |
| Slate (Discord) | **Screen changes, the editor's model does not.** Typing a letter after it still leaves the model with the old text, so Send would send the old text. A read-back says it worked. | Does nothing | Lost on screen |

- After a write the cursor jumps to the end in an input or textarea, and to the **start** in a `contenteditable` box. Set it after the inserted text.
- Writing a child (a paragraph or a text run) instead of the whole box: success, nothing changes. There is no Accessibility route that keeps formatting in Chrome.
- Slate's silent failure is the dangerous one: Beluga would say "done" and the app would send something else. Slate cannot be told apart through Accessibility in general; Discord's box carries a `slateTextArea…` class (`AXDOMClassList`), to check.

### Plan: the right words, not formatting

Dave, 2026-12-14: losing formatting is fine; what matters is that the right words land in the box. So Beluga writes the whole box everywhere except native apps (which write over the selection and keep formatting), and guards only the words:

1. Slate boxes in Chrome and Electron (Discord): the screen changes but Send would send the old text, and a read-back cannot tell. Spot them by class (`AXDOMClassList` containing "slate", to check on Discord) and say "I can't type here".
2. Lexical boxes in Chrome and Electron ignore the write: check for about 300 ms, and say "I couldn't type here" if nothing changed.
3. Chrome moves the cursor to the start after a write: set it after Beluga's words.
4. Safari reads trailing new lines that become empty paragraphs: trim them before writing.
5. Chrome's plain boxes cannot undo the write: Beluga keeps the old text, so "undo that" writes it back.

So writing = replace the whole box: read `AXValue` and the selection, build the new text (insert at the cursor or replace the selection), write it, then check. Allow for the paragraph offset shift.

Both Chrome and Claude also list `AXReplaceRangeWithText` and `AXSelectTextWithCriteria` on every element, but neither works. Tested on the Chrome test page (input, textarea, ProseMirror box, paragraph, page): `AXReplaceRangeWithText` gave -25212, -25201, or success with nothing changed; `AXSelectTextWithCriteria` gave -25212 every time. Chromium has no handler for either.

### Clicking

- `AXPress` worked 6 of 6 on the Chrome test page: a submit button (the form submitted), a checkbox (toggled), a link, an icon button labelled only by title or `aria-label`, a div with `role="button"`, and a plain `<span>` with only `onclick`.
- Find by kind (buttons, links, checkboxes, text fields, any control) or by text (case-insensitive substring) with `AXUIElementsForSearchPredicate`, in under 1 ms. The Claude app: 2 text fields and 84 buttons in 1 ms.
- Hidden elements are left out; off-screen ones are included, so filter by `AXFrame`.
- Visible (Dave, 2026-12-14: React's hidden-but-kept content): Chrome already drops `display: none`, `visibility: hidden`, `aria-hidden` and `inert` subtrees from the tree, so React's hidden `<Activity>` content never shows up. What stays: zero-size, off-screen, scrolled out of a container, covered, and `opacity: 0`. Code keeps a match only if its `AXFrame` has size and lies inside the frame of every ancestor up to the window (this catches clipped and scrolled-out content) and on a screen. Measured (2026-12-14): `opacity: 0`, `clip-path: inset(100%)`, transparent and `pointer-events: none` buttons look exactly like visible ones: no attribute differs. A hit test (`AXUIElementCopyElementAtPosition` at the frame's centre, then up the parents) catches a covered button (it returns the cover) and off-screen and scrolled-out ones. Off-screen frames are clamped to 1 px, and a visually hidden ("sr-only") one is 1×1, so also require at least 4×4 px. `transform: scale(0)` gave a bogus frame larger than the page: drop frames bigger than the window. Never in the tree: `visibility: hidden`, `aria-hidden`, `display: none`, closed `<details>` and `<dialog>`, `hidden="until-found"`. `tabindex` and `autofocus` are not exposed: "first" means first in page order.
- A plain clickable `<span>` shows only as text, not as a control: code finds the text and presses its parent.
- Rank matches: exact label first, then nearest to the focus or selection (`AXFrame`, `AXBoundsForRange`). Ties: say the matches, do not guess.
- "Go to X" (Dave, 2026-12-14): one tool; code tries a control or link on the front page with that label first, then an app with that name. "Go to the Chrome app" makes the Brain add a hint (`"k":"app"`) that skips the page. Kind words in the request become the hint too: "the search box" or "the search input" → `"k":"input"` (text fields only, then focus), "button" → `"k":"button"`, "link" → `"k":"link"`, "checkbox" → `"k":"checkbox"`; the label is what is left ("search"). Plain page text is not a match for "go to", only controls and links. Beluga always says which one it did ("Opened the Chrome app", "Clicked Chrome on this page").
- Nearness (Dave, 2026-12-14): every search is weighted by closeness to the current selection, else the focus, else the window centre. Score = label match (exact, starts with, contains) first, then screen distance between `AXFrame` centres (`AXBoundsForRange` for a selection).
- "Send it", "submit", "send that", "post it" (Dave, 2026-12-14): from the focused box, walk up its `AXParent` chain (form, then each container) and search buttons inside each one, nearest container first, for labels like send, submit, post, reply, save, done (Claude's is "Send message"). Else the nearest such button on screen. Else Return in the focused box. Only when the user's own words say send or submit (`KeyChord.userAsksToSend`). Check after: the box emptied or the button changed, else say it did not send.
- "Write X" (Dave, 2026-12-14): write into the target box, then check. The target box: the focused editable box; else the only visible text field in the front window; else one clear main box: the visible box with the largest visible area, if it is at least twice the next one (a label saying message, reply, comment or chat also counts); else ask "Write it where?" and listen for the answer ("the search box"). Never guess between two boxes.
- "Send X": "write X", then "send it" on that box. "Write X and send it" does the same. A failed write never sends.
- "Find X" scrolls to it and focuses or highlights it, never clicks. Clicking needs "click", "tap", "open" or "go to".

### Kinds Beluga can search for

Chrome's search keys (`PredicateForSearchKey` in `browser_accessibility_cocoa.mm`), with the spoken words that pick each one. Kinds with no key are found with `AXControlSearchKey` (any control), then filtered by role.

| Spoken words | Search key, or role filter | Action |
| --- | --- | --- |
| box, input, field, search box, text box | `AXTextFieldSearchKey` | Focus |
| button | `AXButtonSearchKey` | Press |
| link | `AXLinkSearchKey` (also `AXVisitedLinkSearchKey`, `AXUnvisitedLinkSearchKey`) | Press |
| checkbox, tick box | `AXCheckBoxSearchKey` | Press (toggles) |
| switch, toggle | Control, role `AXCheckBox` subrole `AXSwitch` | Press |
| radio, option | `AXRadioGroupSearchKey`, then its `AXRadioButton` children | Press |
| tab | Control, role `AXRadioButton` subrole `AXTabButton` | Press |
| menu, dropdown, select | Control, roles `AXPopUpButton`, `AXComboBox`, `AXMenuButton` | Press (opens it) |
| menu item | Control, role `AXMenuItem` | Press |
| slider | Control, role `AXSlider` | Increment, decrement |
| heading, section, title | `AXHeadingSearchKey` (also by level) | Scroll to |
| landmark, navigation, main, sidebar | `AXLandmarkSearchKey` | Scroll to, focus |
| image, picture, icon | `AXGraphicSearchKey` | Scroll to |
| list | `AXListSearchKey` | Scroll to |
| table | `AXTableSearchKey` | Scroll to |
| tree | `AXOutlineSearchKey` | Scroll to |
| frame | `AXFrameSearchKey` | Scroll to |
| text, words | `AXStaticTextSearchKey`, `AXPlainTextSearchKey` | Scroll to (find only) |
| spelling mistake, typo | `AXMisspelledWordSearchKey` | Scroll to, select in a box |
| bold, italic, underlined | `AXBoldFontSearchKey`, `AXItalicFontSearchKey`, `AXUnderlineSearchKey` | Scroll to |
| anything | `AXAnyTypeSearchKey` | Depends on what is found |

Also offered: `AXBlockquoteSearchKey`, `AXLiveRegionSearchKey`, font, colour and style change keys, and "same type" or "different type" as the current element, for "next" and "previous". Search also takes `AXSearchText` (case-insensitive) and a direction from a start element, so "next heading" and "the button below" work. Only buttons, links, checkboxes and text fields are measured so far.

### Scrolling

- The Chrome page has no scroll actions (`AXScrollDownByPage` is not offered).
- `AXScrollToVisible` on an element works: "scroll to X" is exact.
- A scroll-wheel event posted to the system at a point in the window works (5 lines = 200 px, both ways). Posted to Chrome's process only, it does nothing. It is synthetic input, like a key, so only on "scroll up/down/left/right", and it lands on whatever is under that point.

### Back, forward and menu commands

Measured in Chrome (2026-12-14): History › Back and Forward with `AXPress` worked at once, and `AXEnabled` was right (off in a tab with no history). File › "New tab" (Chrome writes it with a small t) opened a tab and Close Tab closed it. Match titles without case. Safari not measured.

- "Go back", "go forward" (Dave, 2026-12-14): in a browser, press the app's own menu item through Accessibility (the menu bar is `AXMenuBar` on the app element; Chrome and Safari: History › Back and Forward), else the toolbar's Back or Forward button. No keys. In other apps, the nearest button labelled back, previous or prev (forward: forward, next), then a menu item named Back or Forward, else "not found".
- The same menu route works in most Mac apps, Electron apps included: "new tab", "reload", "zoom in", "close tab" are menu items. Code finds an item by title and checks it is enabled (`AXEnabled`) before pressing.
- "Go up", "go down", "scroll up", "scroll down": scrolling (below).

### Why writing fails (Chromium source)

- `accessibilityIsAttributeSettable` in `browser_accessibility_cocoa.mm` never says yes to `AXSelectedText`. Its newer path maps the write to `kReplaceSelectedText`, which the page process does not handle (`NOTREACHED` in `render_accessibility_impl.cc`).
- An `AXValue` write runs `kSetValue`. For input and textarea, Blink sets the value and sends `input` and `change` events. For `contenteditable`, it calls `setInnerText`, which replaces the box and sends no `beforeinput`.
- The correct route is the `AXTextOperation` parameterized attribute (`TextOperationReplacePreserveCase` with a text marker range). It runs a real edit with `beforeinput`, in rich boxes too. It is behind the `MacAccessibilityTextOperation` feature, off by default. Chrome can start with `--enable-features=MacAccessibilityTextOperation`; Electron apps cannot.
- Writes are async: they reach the page process later. A read-back must wait about 200 ms before it decides a write failed.

## Other apps

Measured on the same editor page (2026-12-14):

| | Write over the selection (`AXSelectedText`) | Write the whole box (`AXValue`) | ⌘Z | Lexical | Slate |
| --- | --- | --- | --- | --- | --- |
| TextEdit (native) | **Works at once, keeps formatting** | Works, loses formatting | Undoes both | – | – |
| Notes (native) | **Works at once, keeps formatting** | Works, but the whole note takes the title's style | Undoes both | – | – |
| Safari | Ignored everywhere | Works **at once** (a real edit), all 7 boxes | Undoes, input and textarea too | Works | **Garbled**: text inserted twice |
| Firefox | Input and textarea: replaces a selection; with only a cursor it inserts at the start. Rich boxes: replaces the **whole box**. Do not use. | Works after about 100 ms, all 7 boxes, models in sync | Undoes all | Works | Works |
| Chrome, Electron | Ignored | See above | See above | Ignored | Model not updated |

- Safari reads rich boxes with trailing new lines ("…link\n\n"); written back they become empty paragraphs. Trim them before writing.
- Firefox builds its Accessibility tree only after a first walk (1 to 2 s); `AXEnhancedUserInterface` fails there (-25208) and is not needed. Its search predicate finds only some rich boxes: walk for `AXTextArea` as well.
- Formatting is lost by every whole-box write. Only native `AXSelectedText` keeps it.

From research, not yet probed:

| Apps | Read and select | Write |
| --- | --- | --- |
| Native Mac apps (Messages, Xcode; Mail is not used) | Yes | Expected as TextEdit and Notes |
| VS Code | Only a hidden box around the cursor, unless screen reader mode is on | As Chromium |
| Terminal, iTerm | Scrollback can be read | Only keys |
| Canvas apps (Google Docs, Figma, games) | Little or nothing | No |
| Password fields | Hidden by design | No |

## Typing through an input method (probe, 2026-12-14)

Dave, 2026-12-14: Accessibility alone cannot type into Chrome and Electron boxes, so Beluga will type through the input method system, the same channel as Apple Dictation and Chinese or Japanese input, as long as code checks each write by reading the box back.

Prior art: screen readers (VoiceOver, NVDA, JAWS) never type for the user. Apple Dictation types through the input method system. Voice Control and Grammarly use `AXTextOperation`, which Chrome has behind a flag. Wispr Flow, Superwhisper and Talon paste through the clipboard. Dragon on Windows needs its own browser extension for web boxes.

Probe: a minimal InputMethodKit app ("Beluga Probe", `TISTypeKeyboardInputMethodWithoutModes`) whose controller never handles keys. When the probe sends it text (a distributed notification), it calls `insertText(_:replacementRange:)` on its client with `NSNotFound`, so the text goes in at the cursor or over the selection.

Setup:

- The user installs it once in `~/Library/Input Methods` and adds it in System Settings › Keyboard › Input Sources. `TISEnableInputSource` returns 0 but enables nothing: code cannot turn on an input method.
- To type, code selects it (`TISSelectInputSource`), waits for the controller's `activateServer` with the front app as client, sends the text, and selects the user's own source again. The user's typing never goes through it.

Results, single line of text, with code reading the box back:

| | Chrome | Safari | Firefox | Claude app | TextEdit |
| --- | --- | --- | --- | --- | --- |
| input, textarea | Yes | Yes | Yes | – | Yes |
| Plain `contenteditable`, TipTap, Quill | Yes | Yes | Yes | Yes (Send turned on) | – |
| Lexical (WhatsApp, Messenger) | **Yes** | Yes | Yes | – | – |
| Slate (Discord) | **Yes, model in sync** | Yes | Yes | – | – |

- The text goes in at the cursor, formatting around it is kept, the cursor ends after the text, and the editor's own model takes it. No key events reach the page (a page `keydown` counter stayed at 0), so nothing is ever sent. ⌘Z undoes it in rich editors, Safari and TextEdit, but not in Chrome's plain inputs.
- The read-back sees the text at once (0 to 30 ms).
- **Line breaks are not reliable.** `insertText` with `\n` became a paragraph in some editors, was dropped in Firefox's input and textarea, merged the lines in Quill and Lexical, and in Chrome's Lexical box a `\r` replaced the text before the cursor. `U+2028` and `U+2029` did no better. Type one line at a time; how to put a line break between them is still open (no keys, per Dave).
- **Switching on is slow and unreliable.** After `TISSelectInputSource` the app often does not call `activateServer`: about half the time it came within 30 ms, otherwise only after switching away and back, up to 4 tries and 1.6 s, and sometimes not at all. Turning off App Nap for the input method made no difference.
- **But a kept client works with no switch at all.** Once the input method has been activated in an app, `insertText` on that saved client goes into whatever box has focus in that app now, without selecting the input method again (Chrome: 5 of 6 boxes; once it went into the box that had focus before, which the read-back caught). So: activate once per app, keep the client, and insert directly; switch only for an app with no client yet, or when the read-back fails.

Decided (Dave, 2026-12-14): the setup step (add the input method in Keyboard › Input Sources) goes in the Models window. If the input method is not added, or a write fails the read-back, Beluga says "I couldn't type here" and shows the error window. No fallback: no Accessibility rewrite, no clipboard.

Open: keep one client per app in the input method; line breaks; secure fields (macOS turns input methods off there, to confirm); Electron apps other than Claude; whether a kept client goes stale when an app's window or tab changes.

## Routes outside Accessibility

Not used now. Recorded so they are not researched again.

- **Page script** (Chrome, Safari): AppleScript `execute javascript`, then `document.execCommand("insertText", false, text)`. A real edit in any box, with undo. Needs "Allow JavaScript from Apple Events" in each browser and the Automation permission.
- **Claude link**: `claude://claude.ai/new?q=<text>` (also `claude://code/new` and `claude://cowork/new`) opens a new chat with the box filled, up to about 14,000 characters. Never sends. New chats only.
- **Debugging port** (Electron): start the app with `--remote-debugging-port`, then DevTools `Input.insertText`. Lets any program control the app. Not recommended.
- **VS Code extension**: the editor API can insert, replace and read the selection, file and terminal.
- **Input method** (like Apple Dictation): `insertText` through the text input system works in every Chromium box. Needs an input source the user adds once.
- **Paste with the clipboard restored**: what Wispr Flow, Superwhisper, MacWhisper and TypeWhisper do. Touches the clipboard.
- **Keystrokes**: at most about 20 characters per event, a new line is Return, can fire shortcuts. Rejected.
