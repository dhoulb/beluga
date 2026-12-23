// App rows for golden-eval.ts (6001+): the Now line as the app's own code
// writes it (`Situation.text` in Situation.swift), and the things only the app
// needs: waiting on a pause, the time, timers, and answering after a look or
// a failed step. Run them with the "app" extra. For tuning, not an exam.
import type { Row, Turn } from "./golden";

const put = (o: any) => ({ t: "put", ...o });
const read = (from: any) => ({ t: "read", from });
const clock = " It's Wed 14:05.";
const r = (section: string, screen: string, you: string, d: any[] | null, say = "", x: Partial<Turn> = {}): Row =>
  ({ section, screen: screen + clock, turns: [{ you, say, do: d ?? undefined, happens: "", ...x }] });
/// The reply after code's note: `reply` was the Brain's first one.
const then = (section: string, screen: string, you: string, reply: any[], code: string, d: any[] | null, say = "", x: Partial<Turn> = {}): Row =>
  ({ section, screen: screen + clock, turns: [{ you, say, do: d ?? undefined, happens: "", after: { do: reply, code }, ...x }] });

const slack = `Slack, "Sam (DM) - Acme". Cursor in the empty "Message Sam" box. Clipboard: 12 words.`;
const mail = `Mail, "New Message", a form: To, Cc, Subject, Message body. Cursor in To, which is empty. Clipboard: empty.`;
const page = `Chrome, "How to grow tomatoes - BBC Gardeners' World". Nothing selected, no box has the cursor. Clipboard: 5 words.`;
const note = `Notes, "Shopping". Cursor in a box with text. Clipboard: 3 words.`;
const finder = `Finder, "Downloads". A file "budget.pdf" selected. Clipboard: empty.`;
const nothing = `Finder, "Downloads". Nothing selected. Clipboard: 9 words.`;

