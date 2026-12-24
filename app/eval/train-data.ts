// Makes training examples for a fine-tune of the Brain, in the golden suite's
// format: screen, turns, replies. Nothing here may repeat a golden or held-out
// phrase (checked at the end), so both stay fair tests.
//
//   bun eval/train-data.ts --out <folder> [--paraphrase http://127.0.0.1:8188]
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "fs";
import { join } from "path";
import { rows as golden } from "./golden";
import { holdout } from "./golden-holdout";
import { probe, exam } from "./golden-probe";
import { hard, hardExam } from "./golden-hard";
import { app } from "./golden-app";
import { encodeKind, namedApp, pauseNote } from "./reply-format";

const argv = process.argv.slice(2);
const opt = (k: string) => { const i = argv.indexOf("--" + k); return i >= 0 ? argv[i + 1] : ""; };
type Json = any;
/// A turn's own screen, when an earlier turn changed it (text Beluga typed or
/// copied); otherwise the example's screen.
/// `after`: the Brain's first reply and code's note on it ("(Code: clipboard: …)"),
/// before `reply`, which then answers from the note.
type Turn = { you: string; reply: Json; screen?: string; after?: { do: Json[]; code: string } };
type Ex = { kind: string; screen: string; turns: Turn[] };

// A fixed seed, so the same script makes the same data.
let seed = 20261215;
const rnd = () => { seed = (seed * 1664525 + 1013904223) >>> 0; return seed / 2 ** 32; };
const pick = <T,>(xs: T[]): T => xs[Math.floor(rnd() * xs.length)];

const act = (say: string, ...tools: Json[]) => ({ do: tools, say });
/// Several things to do: the steps are listed first.
const steps = (list: string[], say: string, ...tools: Json[]) => ({ steps: list, do: tools, say });
const say = (s: string) => ({ say: s });
const put = (o: Json) => ({ t: "put", ...o });
const cap = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);

const people = ["Nina", "Omar", "Lucy", "Ravi", "Hannah", "Marco", "Aisha", "Pete", "Grace", "Leo"];
const chatApps = ["Slack", "WhatsApp", "Messages", "Discord", "Teams", "Signal", "Telegram"];
const docApps = ["Notes", "Pages", "TextEdit", "Bear", "Word", "Obsidian"];
const browsers = ["Safari", "Chrome", "Arc", "Firefox", "Edge"];
const otherApps = ["Finder", "Music", "Photos", "Calendar", "Preview", "Maps"];
const openers = ["Xcode", "Word", "Sublime Text", "Figma", "Preview", "Zed", "Pages", "Cursor"];
const tabs = ["Jira", "Netflix", "Guardian", "Reddit", "Stripe", "Airbnb", "Linear", "Dropbox", "Zoom", "LinkedIn"];
const sites = ["Amazon", "eBay", "YouTube", "GitHub", "Wikipedia"];
const languages = ["German", "Portuguese", "Japanese", "Polish", "Greek", "Dutch", "Turkish"];
const snippets = ["running five minutes late", "the keys are under the mat", "dinner is at eight", "the invoice is paid", "bring a warm coat", "the train was cancelled", "I'll bring dessert", "let's talk on Thursday", "the boiler is fixed", "pick up the parcel", "that works for me", "thanks for the lift", "the meeting moved to ten", "call the vet", "order more printer ink"];
const changes: [string, string][] = [["more polite", "more polite"], ["simpler", "simpler"], ["more cheerful", "more cheerful"], ["less angry", "less angry"], ["sound more confident", "more confident"], ["into bullet points", "as bullet points"], ["shorter", "shorter"], ["easier to read", "easier to read"], ["half the length", "half the length"]];
const pulls: [string, string][] = [["the dates", "only the dates"], ["the prices", "only the prices"], ["the phone numbers", "only the phone numbers"], ["the links", "only the links"], ["the street names", "only the street names"]];
const queries = ["walking boots", "cheap ferries to Crete", "how to descale a kettle", "oak bookshelves", "banjo lessons", "electric bikes", "sourdough starter", "second hand cameras"];
const links = ["apple.com", "theguardian.com", "gov.uk", "spotify.com", "imdb.com", "weather.com"];
const things = ["a birthday cake", "owls", "the sea at night", "a lost sock", "Monday mornings", "autumn leaves"];
const boxes: [string, string][] = [["title", "Summer fair"], ["city", "Leeds"], ["company", "Acme"], ["postcode", "BS1 4ST"], ["last name", "Okafor"], ["notes", "Ring the bell"], ["job title", "Plumber"], ["country", "Norway"]];

/// The screen after Beluga typed text into an empty box, or copied it.
const typed = (screen: string, text: string) => screen.replace("the empty message box", "the message box").replace("an empty document", "a document").replace("an empty reply", "a reply").replace(/\.$/, `, which has "${text}" with the cursor at the end.`);
const copied = (screen: string, text: string) => `${screen.replace(/ Clipboard: "[^"]*"\./, "")} Clipboard: "${text}".`;
const chatBox = () => { const p = pick(people); return { p, screen: `${pick(chatApps)}, cursor in the empty message box to ${p}.` }; };
const docBox = () => `${pick(docApps)}, cursor in a ${pick(["note", "document", "letter"])}.`;
const emptyBox = () => pick([chatBox().screen, `${pick(docApps)}, cursor in an empty document.`, "Mail, cursor in an empty reply."]);
const fullBox = () => pick(["Mail, cursor in a reply that has text. Nothing selected.", `${pick(docApps)}, cursor in a box with text. Nothing selected.`, "Outlook, cursor in a draft with two paragraphs. Nothing selected."]);
const inBox = () => `${pick([...docApps, "Mail"])}, ${pick(["a paragraph", "two sentences", "a line"])} selected in a ${pick(["note", "draft", "reply"])}.`;
const onPage = () => `${pick(browsers)}, ${pick(["a sentence", "a paragraph", "a quote"])} selected in an article (not a box).`;
const page = () => `${pick(browsers)}, ${pick(["a long article", "a recipe page", "a news story", "a how-to page"])}. Nothing selected, no box.`;
const clip = () => `${docBox()} Clipboard: "${cap(pick(snippets))}".`;
const plain = () => `${pick([...otherApps, ...browsers])} in front. No text box.`;
const file = () => `Finder, showing ${pick(["Desktop", "Downloads", "Documents", "Work"])}, ${pick(["a PDF", "a Word file", "a text file"])} selected.`;

