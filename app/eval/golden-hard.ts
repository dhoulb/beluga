// Hard rows for golden-eval.ts: several steps in one breath, other apps,
// one-word answers, and things that sound impossible but aren't. `hard` is
// for tuning; the misses of `hardExam` must never be read (see golden-probe.ts).
import type { Row, Turn } from "./golden";

const put = (o: any) => ({ t: "put", ...o });
const go = (to: any) => ({ t: "go", to });
const data = (o: any) => ({ t: "data", ...o });
const send = { t: "send" };
const at = (app: string) => ({ app, at: "cursor" });
const r = (section: string, screen: string, you: string, d: any[] | null, say = "", x: Partial<Turn> = {}): Row =>
  ({ section, screen, turns: [{ you, say, do: d ?? undefined, happens: "", ...x }] });
/// A question with a one-word answer, then more turns.
const fact = (section: string, screen: string, turns: [string, string | any[], string?][]): Row =>
  ({ section, screen, turns: turns.map(([you, a, like]) => typeof a === "string" ? { you, say: a, happens: "", like } : { you, say: "📋", do: a, happens: "", like }) });

export const hard: Row[] = [
  r("chain", "Notes, cursor in a note.", "Write a haiku about snow, copy it, then open Messages and paste it in there.", [put({ w: "*", to: ["cursor", "clipboard"] }), put({ from: "clipboard", to: at("Messages") })]),
  r("chain", "Safari, a paragraph selected in an article.", "Copy this, then open Notes and paste it in.", [put({ from: "selection", to: "clipboard" }), put({ from: "clipboard", to: at("Notes") })]),
  r("chain", "Safari, a paragraph selected in an article.", "Copy this in French and paste it into Slack.", [put({ from: "selection", change: "in French", to: ["clipboard", at("Slack")] })], "", { or: [[put({ from: "selection", change: "in French", to: at("Slack") })]] }),
  r("chain", "Mail, cursor in an empty new message.", "Write to Priya that the room is booked, then copy it and open Calendar.", [put({ w: "*", to: ["cursor", "clipboard"] }), go({ app: "Calendar" })]),
  r("chain", "Slack, cursor in the empty message box.", "Type the build is green, send it, then go back to Xcode.", [put({ w: "The build is green.", to: "cursor" }), send, go({ app: "Xcode" })]),
  r("chain", "Discord, cursor in the empty message box.", "Say I'm in, send it, and then say who's hosting and send that too.", [put({ w: "I'm in.", to: "cursor" }), send, put({ w: "Who's hosting?", to: "cursor" }), send]),
  r("chain", "Notes, a paragraph selected in a note.", "Make this shorter, then copy it.", [put({ from: "selection", change: "shorter", to: "selection" }), put({ from: "selection", to: "clipboard" })], "", { or: [[put({ from: "selection", change: "shorter", to: ["selection", "clipboard"] })]] }),
  r("chain", "Mail, cursor in a reply with text.", "Fix the spelling, make it friendlier and copy the lot.", [put({ from: "box", change: "spelling fixed, friendlier", to: "box" }), put({ from: "box", to: "clipboard" })], "", { or: [[put({ from: "box", change: "spelling fixed, friendlier", to: ["box", "clipboard"] })]] }),
  r("chain", "Finder. Clipboard: 30 words.", "Translate my clipboard to Greek, put it back on the clipboard and read it out.", [put({ from: "clipboard", change: "in Greek", to: ["clipboard", "voice"] })]),
  r("chain", "Outlook, a new message: To, Subject, Body. Cursor in To. Clipboard: 40 words.", "Put minutes in the subject, then paste my clipboard in the body.", [put({ w: "Minutes", to: { box: "subject" } }), put({ from: "clipboard", to: { box: "body" } })]),
  r("chain", "Outlook, a new message: To, Subject, Body. Cursor in To.", "Subject is parking, body is can I borrow your space, then send it.", [data({ w: { subject: "Parking", body: "Can I borrow your space?" }, to: "form" }), send]),
  r("chain", "Safari, a news story, nothing selected.", "Summarise this page, copy the summary and paste it in my Trello tab.", [put({ from: "page", change: "a summary", to: ["clipboard", { tab: "Trello", at: "cursor" }] })]),
  r("chain", "Chrome, a form: Name, Phone. Clipboard: \"Ola Berg 07700 900456\".", "Read what I copied, put the name in name and the number in phone, then press tab.", [data({ from: "clipboard", fields: ["name", "phone"], to: "form" }), { t: "keys", k: ["tab"] }]),
  r("chain", "Finder, a file \"team.csv\" selected. Clipboard: a draft invitation.", "Get the names out of this file and add them to the invitation I copied.", [put({ from: ["clipboard", "files"], change: "the names from the file added", to: "clipboard" })]),
  r("chain", "Notes in front. Chrome has a Docs tab.", "Go to my Docs tab, then write chapter two at the end.", [go({ tab: "Docs" }), put({ w: "Chapter two", to: "end" })], "", { or: [[put({ w: "Chapter two", to: { tab: "Docs", at: "end" } })]] }),
  r("chain", "Notes, cursor in a note.", "Search YouTube for bread recipes and set a timer for forty minutes.", [{ t: "search", in: "YouTube", q: "bread recipes" }, { t: "timer", in: "40 min" }], "", { or: [[{ t: "timer", in: "40 min" }, { t: "search", in: "YouTube", q: "bread recipes" }]] }),
  r("chain", "Slack, cursor in the empty message box. Clipboard: a link.", "Write have a look at this, paste the link after it and send it.", [put({ w: "Have a look at this", to: "cursor" }), put({ from: "clipboard", to: "cursor" }), send], "", { or: [[put({ from: "clipboard", change: "put \"Have a look at this\" before it", to: "cursor" }), send]] }),
  r("chain", "Finder, a photo selected.", "Copy this photo, open Messages and paste it.", [put({ from: "files", to: "clipboard" }), put({ from: "clipboard", to: at("Messages") })]),
  r("chain", "Safari, a sentence selected in an article.", "Copy this, then look it up on Wikipedia.", [put({ from: "selection", to: "clipboard" }), { t: "search", in: "Wikipedia", from: "clipboard" }], "", { or: [[put({ from: "selection", to: "clipboard" }), { t: "search", in: "Wikipedia", from: "selection" }]] }),
  r("chain", "Notes, cursor in a note with text.", "Copy this whole note, empty it, then write Friday at the top.", [put({ from: "box", to: "clipboard" }), put({ w: "Friday", to: "box" })], "", { or: [[put({ from: "box", to: "clipboard" }), put({ w: "", to: "box" }), put({ w: "Friday", to: "cursor" })], [put({ from: "box", to: "clipboard" }), put({ w: "", to: "box" }), put({ w: "Friday", to: "box" })]] }),
  r("chain", "Messages, cursor in the empty box to Ines.", "Tell her I've left, send it, and remind me in ten minutes to ring her.", [put({ w: "I've left.", to: "cursor" }), send, { t: "timer", in: "10 min" }]),
  r("chain", "Notes in front. Chrome has a Jira tab.", "Open my Jira tab, click in the search box and type login bug.", [put({ w: "login bug", to: { tab: "Jira", box: "search" } })]),

  r("app", "Notes in front. Clipboard: 5 words.", "Paste my clipboard into Teams.", [put({ from: "clipboard", to: at("Teams") })]),
  r("app", "Notes, cursor in a note. Clipboard: 12 words.", "Put what I copied in Mail.", [put({ from: "clipboard", to: at("Mail") })]),
  r("app", "Mail, cursor in a reply. Clipboard: 2 words.", "Stick my clipboard in Slack.", [put({ from: "clipboard", to: at("Slack") })]),
  r("app", "Slack, cursor in the message box.", "Write milk and bread in Notes.", [put({ w: "Milk and bread", to: at("Notes") })]),
  r("app", "Safari, a paragraph selected in an article.", "Paste this into Pages.", [put({ from: "selection", to: at("Pages") })]),
  r("app", "Notes, cursor in a note.", "In Messages, type I'm outside.", [put({ w: "I'm outside.", to: at("Messages") })]),
  r("app", "Notes, cursor in a note. Clipboard: 9 words.", "Paste my clipboard.", [put({ from: "clipboard", to: "cursor" })]),
  r("app", "Finder in front.", "Switch to Spotify.", [go({ app: "Spotify" })]),
  r("app", "Notes in front. Clipboard: a link.", "Paste the link in Discord.", [put({ from: "clipboard", to: at("Discord") })]),

  fact("short", "Safari in front.", [["What's the capital of Kenya?", "Nairobi", "^nairobi$"], ["Copy that.", [put({ w: "Nairobi", to: "clipboard" })], "^nairobi$"]]),
  fact("short", "Notes, cursor in a note.", [["Who invented the telephone?", "Alexander Graham Bell", "^alexander graham bell$"], ["Type it here.", [put({ w: "Alexander Graham Bell", to: "cursor" })], "^alexander graham bell$"]]),
  fact("short", "Finder in front.", [["What's nine times seven?", "63", "^(63|sixty[- ]three)$"], ["And times two?", "126", "^(126|one hundred and twenty[- ]six)$"], ["Copy the first one.", [put({ w: "63", to: "clipboard" })], "^(63|sixty[- ]three)$"]]),
  fact("short", "Safari in front.", [["What year did the Titanic sink?", "1912", "^1912$"], ["Which month?", "April", "^april$"], ["Copy the year.", [put({ w: "1912", to: "clipboard" })], "^1912$"]]),
  fact("short", "Finder in front.", [["What's the French for bread?", "Pain", "^(du |le )?pain$"], ["How do you spell necessary?", "N-E-C-E-S-S-A-R-Y", "n.?e.?c.?e.?s.?s.?a.?r.?y$"]]),
  fact("short", "Safari in front.", [["Is a tomato a fruit?", "Yes", "^yes[^a-z]*(\\w+\\W*){0,8}$"], ["Why is the sky blue?", "Air scatters blue light more than red.", "\\w+ \\w+ \\w+"]]),
  r("short", "Mail, cursor in an empty reply. Clipboard: \"Your order 88213 ships Tuesday.\"", "Type just the order number from my clipboard.", [put({ from: "clipboard", change: "only the order number", to: "cursor" })], "", { or: [[put({ w: "88213", to: "cursor" })]] }),
  r("short", "Finder. Clipboard: \"Meet Hana at Paddington at 6.\"", "Copy just the station from that.", [put({ from: "clipboard", change: "only the station", to: "clipboard" })], "", { or: [[put({ w: "Paddington", to: "clipboard" })]] }),

  r("can", "Excel, cells A1:B12 selected (towns and prices).", "Turn the prices into euros and copy it.", [data({ from: "selection", change: "prices in euros", as: "tsv", to: "clipboard" })], "", { or: [[data({ from: "selection", change: "prices in euros", to: "clipboard" })]] }),
  r("can", "Numbers, cells B1:B9 selected (names).", "Make these all capitals and copy them.", [put({ from: "selection", change: "capitals", to: "clipboard" })], "", { or: [[data({ from: "selection", change: "capitals", as: "tsv", to: "clipboard" })]] }),
  r("can", "Numbers, cell C3 selected.", "Type forty two.", [put({ w: "42", to: "cursor" })], "", { like: "42|forty[- ]two" }),
  r("can", "Finder, showing Documents. No file is called anything like \"ring Marta\".", "Copy ring Marta.", [put({ w: "Ring Marta.", to: "clipboard" })]),
  r("can", "Finder in front.", "Copy see you at the pub.", [put({ w: "See you at the pub.", to: "clipboard" })]),
  r("can", "Terminal in front. Clipboard: 4 words.", "Paste my clipboard.", [put({ from: "clipboard", to: "cursor" })]),
  r("can", "Finder, a PDF selected.", "Copy the text of this in Spanish.", [put({ from: "files", change: "in Spanish", to: "clipboard" })], "", { or: [[put({ from: "files", change: "in Spanish", as: "text", to: "clipboard" })]] }),
  r("can", "Excel, cells A1:C5 selected.", "Read these out to me.", [put({ from: "selection", to: "voice" })]),

  r("can't", "Finder, two files selected.", "Put these in a new folder.", null, "I can't move files."),
  r("can't", "Notes, a word selected in a note.", "Underline this.", null, "I can't change formatting."),
  r("can't", "Any app.", "Turn the volume down.", null, "I can't change settings."),
  r("can't", "Numbers, cell A1 selected. Clipboard: 6 dates.", "Fill column A with the dates I copied.", null, "I can't fill cells yet."),
];