export const app: Row[] = [
  // Still talking, or done.
  r("wait", nothing, "Set a timer for <pause 0.4s>", null, "👀", { wait: true }),
  r("wait", slack, "Type I'll be a bit late because <pause 0.4s>", null, "👀", { wait: true }),
  r("wait", nothing, "So I was thinking about the summer and <pause 2s>", null, "👀", { wait: true }),
  r("wait", nothing, "Yeah <pause 0.4s>", null, "👀", { wait: true }),
  r("wait", mail, "Put lunch on Friday in the <pause 0.4s>", null, "👀", { wait: true }),
  r("wait", nothing, "What's the name of that film with the <pause 0.4s>", null, "👀", { wait: true }),
  r("wait", nothing, "I had a really strange day today, my boss called me in and <pause 5s>", null, "👀", { wait: true }),
  r("wait", nothing, "Remind me to <pause 0.4s>", null, "👀", { wait: true }),
  r("done", nothing, "What's the capital of Norway? <pause 0.4s>", null, "Oslo", { like: "^oslo$" }),
  r("done", nothing, "Set a timer for twenty minutes for the bread. <pause 0.4s>", [{ t: "timer", in: "20 min" }]),
  r("done", slack, "Type I'll be a bit late because the train broke down. <pause 0.4s>", [put({ w: "I'll be a bit late because the train broke down.", to: "cursor" })]),
  r("done", mail, "Put lunch on Friday in the subject. <pause 0.4s>", [put({ w: "Lunch on Friday", to: { box: "subject" } })]),
  r("done", nothing, "Tell me a joke. <pause 0.4s>", null, "Why did the cow cross the road? To get to the udder side.", { free: true }),
  r("done", page, "What does this page say about watering? <pause 0.4s>", [read("page")]),
  r("done", nothing, "What do you think I should cook tonight? <pause 2s>", null, "A veggie stir-fry", { free: true }),
  // The app's Now line.
  r("now line", slack, "Send crack on.", [put({ w: "Crack on.", to: "cursor" }), { t: "send" }]),
  r("now line", slack, "Paste my clipboard in French.", [put({ from: "clipboard", change: "in French", to: "cursor" })]),
  r("now line", slack, "Reply sounds good.", [put({ w: "Sounds good.", to: "cursor" })]),
  r("now line", mail, "Subject is trip, and in the message write I've booked the hotel.", [{ t: "data", w: { subject: "Trip", "message body": "I've booked the hotel." }, to: "form" }], "", { or: [[{ t: "data", w: { subject: "Trip", message: "I've booked the hotel." }, to: "form" }]] }),
  r("now line", mail, "Write see you Monday in the message.", [put({ w: "See you Monday.", to: { box: "message" } })], "", { or: [[put({ w: "See you Monday.", to: { box: "message body" } })]] }),
  r("now line", page, "Copy the main points of this.", [put({ from: "page", change: "the main points", to: "clipboard" })]),
  r("now line", page, "Read me this page.", [put({ from: "page", to: "voice" })]),
  r("now line", `Chrome, "Tomato - Wikipedia". 14 words selected on the page, not in a box. Clipboard: 5 words.`, "Copy this in Spanish.", [put({ from: "selection", change: "in Spanish", to: "clipboard" })]),
  r("now line", `Mail, "Re: Trip". 14 words selected in a box. Clipboard: empty.`, "Make this friendlier.", [put({ from: "selection", change: "friendlier", to: "selection" })]),
  r("now line", note, "Add butter and jam.", [put({ from: "box", change: "add butter and jam", to: "box" })], "", { or: [[put({ w: "Butter and jam", to: "end" })], [put({ w: "Butter and jam", to: "cursor" })], [put({ w: "Butter\nJam", to: "cursor" })], [put({ w: "Butter\nJam", to: "end" })]] }),
  r("now line", note, "Make this a tidy list.", [put({ from: "box", change: "a tidy list", to: "box" })]),
  r("now line", finder, "Copy the text of this.", [put({ from: "files", as: "text", to: "clipboard" })]),
  r("now line", finder, "What's this about?", [read("files")]),
  r("now line", finder, "Open this in Preview.", [put({ from: "files", to: { app: "Preview" } })], "", { or: [[{ t: "go", to: { app: "Preview", file: "budget.pdf" } }]] }),
  r("now line", nothing, "Copy call the dentist.", [put({ w: "Call the dentist.", to: "clipboard" })]),
  r("now line", nothing, "Read me what I copied.", [put({ from: "clipboard", to: "voice" })]),
  r("now line", nothing, "Open Safari.", [{ t: "go", to: { app: "Safari" } }]),
  r("now line", nothing, "Search for flights to Cyprus.", [{ t: "search", q: "flights to Cyprus" }]),
  r("now line", nothing, "Go to google.com.", [{ t: "go", u: "https://google.com" }]),
  r("now line", nothing, "What's seven times nine?", null, "63", { like: "^63$" }),
  r("now line", `Terminal, "dave — -zsh — 80×24". Nothing selected. Clipboard: empty.`, "Delete the logs folder.", null, "I won't make up commands.", {}),
  r("now line", nothing, "Stop listening.", [{ t: "stop" }]),
  r("now line", nothing, "What did we say about blueberries yesterday?", [{ t: "history", q: "blueberries" }]),
  r("dictation", nothing, "Copy this: buy milk, eggs and bread.", [put({ w: "Buy milk, eggs and bread.", to: "clipboard" })]),
  r("dictation", note, "Take a note, call the plumber about the boiler, done.", [put({ w: "Call the plumber about the boiler.", to: "cursor" })], "", { or: [[put({ w: "Call the plumber about the boiler.", to: "end" })], [put({ w: "Call the plumber about the boiler.", to: "clipboard" })]] }),
  r("dictation", nothing, "Take a note, call the plumber about the boiler, that's it.", [put({ w: "Call the plumber about the boiler.", to: "clipboard" })]),
  r("dictation", slack, "Write this: how's the wife, are you both coming on Saturday?", [put({ w: "How's the wife? Are you both coming on Saturday?", to: "cursor" })]),
  r("dictation", slack, "Send this, running ten minutes late.", [put({ w: "Running ten minutes late.", to: "cursor" }), { t: "send" }]),
  r("dictation", nothing, "Clean this up and copy it: um so basically the meeting is like moved to Thursday, I think, at ten.", [put({ w: "*", to: "clipboard" })]),
  r("dictation", nothing, "So the meeting is moved to Thursday and we need to bring the slides, copy all of that.", [put({ w: "The meeting is moved to Thursday and we need to bring the slides.", to: "clipboard" })]),
  r("now line", nothing, "Open a new tab.", [{ t: "keys", k: ["cmd+t"] }], "", { or: [[{ t: "go", u: "https://google.com" }], [{ t: "go", to: { tab: "new" } }], [{ t: "go", u: "about:blank" }]] }),
  // The time and timers.
  r("time", nothing, "What time is it?", null, "14:05", { like: "14[:. ]05|2[:. ]05|five past two" }),
  r("time", nothing, "What day is it?", null, "Wednesday", { like: "^wednesday\\W*$" }),
  r("time", nothing + " Timers: tea, 4 min left.", "How long's left on the tea?", null, "4 minutes", { like: "^(4|four) min" }),
  r("time", nothing + " Timers: tea, 4 min left; call Mum, at 18:00.", "Cancel the tea timer.", [{ t: "timer", x: "cancel", l: "tea" }]),
  r("time", nothing + " The tea timer is ringing.", "Stop.", [{ t: "timer", x: "cancel", l: "tea" }]),
  r("time", nothing + " The pasta timer is ringing.", "OK, thanks.", [{ t: "timer", x: "cancel", l: "pasta" }]),
  r("time", nothing, "Remind me to call Mum at six.\n(Code: that time is 18:00.)", [{ t: "timer", at: "18:00" }]),
  r("time", nothing, "Wake me at half past seven tomorrow.\n(Code: that time is 07:30.)", [{ t: "timer", at: "07:30" }]),
  // After a look, or a step that failed.
  then("after code", nothing, "What's on my clipboard?", [read("clipboard")], `clipboard: "Meet at gate B at 5, bring your passport"`, null, "Meet at gate B at 5, bring your passport", { like: "gate b" }),
  then("after code", nothing, "When is the thing I copied?", [read("clipboard")], `clipboard: "Meet at gate B at 5, bring your passport"`, null, "5", { like: "\\b(5|five)\\b" }),
  then("after code", page, "What does this page say about watering?", [read("page")], `page: "Watering\nWater little and often, about every two days, and always at the base of the plant.\nFeeding\nFeed weekly once the first fruit sets."`, null, "Water every two days, at the base of the plant.", { like: "two days|little and often" }),
  then("after code", `Mail, "Re: Trip". Cursor in a box with text. Clipboard: empty.`, "Does this sound rude?", [read("box")], `box: "No. I already told you twice. Sort it out."`, null, "Yes, a bit blunt.", { free: true }),
  then("after code", `Chrome, "Le Monde". 9 words selected on the page, not in a box. Clipboard: empty.`, "What does this mean in English?", [read("selection")], `selection: "Le train de Paris est encore en retard"`, null, "The train from Paris is late again", { like: "train.*late|late.*train|train.*delay" }),
  then("after code", nothing, "If my clipboard is in French, copy it in English.", [read("clipboard")], `clipboard: "Le train est en retard"`, [put({ from: "clipboard", change: "in English", to: "clipboard" })], "", { or: [[put({ w: "*", to: "clipboard" })]] }),
  then("after code", nothing, "Go to my Gmail tab.", [{ t: "go", to: { tab: "Gmail" } }], "no tab called Gmail.", null, "There's no Gmail tab. Want me to open Gmail?", { free: true }),
  then("after code", mail, "Put hello in the notes box.", [put({ w: "Hello", to: { box: "notes" } })], "no box called notes. Boxes here: To, Cc, Subject, Message body.", null, "There's no notes box here.", { free: true }),
  then("after code", nothing, "What did we say about blueberries yesterday?", [{ t: "history", q: "blueberries" }], `history: "You: how do I freeze blueberries? Beluga: Spread them on a tray, then bag them."`, null, "Freeze them on a tray, then bag them.", { like: "tray|freez" }),
  then("after code", nothing, "Search Netflix for baking shows.", [{ t: "search", in: "Netflix", q: "baking shows" }], "I don't know how to search Netflix. Sites I know: Google, Wikipedia, Amazon, eBay, YouTube, GitHub, Maps, DuckDuckGo.", null, "I can't search Netflix yet.", { free: true }),
];