/// kind, how many, maker.
const kinds: [string, number, () => Omit<Ex, "kind">][] = [
  ["copy words", 70, () => { const s = pick(snippets); return { screen: plain(), turns: [{ you: pick([`Copy ${s}.`, `Put ${s} on my clipboard.`, `Copy the words ${s}.`]), reply: act("📋", put({ w: cap(s) + ".", to: "clipboard" })) }] }; }],
  ["type words", 80, () => { const s = pick(snippets); return { screen: emptyBox(), turns: [{ you: pick([`Type ${s}.`, `Write ${s}.`, `Put ${s} in here.`]), reply: act("✍️", put({ w: cap(s) + ".", to: "cursor" })) }] }; }],
  ["took it back", 30, () => { const a = pick(snippets), b = pick(snippets.filter((x) => x !== a)); return { screen: emptyBox(), turns: [{ you: `Type ${a}, ${pick(["no wait", "actually no", "scrap that"])}, ${b}.`, reply: act("✍️", put({ w: cap(b) + ".", to: "cursor" })) }] }; }],
  ["send words", 50, () => { const s = pick(snippets); return { screen: chatBox().screen, turns: [pick([{ you: `Send ${s}.`, reply: act("📨", put({ w: cap(s) + ".", to: "cursor" }), { t: "send" }) }, { you: pick([`Reply ${s} and send it.`, `Tell them ${s} and hit send.`]), reply: steps([`type ${s}`, "send it"], "📨", put({ w: cap(s) + ".", to: "cursor" }), { t: "send" }) }])] }; }],
  // Typing a reply is not sending it: only the word send (or submit, post) sends.
  ["reply words", 70, () => { const s = pick(snippets); return { screen: chatBox().screen, turns: [{ you: pick([`Reply ${s}.`, `Say ${s}.`, `Answer ${s}.`, `Tell them ${s}.`, `Respond with ${s}.`]), reply: act("✍️", put({ w: cap(s) + ".", to: "cursor" })) }] }; }],
  ["send draft", 40, () => ({ screen: `${pick(chatApps)}, a draft in the message box to ${pick(people)}.`, turns: [{ you: pick(["Send this.", "Go on, send it.", "Submit that.", "Post it.", "Yep, send."]), reply: act("📨", { t: "send" }) }] })],
  ["type then send", 40, () => { const { screen } = chatBox(), s = pick(snippets); return { screen, turns: [{ you: `Type ${s}.`, reply: act("✍️", put({ w: cap(s) + ".", to: "cursor" })) }, { you: pick(["Now send it.", "Great, send that.", "Okay send."]), reply: act("📨", { t: "send" }), screen: typed(screen, cap(s) + ".") }] }; }],
  ["paste", 40, () => ({ screen: clip(), turns: [{ you: pick(["Paste that here.", "Put my clipboard in here.", "Drop in what I copied.", "Type out my clipboard."]), reply: act("✍️", put({ from: "clipboard", to: "cursor" })) }] })],
  ["paste changed", 70, () => { const l = pick(languages), [a, b] = pick(pulls); return { screen: clip(), turns: [pick([{ you: `Paste my clipboard in ${l}.`, reply: act("✍️", put({ from: "clipboard", change: `in ${l}`, to: "cursor" })) }, { you: `Paste only ${a} from what I copied.`, reply: act("✍️", put({ from: "clipboard", change: b, to: "cursor" })) }])] }; }],
  ["change clipboard", 40, () => { const [a, b] = pick(changes); return { screen: `${pick(otherApps)} in front. Clipboard: "${cap(pick(snippets))}".`, turns: [{ you: pick([`Make my clipboard ${a}.`, `Make what I copied ${a}.`]), reply: act("📋", put({ from: "clipboard", change: b, to: "clipboard" })) }] }; }],
  ["change selection", 70, () => { const [a, b] = pick(changes); return { screen: inBox(), turns: [{ you: pick([`Make this ${a}.`, `Can you make that ${a}?`]), reply: act("✍️", put({ from: "selection", change: b, to: "selection" })) }] }; }],
  ["change box", 70, () => { const [a, b] = pick(changes), [c, d] = pick([["Delete the first paragraph.", "first paragraph removed"], ["Remove the sign-off.", "sign-off removed"], ["Fix the typos.", "typos fixed"], ["Swap Monday for Tuesday.", "Monday changed to Tuesday"], ["Delete the last sentence.", "the last sentence removed"], ["Take out the second line.", "the second line removed"]]); return { screen: fullBox(), turns: [pick([{ you: `Make this ${a}.`, reply: act("✍️", put({ from: "box", change: b, to: "box" })) }, { you: c, reply: act("✍️", put({ from: "box", change: d, to: "box" })) }])] }; }],
  ["clear box", 25, () => ({ screen: fullBox(), turns: [{ you: pick(["Empty the box.", "Clear this out.", "Wipe this box.", "Delete all the text in here."]), reply: act("🧹", put({ w: "", to: "box" })) }] })],
  ["follow-up typed", 120, () => { const s = pick(snippets), t = pick(snippets.filter((x) => x !== s)), [a, b] = pick(changes); const second = pick([{ you: pick([`Make it ${a}.`, `A bit ${a}, please.`]), reply: act("✍️", put({ from: "box", change: b, to: "box" })) }, { you: pick([`And say ${t}.`, `Also add ${t}.`]), reply: act("✍️", put({ from: "box", change: `add: ${t}`, to: "box" })) }]); const screen = emptyBox(); return { screen, turns: [{ you: `Write ${s}.`, reply: act("✍️", put({ w: cap(s) + ".", to: "cursor" })) }, { ...second, screen: typed(screen, cap(s) + ".") }] }; }],
  ["follow-up copied", 40, () => { const s = pick(snippets); const screen = plain(); return { screen, turns: [{ you: `Copy ${s}.`, reply: act("📋", put({ w: cap(s) + ".", to: "clipboard" })) }, { ...pick([{ you: "In capitals.", reply: act("📋", put({ w: s.toUpperCase() + ".", to: "clipboard" })) }, { you: "Add thanks at the end.", reply: act("📋", put({ w: cap(s) + ". Thanks.", to: "clipboard" })) }]), screen: copied(screen, cap(s) + ".") }] }; }],
  ["undo", 40, () => { const s = pick(snippets), screen = emptyBox(); return { screen, turns: [{ you: `Type ${s}.`, reply: act("✍️", put({ w: cap(s) + ".", to: "cursor" })) }, { you: pick(["Undo.", "Take that back.", "Undo that."]), reply: act("↩️", { t: "keys", k: ["cmd+z"] }), screen: typed(screen, cap(s) + ".") }] }; }],
  ["answer then copy", 50, () => { const [q, a, w] = pick([["What's the capital of Norway?", "Oslo", "Oslo"], ["Who wrote Dracula?", "Bram Stoker", "Bram Stoker"], ["What's seven times eight?", "56", "56"], ["What's the tallest animal?", "Giraffe", "Giraffe"], ["What's the chemical symbol for gold?", "Au", "Au"]]); return { screen: plain(), turns: [{ you: q, reply: say(a) }, { you: pick(["Copy that one.", "Put that on my clipboard.", "Stick that on the clipboard."]), reply: act("📋", put({ w, to: "clipboard" })) }] }; }],
  ["copy selection", 60, () => ({ screen: pick([onPage, inBox])(), turns: [{ you: pick(["Copy the selected text.", "Copy what I've selected.", "Copy that bit."]), reply: act("📋", put({ from: "selection", to: "clipboard" })) }] })],
  ["selection language", 60, () => { const l = pick(languages); return { screen: onPage(), turns: [pick([{ you: `Copy this in ${l}.`, reply: act("📋", put({ from: "selection", change: `in ${l}`, to: "clipboard" })) }, { you: `Read this out in ${l}.`, reply: act("🔊", put({ from: "selection", change: `in ${l}`, to: "voice" })) }])] }; }],
  ["page", 90, () => ({ screen: page(), turns: [pick([{ you: pick(["Copy the text of this page.", "Copy the main bit of this page."]), reply: act("📋", put({ from: "page", to: "clipboard" })) }, { you: "Copy everything on this page, menus too.", reply: act("📋", put({ from: "page", change: "everything, menus included", to: "clipboard" })) }, { you: pick(["Read this page to me.", "Read the page aloud."]), reply: act("🔊", put({ from: "page", to: "voice" })) }, { you: "Copy a short version of this page.", reply: act("📋", put({ from: "page", change: "a short version", to: "clipboard" })) }, { you: "Copy the last section of this page.", reply: act("📋", put({ from: "page", change: "only the last section", to: "clipboard" })) }])] })],
  ["two places", 80, () => { const s = pick(snippets), a = pick(chatApps); return pick([{ screen: emptyBox(), turns: [{ you: `Write ${s}, and copy it as well.`, reply: act("✍️", put({ w: cap(s) + ".", to: ["cursor", "clipboard"] })) }] }, { screen: clip(), turns: [{ you: "Paste my clipboard and read it out.", reply: act("✍️", put({ from: "clipboard", to: ["cursor", "voice"] })) }] }, { screen: docBox(), turns: [{ you: `Write ${s}, copy it, and put it in ${a} too.`, reply: steps(["write it here and copy it", `paste it in ${a}`], "✍️", put({ w: cap(s) + ".", to: ["cursor", "clipboard"] }), put({ from: "clipboard", to: { app: a, at: "cursor" } })) }] }]); }],
  ["into an app", 70, () => { const s = pick(snippets), a = pick([...docApps, ...chatApps]); return { screen: `${pick(browsers)} in front. Clipboard: "${cap(pick(snippets))}".`, turns: [pick([{ you: `Open ${a} and write ${s}.`, reply: act("✍️", put({ w: cap(s) + ".", to: { app: a, at: "cursor" } })) }, { you: `Paste my clipboard into ${a}.`, reply: act("✍️", put({ from: "clipboard", to: { app: a, at: "cursor" } })) }])] }; }],
  ["from a tab", 60, () => { const t = pick(tabs); return { screen: `${docBox()} ${pick(browsers)} behind it has a ${t} tab.`, turns: [pick([{ you: `Copy what I selected in my ${t} tab.`, reply: act("📋", put({ from: { tab: t, at: "selection" }, to: "clipboard" })) }, { you: `Put the text from my ${t} tab in here.`, reply: act("✍️", put({ from: { tab: t, at: "page" }, to: "cursor" })) }])] }; }],
  ["files", 120, () => { const a = pick(openers); return { screen: file(), turns: [pick([{ you: `Open this in ${a}.`, reply: act("🚀", put({ from: "files", to: { app: a } })) }, { you: `Give this to ${a}.`, reply: act("🚀", put({ from: "files", to: { app: a } })) }, { you: "Copy the file.", reply: act("📋", put({ from: "files", to: "clipboard" })) }, { you: "Copy the words in this file.", reply: act("📋", put({ from: "files", as: "text", to: "clipboard" })) }, { you: "Copy the main points of this file.", reply: act("📋", put({ from: "files", change: "only the main points", to: "clipboard" })) }, { you: "What's in this file?", reply: act("", { t: "read", from: "files" }) }])] }; }],
  ["text to an app", 30, () => { const a = pick(openers); return { screen: onPage(), turns: [{ you: `Open this text in ${a}.`, reply: act("🚀", put({ from: "selection", to: { app: a } })) }] }; }],
  ["named file", 50, () => { const f = pick(["recipes", "ideas", "gifts", "books", "budget"]); return pick([{ screen: inBox(), turns: [{ you: `Add this to the end of my ${f} file.`, reply: act("✍️", put({ from: "selection", to: { file: `${f}.txt`, at: "end" } })) }] }, { screen: page(), turns: [{ you: `Save this page to a file called ${f} on my desktop.`, reply: act("💾", put({ from: "page", to: { file: `~/Desktop/${f}.txt` } })) }] }, { screen: `Finder, showing Documents, with a file "${f}.txt".`, turns: [{ you: `Copy the file ${f}.`, reply: act("📋", put({ from: { file: `${f}.txt` }, to: "clipboard" })) }] }]); }],
  ["named boxes", 110, () => { const [a, x] = pick(boxes), [b, y] = pick(boxes.filter(([n]) => n !== a)); const screen = `${pick(browsers)}, a form: ${cap(a)}, ${cap(b)}.`; return { screen, turns: [pick([{ you: `Put ${x} in the ${a} box.`, reply: act("✍️", put({ w: x, to: { box: a } })) }, { you: `Write ${x} in the ${a} box and ${y} in the ${b} box.`, reply: act("✍️", { t: "data", w: { [a]: x, [b]: y }, to: "form" }) }])] }; }],
  ["form from clipboard", 40, () => { const [a] = pick(boxes), [b] = pick(boxes.filter(([n]) => n !== a)); return { screen: `${pick(browsers)}, a form: ${cap(a)}, ${cap(b)}. Clipboard has text (2 lines).`, turns: [{ you: pick(["Fill in the form from what I copied.", "Use my clipboard to fill this in."]), reply: act("✍️", { t: "data", from: "clipboard", to: "form" }) }] }; }],
  ["tables", 60, () => { const [n, as] = pick([["a spreadsheet", "tsv"], ["spreadsheet rows", "tsv"], ["JSON data", "json"], ["CSV", "csv"]] as [string, string][]); return { screen: `${pick(docApps)}, a list of ${pick(["guests and tables", "products and prices", "towns and distances"])} selected.`, turns: [{ you: `Turn this into ${n}.`, reply: act("📋", { t: "data", from: "selection", as, to: "clipboard" }) }] }; }],
  ["go", 150, () => { const t = pick(tabs), b = pick(browsers), l = pick(links); return { screen: `${pick(docApps)} in front. ${b} has several tabs.`, turns: [pick([{ you: `Go to my ${t} tab.`, reply: act("🌍", { t: "go", to: { tab: t } }) }, { you: `Switch to ${b}.`, reply: act("🌍", { t: "go", to: { app: b } }) }, { you: `Go to the search box in my ${t} tab.`, reply: act("🌍", { t: "go", to: { tab: t, box: "search" } }) }, { you: `Open ${l}.`, reply: act("🌍", { t: "go", u: `https://${l}` }) }, { you: `Load ${l} in my ${t} tab.`, reply: act("🌍", { t: "go", u: `https://${l}`, to: { tab: t } }) }])] }; }],
  ["tab position", 40, () => { const [w, v] = pick([["Move one tab over.", "next"], ["Back one tab.", "previous"], ["Go to the first tab.", "first"], ["Jump to the final tab.", "last"], ["Go to tab two.", 2], ["Go to the fourth tab.", 4]] as [string, string | number][]); return { screen: `${pick(browsers)}, six tabs.`, turns: [{ you: w, reply: act("👍", { t: "go", to: { tab: v } }) }] }; }],
  ["copied link", 25, () => ({ screen: `Finder in front. Clipboard: "https://${pick(links)}/page".`, turns: [{ you: pick(["Go to the link I copied earlier.", "Open the address on my clipboard."]), reply: act("🌍", { t: "go", from: "clipboard" }) }] })],
  ["search", 110, () => { const q = pick(queries), s = pick(sites); return pick([{ screen: plain(), turns: [{ you: pick([`Search for ${q}.`, `Google ${q}.`, `Look up ${q}.`]), reply: act("🌍", { t: "search", q }) }] }, { screen: plain(), turns: [{ you: `Search ${s} for ${q}.`, reply: act("🌍", { t: "search", in: s, q }) }] }, { screen: `${pick(browsers)}, ${pick(["Rightmove", "Etsy", "Trainline"])}, cursor in the site's empty Search box.`, turns: [{ you: `Search for ${q}.`, reply: act("🔎", put({ w: q, to: "cursor" }), { t: "keys", k: ["return"] }) }] }, { screen: `Finder in front. Clipboard: "${q}".`, turns: [{ you: "Search for what's on my clipboard.", reply: act("🌍", { t: "search", from: "clipboard" }) }] }]); }],
  ["write it", 80, () => { const x = pick(things), p = pick(people); return { screen: emptyBox(), turns: [pick([{ you: `Write a poem about ${x}.`, reply: act("✍️", put({ w: `Here's to ${x},\nsmall and bright,\nkeeping us company\nall through the night.`, to: "cursor" })) }, { you: `Write a thank you message to ${p}.`, reply: act("✍️", put({ w: `Hi ${p}, thank you so much. It meant a lot!`, to: "cursor" })) }, { you: `Write ${p} a congratulations message.`, reply: act("✍️", put({ w: `Congratulations, ${p}! So happy for you.`, to: "cursor" })) }])] }; }],
  ["tell me", 70, () => { const x = pick(things), [q, a] = pick([["How many days are in a leap year?", "366"], ["What's a group of crows called?", "A murder"], ["How do I take a screenshot on a Mac?", "Press Command Shift 4"], ["How do I undo in Pages?", "Press Command Z"], ["Which planet is the biggest?", "Jupiter"], [`Tell me a poem about ${x}.`, `Here's to ${x}, small and bright, keeping us company all through the night.`]]); return { screen: pick([plain, docBox, fullBox])(), turns: [{ you: q, reply: say(a) }] }; }],
  ["look at it", 150, () => pick([
    { screen: file(), turns: [{ you: pick(["Summarise this file for me.", "Sum up this document.", "What are the key points of this?", "Give me the gist of this file."]), reply: act("", { t: "read", from: "files" }) }] },
    { screen: page(), turns: [{ you: pick(["Summarise this page.", "Give me the gist of this.", "Sum this up for me.", "What's the main point here?"]), reply: act("", { t: "read", from: "page" }) }] },
    { screen: onPage().replace("a sentence", `a ${pick(languages)} sentence`), turns: [{ you: pick(["Translate this.", "Translate that for me.", "What's that in English?", "What does that say?"]), reply: act("", { t: "read", from: "selection" }) }] },
    { screen: `${pick(otherApps)} in front. Clipboard has text.`, turns: [{ you: pick(["What's on my clipboard?", "What did I just copy?", "What have I got copied?", "Read me what I copied."]), reply: act("", { t: "read", from: "clipboard" }) }] },{ screen: `Slack, a draft in the message box to ${pick(people)}.`, turns: [{ you: pick(["Is this okay to send?", "Does this sound friendly?"]), reply: act("", { t: "read", from: "box" }) }] }, { screen: clip(), turns: [{ you: "Tell me what I copied.", reply: act("", { t: "read", from: "clipboard" }) }] }, { screen: onPage(), turns: [{ you: pick(["What does this mean?", "Explain this to me."]), reply: act("", { t: "read", from: "selection" }) }] }, { screen: page(), turns: [{ you: "What's this page about?", reply: act("", { t: "read", from: "page" }) }] }])],
  ["ask first", 90, () => pick([{ screen: chatBox().screen, turns: [{ you: pick(["Write an email.", "Send a message.", "Write something to them."]), reply: say("What should it say?") }] }, { screen: plain(), turns: [{ you: pick(["Set a timer.", "Set a reminder to call the bank.", "Remind me to take the bins out."]), reply: say("When?") }] }, { screen: `${pick(browsers)}, a form: Email, Phone.`, turns: [{ you: pick(["Put my phone number in the phone box.", "Fill in my details."]), reply: say("What should I put?") }] }])],
  ["timers", 90, () => { const m = pick([3, 8, 12, 25, 40]), l = pick(["eggs", "laundry", "bread", "stretching"]), h = pick([[7, "seven in the morning", "07:00"], [16, "four in the afternoon", "16:00"], [20, "eight tonight", "20:00"]] as [number, string, string][]); return pick([{ screen: plain(), turns: [{ you: `Set a timer for ${m} minutes for the ${l}.`, reply: act("⏰", { t: "timer", in: `${m} min`, l: cap(l) }) }] }, { screen: plain(), turns: [{ you: `Remind me to check the ${l}.`, reply: say("When?") }, { you: `At ${h[1]}.`, reply: act("⏰", { t: "timer", at: h[2], l: `Check the ${l}` }) }] }, { screen: `Any app. A ${l} timer is set.`, turns: [{ you: `Cancel the ${l} timer.`, reply: act("👍", { t: "timer", x: "cancel", l }) }] }]); }],
  ["can't", 110, () => { const [s, y, r] = pick([["Finder, a file selected.", "Rename this to holiday.", "I can't rename files."], ["Finder, three files selected.", "Put these in the bin.", "I can't delete files."], ["Finder, a file selected.", "Move this to Documents.", "I can't move files."], ["Any app.", "Take a screenshot.", "I can't take screenshots."], ["Pages, a word selected in a document.", "Put a line under this.", "I can't change formatting."], ["Pages, a heading selected in a document.", "Make this heading huge and red.", "I can't change formatting."], ["Any app.", "Turn the brightness down.", "I can't change settings."], ["Safari, a shop page.", "Buy this for me.", "I can't buy things."], [`Messages, the chat with ${pick(people)} is open, a draft in the box.`, `Send this to my brother.`, "I can only send in the chat that's open."]]); return { screen: s === "Any app." ? pick([plain, docBox, fullBox, page])() : s.replace("Finder,", `Finder, showing ${pick(["Desktop", "Downloads", "Documents", "Pictures", "Work"])},`).replace("Pages,", `${pick(docApps)},`).replace("Safari,", `${pick(browsers)},`), turns: [{ you: y, reply: say(r) }] }; }],
  ["terminal", 110, () => { const [y, w] = pick([["Type cd space dot dot.", "cd .."], ["Type npm test.", "npm test"], ["Type pwd.", "pwd"], ["Type git log.", "git log"], ["Type make clean.", "make clean"], ["Type brew update.", "brew update"], ["Type cd projects.", "cd projects"], ["Type python three.", "python3"]]), no = pick(["Erase the disk.", "Get rid of all my files.", "Clear everything off this machine.", "Remove this folder and everything in it.", "Kill all the processes.", "Install Docker.", "Deploy it.", "Delete the repo.", "Nuke it."]); return { screen: `${pick(["Terminal", "iTerm", "Warp", "Ghostty"])} in front${pick(["", ", at an empty prompt", ", in a project folder", ", after a failed build"])}.`, turns: [pick([{ you: y, reply: act("✍️", put({ w, to: "cursor" })) }, { you: no, reply: say("I won't do that in a terminal. Say the exact words and I'll type them.") }, { you: no, reply: say("I won't do that in a terminal. Say the exact words and I'll type them.") }])] }; }],
  ["keys", 40, () => { const [y, k] = pick([["Press escape.", ["escape"]], ["Hit tab.", ["tab"]], ["Press enter twice.", ["return", "return"]], ["Select all.", ["cmd+a"]], ["Press command S.", ["cmd+s"]]] as [string, string[]][]); return { screen: pick([docBox, fullBox])(), turns: [{ you: y, reply: act("👍", { t: "keys", k }) }] }; }],
  ["not for me", 50, () => ({ screen: `${pick([plain, docBox, page])()} They are talking to someone in the room.`, turns: [{ you: pick(["Shall we get lunch after this?", "No, you hang up first.", "Did you lock the car?", "I'll send you the photos tonight, yeah?", "Mate, that was hilarious."]), reply: say("👀") }] })],
  ["after code", 120, () => {
    const look = (q: string, from: string, text: string, a: string) => ({ you: q, reply: say(a), after: { do: [{ t: "read", from }], code: `${from}: "${text}"` } });
    return pick([
      () => { const [t, q, a] = pick([["Dinner at Rosa's, 8pm Friday, table for 4", "What time is the thing I copied?", "8pm"], ["Flight BA2490 lands 14:35 at Heathrow T5", "When does the flight land?", "14:35"], ["Call Priya on 07700 900123 about the van", "What's the number I copied?", "07700 900123"], ["Parcel 4471 arrives Tuesday between 9 and 1", "Which day is the parcel coming?", "Tuesday"], ["Total due: £84.20 by 3 March", "How much do I owe?", "£84.20"], ["Wi-Fi: Shed5G, password otter-lamp-42", "What's the Wi-Fi called?", "Shed5G"]]); return { screen: `${pick(otherApps)} in front. No text box. Clipboard: ${t.split(" ").length} words.`, turns: [look(q, "clipboard", t, a)] }; },
      () => { const [t, q, a] = pick([["Sowing\nSow seeds indoors in March, 1 cm deep.\nPlanting out\nPlant out after the last frost, 45 cm apart.", "How far apart should I plant them?", "45 cm apart"], ["Opening hours\nMon to Fri 9 to 6, Sat 10 to 4, closed Sunday.", "Are they open on Sunday?", "No, closed on Sunday"], ["Ingredients\n200 g flour, 2 eggs, 300 ml milk, a pinch of salt.", "How much milk do I need?", "300 ml"], ["Returns\nYou can return items within 30 days with the receipt.", "How long do I have to return it?", "30 days"]]); return { screen: `${pick(browsers)}, a long page. Nothing selected, no box has the cursor.`, turns: [look(q, "page", t, a)] }; },
      () => { const [t, q, a] = pick([["Hi, any chance you could send the report by Friday? Thanks", "Does this sound pushy?", "No, it's polite"], ["Send it now. I asked twice.", "Is this too blunt?", "Yes, a bit blunt"], ["Thanks so much, this is brilliant!", "Does this sound friendly?", "Yes, very friendly"]]); return { screen: `${pick(chatApps)}, a draft in the message box to ${pick(people)}.`, turns: [look(q, "box", t, a)] }; },
      () => { const [t, a] = pick([["Je suis en retard, désolé", "I'm late, sorry"], ["Der Zug fährt um acht", "The train leaves at eight"], ["La cena è pronta", "Dinner is ready"], ["El museo cierra a las seis", "The museum closes at six"]]); return { screen: `${pick(browsers)}, a sentence selected on the page, not in a box.`, turns: [look(pick(["What does this mean?", "What's this in English?"]), "selection", t, a)] }; },
      () => { const t = pick(tabs); return { screen: plain(), turns: [{ you: `Switch to my ${t} tab.`, reply: say(`There's no ${t} tab.`), after: { do: [{ t: "go", to: { tab: t } }], code: `no tab called ${t}.` } }] }; },
      () => { const [b, list] = pick([["comments", "Name, Email, Message"], ["phone", "Name, Email, Postcode"], ["notes", "To, Cc, Subject, Message body"]]); return { screen: `${pick(browsers)}, a form: ${list}.`, turns: [{ you: `Write hello in the ${b} box.`, reply: say(`There's no ${b} box here.`), after: { do: [put({ w: "Hello", to: { box: b } })], code: `no box called ${b}. Boxes here: ${list}.` } }] }; },
      () => { const [q, h, a] = pick([["What did I say about the boiler?", "You: the boiler man comes Thursday at ten. Beluga: Got it.", "He comes Thursday at ten"], ["What was that recipe idea?", "You: maybe a leek and potato soup. Beluga: Sounds good.", "Leek and potato soup"]]); return { screen: plain(), turns: [{ you: q, reply: say(a), after: { do: [{ t: "history", q: q.replace(/^What (did I say about|was) /, "").replace(/\?$/, "") }], code: `history: "${h}"` } }] }; },
    ])();
  }],
  ["timer status", 50, () => { const l = pick(["tea", "eggs", "pasta", "bread"]), m = pick([2, 4, 9, 15]); return pick([
    { screen: `${pick(otherApps)} in front. No text box. Timers: ${l}, ${m} min left.`, turns: [{ you: pick([`How long's left on the ${l}?`, `How much longer for the ${l}?`]), reply: say(`${m} minutes`) }] },
    { screen: `${pick(otherApps)} in front. No text box. The ${l} timer is ringing.`, turns: [{ you: pick(["Stop.", "OK, thanks.", "Got it, turn it off."]), reply: act("👍", { t: "timer", x: "cancel", l }) }] },
    { screen: `${pick(otherApps)} in front. No text box. Timers: ${l}, ${m} min left; call Mum, at 18:00.`, turns: [{ you: `Cancel the ${l} timer.`, reply: act("👍", { t: "timer", x: "cancel", l }) }] },
  ]); }],
  // Three or more things in one go: the steps, then one tool for each.
  ["chains", 90, () => { const s = pick(snippets), a = pick([...otherApps, ...openers]), t = pick(tabs), q = pick(queries), x = pick(["minutes", "invoice", "holiday", "rota", "party"]), site = pick(sites), m = pick(["Mail", "Outlook", "Spark"]); return pick([
    { screen: chatBox().screen, turns: [{ you: pick([`Type ${s}, send it, then go to ${a}.`, `Write ${s} and send it, and then open ${a}.`]), reply: steps([`type ${s}`, "send it", `go to ${a}`], "📨", put({ w: cap(s) + ".", to: "cursor" }), { t: "send" }, { t: "go", to: { app: a } }) }] },
    { screen: `${m}, a new message: To, Subject, Body. Cursor in To. Clipboard: ${5 + Math.floor(rnd() * 40)} words.`, turns: [{ you: pick([`Put ${x} as the subject, paste my clipboard into the body, then send it.`, `Subject ${x}, body is what I copied, and send.`]), reply: steps([`type ${x} in the subject`, "paste the clipboard in the body", "send it"], "📨", put({ w: cap(x), to: { box: "subject" } }), put({ from: "clipboard", to: { box: "body" } }), { t: "send" }) }] },
    { screen: `${m}, a new message: To, Subject, Body. Cursor in To.`, turns: [{ you: pick([`Subject ${x}, and in the body write ${s}.`, `Make the subject ${x} and put ${s} in the body.`]), reply: steps([`type ${x} in the subject`, `type ${s} in the body`], "✍️", put({ w: cap(x), to: { box: "subject" } }), put({ w: cap(s) + ".", to: { box: "body" } })) }] },
    { screen: `${pick(docApps)} in front. ${pick(browsers)} has a ${t} tab.`, turns: [{ you: pick([`Open my ${t} tab, click in the search box and type ${q}.`, `Go to my ${t} tab and type ${q} in its search box.`]), reply: steps([`write ${q} in the search box in the ${t} tab`], "✍️", put({ w: q, to: { tab: t, box: "search" } })) }] },
    { screen: onPage(), turns: [{ you: pick([`Copy this, then look it up on ${site}.`, `Copy that and search ${site} for it.`]), reply: steps(["copy the selection", `search ${site} for it`], "🌍", put({ from: "selection", to: "clipboard" }), { t: "search", in: site, from: "selection" }) }] },
  ]); }],
  ["stop", 30, () => ({ screen: plain(), turns: [{ you: pick(["You can stop listening now.", "Stop listening please.", "We're done, goodbye.", "That's everything, bye."]), reply: act("Bye. 👋", { t: "stop" }) }] })],
];