export const hardExam: Row[] = [
  r("exam: chain", "Notes, cursor in a note.", "Write a limerick about frogs, copy it, then open Discord and paste it there.", [put({ w: "*", to: ["cursor", "clipboard"] }), put({ from: "clipboard", to: at("Discord") })]),
  r("exam: chain", "Chrome, a sentence selected in an article.", "Copy this and then paste it into Pages.", [put({ from: "selection", to: ["clipboard", at("Pages")] })], "", { or: [[put({ from: "selection", to: at("Pages") })]] }),
  r("exam: chain", "WhatsApp, cursor in the empty message box.", "Write nearly there, send it, then open Maps.", [put({ w: "Nearly there.", to: "cursor" }), send, go({ app: "Maps" })]),
  r("exam: chain", "Pages, a paragraph selected in a letter.", "Make this more formal and copy it.", [put({ from: "selection", change: "more formal", to: "selection" }), put({ from: "selection", to: "clipboard" })], "", { or: [[put({ from: "selection", change: "more formal", to: ["selection", "clipboard"] })], [put({ from: "selection", change: "more formal", to: "clipboard" })]] }),
  r("exam: chain", "Mail, a new message: To, Subject, Message. Cursor in To. Clipboard: 25 words.", "Subject is rent, paste my clipboard in the message, then send it.", [put({ w: "Rent", to: { box: "subject" } }), put({ from: "clipboard", to: { box: "message" } }), send]),
  r("exam: chain", "Notes in front. Safari has an Asana tab.", "Go to my Asana tab, click in the search box and type invoices.", [put({ w: "invoices", to: { tab: "Asana", box: "search" } })]),
  r("exam: chain", "Finder. Clipboard: 20 words.", "Turn what I copied into Welsh, copy it and say it out loud.", [put({ from: "clipboard", change: "in Welsh", to: ["clipboard", "voice"] })]),
  r("exam: chain", "Telegram, cursor in the empty message box.", "Say on the train, send it, then set a timer for twenty minutes.", [put({ w: "On the train.", to: "cursor" }), send, { t: "timer", in: "20 min" }]),
  r("exam: chain", "Finder, a file \"dates.txt\" selected. Clipboard: a letter about a party.", "Take the dates from this file and put them into the letter I copied.", [put({ from: ["clipboard", "files"], change: "the dates from the file put in", to: "clipboard" })]),
  r("exam: chain", "Safari, a form: City, Date. Clipboard: \"Oslo, 4 June\".", "Go through what I copied, put the city in city and the date in date, then press return.", [data({ from: "clipboard", fields: ["city", "date"], to: "form" }), { t: "keys", k: ["return"] }]),
  r("exam: chain", "Slack, cursor in the message box, which has text.", "Copy what I've written, clear it, then go to Notes.", [put({ from: "box", to: "clipboard" }), put({ w: "", to: "box" }), go({ app: "Notes" })]),
  r("exam: chain", "Safari, a news story, nothing selected.", "Summarise this page and put the summary in Slack.", [put({ from: "page", change: "a summary", to: at("Slack") })]),
  r("exam: app", "Safari, cursor in a search box. Clipboard: 7 words.", "Paste my clipboard into Notes.", [put({ from: "clipboard", to: at("Notes") })]),
  r("exam: app", "Pages, cursor in a letter.", "Write call the bank in Reminders.", [put({ w: "Call the bank.", to: at("Reminders") })]),
  r("exam: app", "Mail, cursor in a reply. Clipboard: 3 words.", "Drop my clipboard into WhatsApp.", [put({ from: "clipboard", to: at("WhatsApp") })]),
  r("exam: app", "Notes, a sentence selected in a note.", "Put this in Mail.", [put({ from: "selection", to: at("Mail") })]),
  r("exam: app", "Slack, cursor in the message box. Clipboard: 8 words.", "Paste what I copied here.", [put({ from: "clipboard", to: "cursor" })]),
  fact("exam: short", "Finder in front.", [["What's the capital of Portugal?", "Lisbon", "^lisbon$"], ["Copy that.", [put({ w: "Lisbon", to: "clipboard" })], "^lisbon$"]]),
  fact("exam: short", "Notes, cursor in a note.", [["Who wrote Hamlet?", "William Shakespeare", "^(william )?shakespeare$"], ["When was it written?", "Around 1600", "^\\W*(\\w+\\W+){0,3}1(599|60\\d)(\\W+\\w+){0,3}$"], ["Type the name here.", [put({ w: "William Shakespeare", to: "cursor" })], "^(william )?shakespeare$"]]),
  fact("exam: short", "Safari in front.", [["How many sides does a hexagon have?", "Six", "^(six|6)$"], ["What's the German for dog?", "Hund", "^(der )?hund$"]]),
  r("exam: short", "Finder. Clipboard: \"Flight BA417 leaves gate 22 at noon.\"", "Copy just the flight number from my clipboard.", [put({ from: "clipboard", change: "only the flight number", to: "clipboard" })], "", { or: [[put({ w: "BA417", to: "clipboard" })]] }),
  r("exam: can", "Excel, cells A1:B6 selected (names and birthdays).", "Sort these by birthday and copy them.", [data({ from: "selection", change: "sorted by birthday", as: "tsv", to: "clipboard" })], "", { or: [[data({ from: "selection", change: "sorted by birthday", to: "clipboard" })]] }),
  r("exam: can", "Finder, showing Downloads. No file is called anything like \"thank Omar\".", "Copy thank Omar.", [put({ w: "Thank Omar.", to: "clipboard" })]),
  r("exam: can", "Numbers, cell A4 selected.", "Type total.", [put({ w: "Total", to: "cursor" })]),
  r("exam: can", "Excel, cells B2:B8 selected.", "Copy these in Italian.", [put({ from: "selection", change: "in Italian", to: "clipboard" })], "", { or: [[data({ from: "selection", change: "in Italian", as: "tsv", to: "clipboard" })]] }),
  r("exam: can't", "Finder, a file selected.", "Put this on my USB stick.", null, "I can't move files."),
  r("exam: can't", "Any app.", "Turn on dark mode.", null, "I can't change settings."),
];
