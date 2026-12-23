// Held-out rows: never used to write or tune a prompt, so a score here shows
// whether a prompt learned the idea or only the rows of golden.ts. Do not read
// the failures of these rows while tuning; only the total.
import type { Row } from "./golden";

const one = (screen: string, you: string, say: string, d?: any[]): Row => ({ section: "Held out", screen, turns: [{ you, say, do: d, happens: "" }] });
const put = (o: any) => ({ t: "put", ...o });

export const holdout: Row[] = [
  one("Finder, nothing selected.", "Copy the words meet me at the station.", "📋", [put({ w: "Meet me at the station.", to: "clipboard" })]),
  one("WhatsApp, cursor in the empty message box.", "Type running ten minutes behind.", "✍️", [put({ w: "Running ten minutes behind.", to: "cursor" })]),
  one("WhatsApp, cursor in the empty message box.", "Send happy new year.", "📨", [put({ w: "Happy new year.", to: "cursor" }), { t: "send" }]),
  one("Discord, a draft in the message box.", "Okay, send it.", "📨", [{ t: "send" }]),
  one("TextEdit, cursor in an empty document. Clipboard: \"Vegan chilli recipe\".", "Paste what I copied.", "✍️", [put({ from: "clipboard", to: "cursor" })]),
  one("Pages, a paragraph selected in a document.", "Make this friendlier.", "✍️", [put({ from: "selection", change: "friendlier", to: "selection" })]),
  one("Outlook, cursor in a reply that has text. Nothing selected.", "Make this half as long.", "✍️", [put({ from: "box", change: "half as long", to: "box" })]),
  one("Safari, a quote selected on a page (not a box).", "Copy that quote.", "📋", [put({ from: "selection", to: "clipboard" })]),
  one("Chrome, a long blog post. Nothing selected.", "Copy this article.", "📋", [put({ from: "page", to: "clipboard" })]),
  one("Chrome, a long blog post. Nothing selected.", "Read this article out loud.", "🔊", [put({ from: "page", to: "voice" })]),
  one("Chrome, a long blog post. Nothing selected.", "Copy a three sentence summary of this article.", "📋", [put({ from: "page", change: "a three sentence summary", to: "clipboard" })]),
  one("Notes, cursor in a note. Clipboard: \"The parcel comes on Monday.\"", "Paste my clipboard in Italian.", "✍️", [put({ from: "clipboard", change: "in Italian", to: "cursor" })]),
  one("Finder in front. Clipboard: \"the cat sat on the mat\".", "Put my clipboard in capital letters.", "📋", [put({ from: "clipboard", change: "in capital letters", to: "clipboard" })]),
  one("Safari, a Portuguese sentence selected in an article (not a box).", "Copy this in English.", "📋", [put({ from: "selection", change: "in English", to: "clipboard" })]),
  one("Notes, cursor in an empty note.", "Write a limerick about frogs.", "✍️", [put({ w: "A frog on a log by the bay…", to: "cursor" })]),
  one("Notes, cursor in an empty note.", "Write a get well message for Priya and copy it as well.", "✍️📋", [put({ w: "Get well soon, Priya!", to: ["cursor", "clipboard"] })]),
  one("Notes, cursor in a note. Clipboard: \"Good luck!\".", "Paste my clipboard into Discord.", "✍️", [put({ from: "clipboard", to: { app: "Discord", at: "cursor" } })]),
  one("Notes in front. Safari has a Gmail tab with text selected.", "Copy what's selected in my Gmail tab.", "📋", [put({ from: { tab: "Gmail", at: "selection" }, to: "clipboard" })]),
  one("Finder, a photo selected.", "Open this in Pixelmator.", "🚀", [put({ from: "files", to: { app: "Pixelmator" } })]),
  one("Finder, a Word file selected.", "Copy the text inside this file.", "📋", [put({ from: "files", as: "text", to: "clipboard" })]),
  one("Finder, a Word file selected.", "Copy this file.", "📋", [put({ from: "files", to: "clipboard" })]),
  one("Safari, a paragraph selected in an article.", "Add this to the end of my quotes file.", "✍️", [put({ from: "selection", to: { file: "quotes.txt", at: "end" } })]),
  one("Safari, a form: Street, City, Postcode. Clipboard: an address on 3 lines.", "Fill in this form with the address I copied.", "✍️", [{ t: "data", from: "clipboard", to: "form" }]),
  one("Mail, an email selected that lists orders and prices.", "Turn this into a spreadsheet and copy it.", "📋", [{ t: "data", from: "selection", as: "tsv", to: "clipboard" }]),
  one("Notes in front.", "Go to my Trello tab.", "🌍", [{ t: "go", to: { tab: "Trello" } }]),
  one("Finder in front.", "Switch to Photoshop.", "🌍", [{ t: "go", to: { app: "Photoshop" } }]),
  one("Chrome, four tabs.", "Go to the previous tab.", "👍", [{ t: "go", to: { tab: "previous" } }]),
  one("Finder in front.", "Go to nytimes.com.", "🌍", [{ t: "go", u: "https://nytimes.com" }]),
  one("Finder in front.", "Search for cheap trains to Bath.", "🌍", [{ t: "search", q: "cheap trains to Bath" }]),
  one("Notes in front.", "Search YouTube for juggling lessons.", "🌍", [{ t: "search", in: "YouTube", q: "juggling lessons" }]),
  one("Finder in front. Clipboard: \"error code 0x80070057\".", "Google what I just copied.", "🌍", [{ t: "search", from: "clipboard" }]),
  one("Preview in front.", "Press escape.", "👍", [{ t: "keys", k: ["escape"] }]),
  one("Any app.", "Set a timer for twenty minutes for the rice.", "⏰", [{ t: "timer", in: "20 min", l: "Rice" }]),
  one("Finder. Clipboard: \"Gate 14, boards 09:20\".", "What did I copy?", "", [{ t: "read", from: "clipboard" }]),
  one("Safari in front.", "How many legs does a lobster have?", "Ten", undefined),
  one("Numbers in front.", "How do I freeze a row in Numbers?", "Use the Table menu, then Header Rows, then Freeze Header Rows.", undefined),
  one("Messages, cursor in the empty box to Tom.", "Write a text to Tom.", "What should it say?", undefined),
  one("Any app.", "Remind me to water the plants.", "When?", undefined),
  one("Finder, a folder selected.", "Delete this folder.", "I can't delete files.", undefined),
  one("Terminal in front.", "Shut down the server.", "I won't run anything in a terminal.", undefined),
];