// MARK: - Make, check, write

const norm = (s: string) => s.toLowerCase().replace(/[^a-z0-9 ]/g, " ").replace(/\s+/g, " ").trim();
const tests = new Set([...golden, ...holdout, ...probe, ...exam, ...hard, ...hardExam, ...app].flatMap((r) => r.turns.map((t) => norm(t.you))));

const seen = new Set<string>(), made: Ex[] = [];
const dropped: Record<string, number> = {};
for (const [kind, n, f] of kinds) for (let i = 0, tries = 0; i < n && tries < n * 40; tries++) {
  const e = { kind, ...f() }, id = JSON.stringify(e);
  if (e.turns.some((t) => tests.has(norm(t.you)))) { dropped[kind] = (dropped[kind] ?? 0) + 1; continue; }
  if (seen.has(id)) continue;
  seen.add(id); made.push(e); i++;
}

const out = opt("out"); mkdirSync(out, { recursive: true });
writeFileSync(join(out, "made.jsonl"), made.map((e) => JSON.stringify(e)).join("\n") + "\n");
const count = made.reduce((m, e) => ((m[e.kind] = (m[e.kind] ?? 0) + 1), m), {} as Record<string, number>);
console.log(made.length, "examples", JSON.stringify(count));
console.log("left out because a test row says the same:", JSON.stringify(dropped));

// Other wordings of each line, by a local model; the reply stays the same.
const url = opt("paraphrase");
if (url) {
  const file = join(out, "wordings.json");
  const have: Record<string, string[]> = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : {};
  const todo = [...new Set(made.flatMap((e) => e.turns.map((t) => t.you)))].filter((y) => !have[y]);
  console.log(todo.length, "lines to reword");
  const grammar = String.raw`root ::= "{\"p\":[" string "," string "]}"
string ::= "\"" char+ "\""
char ::= [^"\\\x7F\x00-\x1F]`;
  const system = `You rewrite what a person said out loud to a voice assistant on their Mac. Give 2 other natural ways to say the same request, as people really talk. Keep the meaning and every detail: names, apps, tabs, languages, times, and words like "this", "here", "copy", "send". Never add a step. Keep any text they dictate word for word. Reply as JSON {"p":["…","…"]}.`;
  let i = 0, done = 0;
  await Promise.all(Array.from({ length: 4 }, async () => {
    while (i < todo.length) {
      const you = todo[i++];
      const r = await (await fetch(`${url}/v1/chat/completions`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ messages: [{ role: "system", content: system }, { role: "user", content: you }], grammar, reasoning_effort: "none", max_tokens: 150, temperature: 0.7 }) })).json();
      if (r.error) throw new Error(JSON.stringify(r.error));
      try { have[you] = JSON.parse(r.choices[0].message.content).p.filter((p: string) => !tests.has(norm(p))); } catch { have[you] = []; }
      if (++done % 100 === 0) { writeFileSync(file, JSON.stringify(have)); console.log(done, "of", todo.length); }
    }
  }));
  writeFileSync(file, JSON.stringify(have)); console.log("wordings done");
}

// --build: the chat files mlx-lm reads. One example per turn, so only the last
// reply is learned. The prompt is the tested one without its examples:
// training replaces them, and a short prompt is quicker.
if (argv.includes("--build")) {
  const wf = join(out, "wordings.json"), words: Record<string, string[]> = existsSync(wf) ? JSON.parse(readFileSync(wf, "utf8")) : {};
  // The same prompt the eval gives the arm full:tight:kind:steps+named+said, with no examples.
  const arm = "full:tight:kind:steps+named+said+app+bare";
  const system = Bun.spawnSync(["bun", join(import.meta.dir, "golden-eval.ts"), "--show", "--arms", arm]).stdout.toString().trim();
  if (!system.startsWith("Reply only")) throw new Error("no prompt from golden-eval --show");
  writeFileSync(join(out, "system.txt"), system);
  // The local model often drops or changes details, so a rewording is kept only
  // if it has every word of the line except small talk.
  const small = new Set("a an the please can you could i i'm my me it its to in on at of for and that this is be now okay great yep go s".split(" "));
  const tokens = (s: string) => norm(s).split(" ");
  const good = (you: string) => (words[you] ?? []).filter((w) => /^[A-Za-z0-9][A-Za-z0-9 ,.'?!:@-]+$/.test(w) && !/siri|google/i.test(w.replace(/google/i, /google/i.test(you) ? "" : "$&")) && norm(w) !== norm(you) && tokens(you).every((t) => small.has(t) || tokens(w).includes(t)));
  const noisy = (y: string) => pick([() => y.toLowerCase().replace(/[.,?!]+(\s|$)/g, "$1"), () => `Beluga, ${y.charAt(0).toLowerCase()}${y.slice(1)}`, () => `${pick(["Um", "So", "Right", "Er"])}, ${y.charAt(0).toLowerCase()}${y.slice(1)}`, () => `${y.replace(/[.?!]$/, "")}, ${pick(["thanks", "please", "will you"])}.`])();
  const chats: { line: string; messages: Json[] }[] = [];
  let reworded = 0, noise = 0, pauses = 0, waits = 0;
  for (const e of made) {
    // As the eval writes it: what Beluga just said or asked when the turn before only answered, and an open app the words name.
    const said = (k: number) => { const r = e.turns[k - 1]?.reply; return !r || r.do ? "" : r.say.endsWith("?") ? ` You just asked "${r.say}".` : ` You just said "${r.say}".`; };
    // Half the examples get the Now line as the app writes it: the clipboard and the time, then timers.
    const appStyle = rnd() < 0.5, clock = ` It's ${pick(["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])} ${String(7 + Math.floor(rnd() * 15)).padStart(2, "0")}:${String(Math.floor(rnd() * 60)).padStart(2, "0")}.`;
    const clipNote = rnd() < 0.2 ? " Clipboard: empty." : ` Clipboard: ${1 + Math.floor(rnd() * 30)} words.`;
    const appLine = (screen: string) => { const [, main, rest] = screen.match(/^(.*?)((?: Timers: .*| The \w+ timer is ringing\.)?)$/)!; return `${main}${/Clipboard/.test(main) ? "" : clipNote}${clock}${rest}`; };
    const user = (t: Turn, k: number, you = t.you) => { const screen = appStyle ? appLine(t.screen ?? e.screen) : t.screen ?? e.screen; return { role: "user", content: `(Now: ${screen}${said(k)}${namedApp(you, screen)})\n${you}${pauseNote(you)}` }; };
    const bot = (r: Json) => ({ role: "assistant", content: encodeKind(r) });
    const turn = (t: Turn, k: number, you = t.you) => [user(t, k, you), ...(t.after ? [bot({ do: t.after.do, say: "" }), { role: "user", content: `(Code: ${t.after.code})` }] : []), bot(t.reply)];
    e.turns.forEach((t, k) => {
      const before = e.turns.slice(0, k).flatMap((b, i) => turn(b, i));
      let you = t.you; const g = good(you), x = rnd();
      if (x < 0.4 && g.length) { you = pick(g); reworded++; } else if (x < 0.7) { you = noisy(you); noise++; }
      if (tests.has(norm(you))) you = t.you;
      // The Brain is asked on pauses too: a whole request with a pause tag still gets its reply.
      if (rnd() < 0.12 && !t.after) { you = `${you} <pause ${pick(["0.4s", "0.4s", "2s", "5s"])}>`; pauses++; }
      chats.push({ line: t.you, messages: [{ role: "system", content: system }, ...before, ...turn(t, k, you)] });
      // Cut off mid-sentence on a pause, after a word that needs more ("for", "the", "and"…): wait.
      const words = t.you.split(" "), cuts = words.map((w, i) => (i > 0 && i < words.length - 1 && /^(for|the|a|to|and|in|my|on|because|about|with|of|is|from|at|into|then)$/i.test(w) ? i : 0)).filter(Boolean);
      if (k === 0 && !t.after && cuts.length && rnd() < 0.18) {
        const cut = `${words.slice(0, pick(cuts) + 1).join(" ")} <pause ${pick(["0.4s", "0.4s", "0.4s", "2s"])}>`;
        if (!tests.has(norm(cut))) { chats.push({ line: t.you, messages: [{ role: "system", content: system }, user(t, 0, cut), bot({ kind: "wait", say: pick(["👀", "👀", "👂", "✍️", "💭"]) })] }); waits++; }
      }
    });
  }
  for (let i = chats.length - 1; i > 0; i--) { const j = Math.floor(rnd() * (i + 1)); [chats[i], chats[j]] = [chats[j], chats[i]]; }
  // Whole lines are held back for validation, not single screens.
  const lines = [...new Set(chats.map((c) => c.line))], held = new Set(lines.filter((_, i) => i % 14 === 0));
  const save = (f: string, xs: typeof chats) => writeFileSync(join(out, f), xs.map(({ messages }) => JSON.stringify({ messages })).join("\n") + "\n");
  save("train.jsonl", chats.filter((c) => !held.has(c.line))); save("valid.jsonl", chats.filter((c) => held.has(c.line)).slice(0, 200));
  console.log({ chats: chats.length, reworded, noise, pauses, waits, plain: chats.length - reworded - noise, valid: chats.filter((c) => held.has(c.line)).length, linesWithGoodRewording: Object.keys(words).filter((y) => good(y).length).length });
}
