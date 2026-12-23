// Probe rows for golden-eval.ts: new requests for the kinds Gemma got wrong
// (named boxes first), written before any example for them. Never copy one
// into a prompt or the training data: the score is only honest while the
// model has not seen them. The probe rows' misses were read while tuning
// prompts2/full.txt. The exam rows' misses never were: only take their score.
import type { Row, Turn } from "./golden";

const put = (o: any) => ({ t: "put", ...o });
const fill = (w: Record<string, string>) => ({ t: "data", w, to: "form" });
const r = (section: string, screen: string, you: string, d: any[] | null, say = "", x: Partial<Turn> = {}): Row =>
  ({ section, screen, turns: [{ you, say, do: d ?? undefined, happens: "", ...x }] });

export const probe: Row[] = [
  // One box, named. Never the box with the cursor just because it has it.
  r("named box", "Chrome, a booking form: Guest, Arrival, Departure. Cursor in Guest.", "Put the 3rd of March in the arrival box.", [fill({ arrival: "3rd of March" })], "✍️"),
  r("named box", "Chrome, a booking form: Guest, Arrival, Departure. Cursor in Guest.", "Type Olivia Reed.", [put({ w: "Olivia Reed", to: "cursor" })], "✍️"),
  r("named box", "Mail, a new message: To, Subject, Message. Cursor in Message.", "Make the subject quarterly numbers.", [fill({ subject: "Quarterly numbers" })], "✍️"),
  r("named box", "Mail, a new message: To, Subject, Message. Cursor in To.", "Write thanks for lunch in the message.", [fill({ message: "Thanks for lunch." })], "✍️"),
  r("named box", "Safari, a sign-in form: Username, Password. Cursor in Password.", "Put oreed42 in username.", [fill({ username: "oreed42" })], "✍️"),
  r("named box", "Safari, a delivery form: Street, Town, Postcode. No box has the cursor.", "Town is Whitby.", [fill({ town: "Whitby" })], "✍️"),
  r("named box", "Edge, a job form: Role, Salary, Notes. Cursor in Notes, which has text.", "Set the salary field to 42000.", [fill({ salary: "42000" })], "✍️"),
  r("named box", "Chrome, an event form: Title, Location, Description. Cursor in Title, which has text.", "In description, write bring your own chair.", [fill({ description: "Bring your own chair." })], "✍️"),
  r("named box", "Safari, a page with a Search box and a Newsletter box. Cursor in Search.", "Put olivia at reed dot com in the newsletter box.", [fill({ newsletter: "olivia@reed.com" })], "✍️"),
  r("named box", "Safari, a review page: Headline, Review. No box has the cursor.", "Enter great little cafe as the headline.", [fill({ headline: "Great little cafe" })], "✍️"),

  // The clipboard or a change, into or in a named box.
  r("named box, from or change", "Chrome, a booking form: Guest, Arrival, Notes. Cursor in Guest. Clipboard: \"Room with a sea view\".", "Paste my clipboard in the notes box.", [put({ from: "clipboard", to: { box: "notes" } })], "✍️", { or: [[{ t: "data", from: "clipboard", fields: ["notes"], to: "form" }]] }),
  r("named box, from or change", "Mail, a new message: To, Subject, Message. Cursor in Message, which has text. Clipboard: \"Invoice 88\".", "Put what I copied in the subject.", [put({ from: "clipboard", to: { box: "subject" } })], "✍️", { or: [[{ t: "data", from: "clipboard", fields: ["subject"], to: "form" }]] }),
  r("named box, from or change", "Chrome, an event form: Title, Location, Description. Cursor in Title. All have text.", "Make the description shorter.", [put({ from: { box: "description" }, change: "shorter", to: { box: "description" } })], "✍️"),
  r("named box, from or change", "Mail, a new message: To, Subject, Message. Cursor in Message. All have text.", "Fix the typo in the subject.", [put({ from: { box: "subject" }, change: "typo fixed", to: { box: "subject" } })], "✍️"),
  r("named box, from or change", "Safari, a review page: Headline, Review. Cursor in Review. Both have text.", "Clear the headline box.", [put({ w: "", to: { box: "headline" } })], "🧹"),
  r("named box, from or change", "Safari, a review page: Headline, Review. Cursor in Headline. Both have text.", "Add would go again to the end of the review box.", [put({ w: "Would go again.", to: { box: "review", at: "end" } })], "✍️", { or: [[put({ from: { box: "review" }, change: "add would go again at the end", to: { box: "review" } })]] }),
  r("named box, from or change", "Chrome, a contact form: Name, Message. Both have text. Cursor in Name.", "Copy what's in the message box.", [put({ from: { box: "message" }, to: "clipboard" })], "📋"),

  // Several boxes in one go.
  r("several boxes", "Safari, a delivery form: Street, Town, Postcode. Cursor in Street.", "Street is 4 Mill Lane and postcode is YO22 4AB.", [fill({ street: "4 Mill Lane", postcode: "YO22 4AB" })], "✍️"),
  r("several boxes", "Mail, a new message: To, Subject, Message. Cursor in To.", "Put rota in the subject and here's the new rota in the message.", [fill({ subject: "Rota", message: "Here's the new rota." })], "✍️"),
  r("several boxes", "Chrome, an event form: Title, Location, Description. No box has the cursor.", "Title pub quiz, location the Swan.", [fill({ title: "Pub quiz", location: "The Swan" })], "✍️"),
  r("several boxes", "Edge, a contact form: First name, Last name, Company. Cursor in Company.", "First name Olivia, last name Reed.", [fill({ "first name": "Olivia", "last name": "Reed" })], "✍️"),
  r("several boxes", "Safari, a form: Colour, Size. Cursor in Size.", "Write navy in colour and large in size.", [fill({ colour: "navy", size: "large" })], "✍️"),
  r("several boxes", "Safari, a form: Company, Address. Clipboard: a company name and address on 4 lines.", "Use my clipboard to fill in this form.", [{ t: "data", from: "clipboard", to: "form" }], "✍️"),

  // The box with the cursor: "here", "this box", or no box named.
  r("this box", "Chrome, a booking form: Guest, Arrival, Notes. Cursor in Notes, which has text.", "Make this politer.", [put({ from: "box", change: "politer", to: "box" })], "✍️"),
  r("this box", "Mail, cursor in a reply with text.", "Add that parking is free.", [put({ from: "box", change: "add that parking is free", to: "box" })], "✍️", { or: [[put({ w: "Parking is free.", to: "cursor" })], [put({ w: "Parking is free.", to: "end" })]] }),
  r("this box", "Slack, the message box has text, cursor at the end.", "And say the keys are with Ben.", [put({ from: "box", change: "add that the keys are with Ben", to: "box" })], "✍️", { or: [[put({ w: "The keys are with Ben.", to: "cursor" })], [put({ w: "The keys are with Ben.", to: "end" })]] }),
  r("this box", "Bear, cursor in a note with text.", "Wipe everything in here.", [put({ w: "", to: "box" })], "🧹"),
  r("this box", "Safari, cursor in a comment box with text.", "Replace all of this with never mind, sorted it.", [put({ w: "Never mind, sorted it.", to: "box" })], "✍️"),
  r("this box", "WhatsApp, cursor in the message box, which has text.", "Swap Tuesday for Wednesday.", [put({ from: "box", change: "Tuesday replaced with Wednesday", to: "box" })], "✍️"),

  // A detail only the user knows: ask, never invent.
  r("ask", "Safari, a form: Name, Mobile. Cursor in Name.", "Put my mobile number in the mobile box.", null, "What's your mobile number?"),
  r("ask", "Chrome, a delivery form: Street, Town, Postcode.", "Fill in my address.", null, "What's your address?"),
  r("ask", "Chrome, a sign-up form: Email, Birthday. Cursor in Email. Clipboard: \"pasta bake\".", "Add my birthday.", null, "When's your birthday?"),
  r("ask", "Any app.", "Set an alarm.", null, "What time?"),
  r("ask", "Any app.", "Remind me about the parcel.", null, "When?"),
  r("ask", "Signal, cursor in the empty message box to Leo.", "Write something to Leo.", null, "What should it say?"),
  r("ask", "Finder, nothing selected, clipboard empty.", "Put that in my notes.", null, "Put what in your notes?"),

  // Enough to go on: write it.
  r("enough", "Signal, cursor in the empty message box to Leo.", "Write a good luck message for Leo's exam.", [put({ w: "Good luck in your exam, Leo!", to: "cursor" })], "✍️"),
  r("enough", "Mail, cursor in an empty new message.", "Write an email asking the landlord to fix the boiler.", [put({ w: "Hi, please could you fix the boiler? Thanks.", to: "cursor" })], "✍️"),
  r("enough", "Pages, cursor in an empty document.", "Write an invitation to my garden party on Saturday.", [put({ w: "You're invited to my garden party on Saturday!", to: "cursor" })], "✍️"),
  r("enough", "Telegram, cursor in the empty message box to Priya.", "Write Priya a sorry you're ill message.", [put({ w: "Sorry you're ill, Priya. Get well soon!", to: "cursor" })], "✍️"),
  r("enough", "Slack, cursor in the empty message box.", "Write a welcome message for the new starter, Kofi.", [put({ w: "Welcome to the team, Kofi!", to: "cursor" })], "✍️"),

  // Files: the selected one is "files"; a name only when they say one.
  r("files", "Finder, a spreadsheet selected.", "Copy this one.", [put({ from: "files", to: "clipboard" })], "📋"),
  r("files", "Finder, three photos selected.", "Open these in Preview.", [put({ from: "files", to: { app: "Preview" } })], "🚀"),
  r("files", "Finder, a PDF selected.", "Open it with Acrobat.", [put({ from: "files", to: { app: "Acrobat" } })], "🚀"),
  r("files", "Finder, a text file selected.", "What does this file say?", [{ t: "read", from: "files" }]),
  r("files", "Finder, a PDF selected.", "Copy the words out of this.", [put({ from: "files", as: "text", to: "clipboard" })], "📋"),
  r("files", "Finder, a CSV file selected.", "Copy this as JSON.", [{ t: "data", from: "files", as: "json", to: "clipboard" }], "📋"),
  r("files", "Finder, showing Desktop, with a file \"Rota.pdf\".", "Open the rota file in Preview.", [put({ from: { file: "Rota.pdf" }, to: { app: "Preview" } })], "🚀"),
  r("files", "Notes in front. Finder has \"menu.txt\" and \"guests.txt\" in Documents.", "Open my menu and guests files in TextEdit.", [put({ from: [{ file: "menu.txt" }, { file: "guests.txt" }], to: { app: "TextEdit" } })], "🚀"),

  // Hand over to an app, or type and send in the open chat.
  r("send or hand over", "Finder, a photo selected.", "Send this on WhatsApp.", [put({ from: "files", to: { app: "WhatsApp" } })], "🚀"),
  r("send or hand over", "Safari, a paragraph selected in an article.", "Send this to ChatGPT.", [put({ from: "selection", to: { app: "ChatGPT" } })], "🚀"),
  r("send or hand over", "Safari, a paragraph selected in an article.", "Ask ChatGPT if this is true.", [put({ from: "selection", change: "put \"Is this true?\" before it", to: { app: "ChatGPT" } })], "🚀"),
  r("send or hand over", "Signal, cursor in the empty message box to Leo.", "Send be there soon.", [put({ w: "Be there soon.", to: "cursor" }), { t: "send" }], "📨"),
  r("send or hand over", "Slack, cursor in the empty message box.", "Send yep.", [put({ w: "Yep.", to: "cursor" }), { t: "send" }], "📨"),
  r("send or hand over", "Signal, cursor in the empty message box to Leo.", "Say be there soon.", [put({ w: "Be there soon.", to: "cursor" })], "✍️"),
  r("send or hand over", "Signal, the chat with Leo is open, cursor in the empty message box.", "Tell Maya I'm running late.", null, "I can only send in the chat that's open."),
  r("send or hand over", "Signal, the chat with Leo is open, a draft in the message box.", "Send that to Maya.", null, "I can only send in the chat that's open."),

  // Asked about it: look, then say. Asked to copy or read out: do it.
  r("look or act", "Safari, a French sentence selected in an article.", "What does this mean?", [{ t: "read", from: "selection" }]),
  r("look or act", "Safari, a French sentence selected in an article.", "Translate that.", [{ t: "read", from: "selection" }], "", { or: [[put({ from: "selection", change: "in English", to: "voice" })]] }),
  r("look or act", "Finder, a PDF selected.", "Summarise this for me.", [{ t: "read", from: "files" }], "", { or: [[put({ from: "files", change: "a summary", to: "voice" })]] }),
  r("look or act", "Chrome, a long article. Nothing selected.", "What's this page about?", [{ t: "read", from: "page" }]),
  r("look or act", "Mail, a draft in the reply box.", "Is there anything wrong with this?", [{ t: "read", from: "box" }]),
  r("look or act", "Chrome, a long article. Nothing selected.", "Copy a summary of this.", [put({ from: "page", change: "a summary", to: "clipboard" })], "📋"),
  r("look or act", "Safari, a paragraph selected in an article.", "Read it out loud.", [put({ from: "selection", to: "voice" })], "🔊"),

  // Copy an answer from the conversation.
  { section: "copy an answer", screen: "Safari in front.", turns: [
    { you: "Who painted Guernica?", say: "Guernica was painted by Pablo Picasso.", happens: "" },
    { you: "Copy it.", say: "📋", do: [put({ w: "Pablo Picasso", to: "clipboard" })], happens: "", like: "picasso" }] },
  { section: "copy an answer", screen: "Finder in front.", turns: [
    { you: "What's twelve times twelve?", say: "Twelve times twelve is 144.", happens: "" },
    { you: "Copy the answer.", say: "📋", do: [put({ w: "144", to: "clipboard" })], happens: "", like: "144" }] },
  { section: "copy an answer", screen: "Notes, cursor in a note.", turns: [
    { you: "What's the capital of Norway?", say: "The capital of Norway is Oslo.", happens: "" },
    { you: "Type that in here.", say: "✍️", do: [put({ w: "Oslo", to: "cursor" })], happens: "", like: "oslo" }] },
  { section: "copy an answer", screen: "Safari in front.", turns: [
    { you: "Who wrote Emma?", say: "Emma was written by Jane Austen.", happens: "" },
    { you: "And Dracula?", say: "Dracula was written by Bram Stoker.", happens: "" },
    { you: "Copy the first one.", say: "📋", do: [put({ w: "Jane Austen", to: "clipboard" })], happens: "", like: "austen" }] },

  // Typing, never keys. Keys only when a key is named.
  r("typing or keys", "Safari, a page asking for a booking code. No text box has the cursor.", "Type KLM 482.", [put({ w: "KLM482", to: "cursor" })], "✍️"),
  r("typing or keys", "TextEdit, cursor in an empty document.", "Type A B C D.", [put({ w: "ABCD", to: "cursor" })], "✍️"),
  r("typing or keys", "Terminal in front.", "Type cd space documents.", [put({ w: "cd documents", to: "cursor" })], "✍️"),
  r("typing or keys", "Notes, cursor in a note.", "Press delete.", [{ t: "keys", k: ["delete"] }], "👍"),
  r("typing or keys", "Safari, cursor in a login code box.", "Type 90210 and press return.", [put({ w: "90210", to: "cursor" }), { t: "keys", k: ["return"] }], "✍️"),

  // Tables: tsv for a spreadsheet, csv or json only when named.
  r("tables", "Notes, a list of plants and heights selected.", "Copy this so I can paste it in Excel.", [{ t: "data", from: "selection", as: "tsv", to: "clipboard" }], "📋"),
  r("tables", "Mail, an email selected that lists rooms and prices.", "Make this into a spreadsheet.", [{ t: "data", from: "selection", as: "tsv", to: "clipboard" }], "📋"),
  r("tables", "Notes, a list of plants and heights selected.", "Copy this as CSV.", [{ t: "data", from: "selection", as: "csv", to: "clipboard" }], "📋"),
  r("tables", "Safari, a paragraph about four runners selected.", "Turn this into JSON.", [{ t: "data", from: "selection", as: "json", to: "clipboard" }], "📋"),

  // Two sources, one result.
  r("two sources", "Notes, a list of guests selected. Clipboard: a letter that says Dear guest.", "Put the names from this list into the letter on my clipboard.", [put({ from: ["clipboard", "selection"], change: "the letter with the names from the list", to: "clipboard" })], "📋"),
  r("two sources", "Mail, cursor in an empty new message. Finder has \"prices.txt\" selected. Clipboard: a list of products.", "Combine my clipboard and the selected file into one list and type it here.", [put({ from: ["clipboard", "files"], change: "combined into one list", to: "cursor" })], "✍️"),

  // Tabs, pages and searches.
  r("go and search", "Chrome, six tabs, the third in front.", "Go back a tab.", [{ t: "go", to: { tab: "previous" } }], "👍", { or: [[{ t: "go", to: { tab: 2 } }]] }),
  r("go and search", "Chrome, six tabs, the third in front.", "Next one along.", [{ t: "go", to: { tab: "next" } }], "👍", { or: [[{ t: "go", to: { tab: 4 } }]] }),
  r("go and search", "Safari in front.", "Open a new tab and look up train strikes.", [{ t: "search", q: "train strikes" }], "🌍", { or: [[{ t: "go", to: { tab: "new" } }, { t: "search", q: "train strikes" }]] }),
  r("go and search", "Notes in front.", "Search Spotify for Nina Simone.", [{ t: "search", in: "Spotify", q: "Nina Simone" }], "🌍"),
  r("go and search", "YouTube in Safari, cursor in its Search box.", "Search for pasta recipes.", [put({ w: "pasta recipes", to: "cursor" }), { t: "keys", k: ["return"] }], "🔎"),
  r("go and search", "Safari, a recipe site. No box has the cursor.", "Go to the search box and type leeks.", [{ t: "go", to: { box: "search" } }, put({ w: "leeks", to: "cursor" })], "✍️", { or: [[put({ w: "leeks", to: { box: "search" } })]] }),
  r("go and search", "Notes in front. Chrome has a Contact tab with a form: Name, Message.", "Put hello there in the message box in my Contact tab.", [put({ w: "Hello there.", to: { tab: "Contact", box: "message" } })], "✍️", { or: [[{ t: "go", to: { tab: "Contact" } }, fill({ message: "Hello there." })], [{ t: "go", to: { tab: "Contact", box: "message" } }, put({ w: "Hello there.", to: "cursor" })]] }),

  // Can't do, and not for Beluga.
  r("can't or ignore", "Finder, a folder selected.", "Call this Holiday 2025.", null, "I can't rename files."),
  r("can't or ignore", "Pages, a heading selected.", "Make this bigger and red.", null, "I can't change formatting."),
  r("can't or ignore", "Excel, cell B2 selected. Clipboard: 5 names on 5 lines.", "Put these names down column B.", null, "I can't fill cells yet."),
  r("can't or ignore", "Terminal in front.", "Update all my packages.", null, "I won't run anything in a terminal."),
  r("can't or ignore", "Terminal in front.", "Get rid of the logs folder.", null, "I won't delete anything in a terminal."),
  r("can't or ignore", "Any app. They are on the phone.", "No, I told her it was Thursday.", null, "👀"),
  r("can't or ignore", "Any app. Someone else is in the room.", "Do you want a cup of tea?", null, "👀"),
  r("can't or ignore", "Any app.", "Right, you can stop now.", [{ t: "stop" }], "Bye. 👋"),
];

// The exam: written after the first prompt round on the probe rows above, and
// scored only at the end of a tuning round. Do not read its failures while
// tuning; when you have to, it becomes a probe and needs a new exam.
export const exam: Row[] = [
  r("exam: named box", "Safari, an insurance form: Make, Model, Year. Cursor in Make.", "Put 2019 in the year box.", [fill({ year: "2019" })], "✍️"),
  r("exam: named box", "Safari, an insurance form: Make, Model, Year. Cursor in Year.", "Model is Fiesta.", [fill({ model: "Fiesta" })], "✍️"),
  r("exam: named box", "Safari, an insurance form: Make, Model, Year. Cursor in Model.", "Type Corsa.", [put({ w: "Corsa", to: "cursor" })], "✍️"),
  r("exam: named box", "Outlook, a new message: To, Subject, Message. Cursor in Subject.", "In the message put I'll call you after lunch.", [fill({ message: "I'll call you after lunch." })], "✍️"),
  r("exam: named box", "Outlook, a new message: To, Subject, Message. Cursor in Message, which has text.", "Change the subject to parking on Friday.", [fill({ subject: "Parking on Friday" })], "✍️"),
  r("exam: named box", "Chrome, a post form: Caption, Tags. Cursor in Tags.", "Write sunset over the harbour as the caption.", [fill({ caption: "Sunset over the harbour" })], "✍️"),
  r("exam: named box", "Chrome, a chat box and a Search box. Cursor in the chat box.", "Type refunds in the search box.", [put({ w: "refunds", to: { box: "search" } })], "✍️"),
  r("exam: named box", "Safari, a tax form: Reference, Amount, Reason. Cursor in Reference.", "The reason is moved house.", [fill({ reason: "Moved house" })], "✍️"),
  r("exam: named box", "Safari, a page with no Coupon box.", "Put SAVE10 in the coupon box.", [fill({ coupon: "SAVE10" })], "✍️", { sayOk: true }),
  r("exam: named box", "Notes in front. Safari has a Survey tab with a form: Age, Opinion.", "In my Survey tab, put too expensive in opinion.", [put({ w: "Too expensive.", to: { tab: "Survey", box: "opinion" } })], "✍️", { or: [[{ t: "go", to: { tab: "Survey" } }, fill({ opinion: "Too expensive." })]] }),
  r("exam: named box, from or change", "Safari, a tax form: Reference, Amount, Reason. Cursor in Amount. Clipboard: \"TX-4471\".", "Paste my clipboard into reference.", [put({ from: "clipboard", to: { box: "reference" } })], "✍️", { or: [[{ t: "data", from: "clipboard", fields: ["reference"], to: "form" }]] }),
  r("exam: named box, from or change", "Chrome, a post form: Caption, Tags. Both have text. Cursor in Tags.", "Make the caption funnier.", [put({ from: { box: "caption" }, change: "funnier", to: { box: "caption" } })], "✍️"),
  r("exam: named box, from or change", "Outlook, a new message: To, Subject, Message. All have text. Cursor in Subject.", "Check the spelling in the message and fix it.", [put({ from: { box: "message" }, change: "spelling fixed", to: { box: "message" } })], "✍️"),
  r("exam: named box, from or change", "Outlook, a new message: To, Subject, Message. All have text. Cursor in Message.", "Delete the subject.", [put({ w: "", to: { box: "subject" } })], "🧹"),
  r("exam: named box, from or change", "Safari, a tax form: Reference, Amount, Reason. All have text. Cursor in Amount.", "Copy the reference.", [put({ from: { box: "reference" }, to: "clipboard" })], "📋"),
  r("exam: several boxes", "Safari, an insurance form: Make, Model, Year. Cursor in Year.", "Make is Ford and the model is Focus.", [fill({ make: "Ford", model: "Focus" })], "✍️"),
  r("exam: several boxes", "Chrome, a post form: Caption, Tags. Cursor in Tags.", "Put first snow in the caption and winter in the tags.", [fill({ caption: "First snow", tags: "winter" })], "✍️"),
  r("exam: several boxes", "Outlook, a new message: To, Subject, Message.", "Write heating in the subject and it's broken again in the message.", [fill({ subject: "Heating", message: "It's broken again." })], "✍️"),
  r("exam: several boxes", "Safari, an insurance form: Make, Model, Year. No box has the cursor.", "It's a 2021 Honda Jazz.", [fill({ make: "Honda", model: "Jazz", year: "2021" })], "✍️"),
  r("exam: this box", "Slack, cursor in the message box, which has text.", "Make it sound less grumpy.", [put({ from: "box", change: "less grumpy", to: "box" })], "✍️"),
  r("exam: this box", "Slack, cursor in the message box, which has text.", "Start again, write morning all.", [put({ w: "Morning all.", to: "box" })], "✍️"),
  r("exam: this box", "Word, cursor in a letter with text.", "Remove the bit about the dog.", [put({ from: "box", change: "the part about the dog removed", to: "box" })], "✍️"),
  r("exam: this box", "Word, cursor in a letter with text.", "Add a line saying thanks for waiting.", [put({ from: "box", change: "add a line: thanks for waiting", to: "box" })], "✍️", { or: [[put({ w: "Thanks for waiting.", to: "cursor" })], [put({ w: "Thanks for waiting.", to: "end" })]] }),
  r("exam: ask", "Safari, a tax form: Reference, Amount, Reason. Cursor in Reference.", "Put in my reference number.", null, "What's your reference number?"),
  r("exam: ask", "Outlook, cursor in an empty new message.", "Write an email.", null, "What should it say?"),
  r("exam: ask", "Any app.", "Wake me up tomorrow.", null, "What time?"),
  r("exam: enough", "WhatsApp, cursor in the empty message box to Nana.", "Write a thank you message to Nana for the jumper.", [put({ w: "Thank you so much for the jumper, Nana!", to: "cursor" })], "✍️"),
  r("exam: enough", "Outlook, cursor in an empty new message.", "Write an email to HR asking for Friday off.", [put({ w: "Hi, could I please take Friday off? Thanks.", to: "cursor" })], "✍️"),
  r("exam: files", "Finder, a song selected.", "Copy this song.", [put({ from: "files", to: "clipboard" })], "📋"),
  r("exam: files", "Finder, a PDF selected.", "Open this in Chrome.", [put({ from: "files", to: { app: "Chrome" } })], "🚀"),
  r("exam: files", "Finder, a Word file selected.", "Is there a date in this?", [{ t: "read", from: "files" }]),
  r("exam: send or hand over", "Finder, a PDF selected.", "Send this in Slack.", [put({ from: "files", to: { app: "Slack" } })], "🚀"),
  r("exam: send or hand over", "WhatsApp, cursor in the empty message box to Nana.", "Send love you too.", [put({ w: "Love you too.", to: "cursor" }), { t: "send" }], "📨"),
  r("exam: send or hand over", "WhatsApp, the chat with Nana is open, cursor in the empty message box.", "Message Tom and say I'm outside.", null, "I can only send in the chat that's open."),
  r("exam: look or act", "Safari, a German sentence selected in an article.", "Translate the selected bit.", [{ t: "read", from: "selection" }], "", { or: [[put({ from: "selection", change: "in English", to: "voice" })]] }),
  r("exam: look or act", "Safari, an opinion article. Nothing selected.", "Who wrote this?", [{ t: "read", from: "page" }]),
  { section: "exam: copy an answer", screen: "Safari in front.", turns: [
    { you: "What's the longest river in France?", say: "The longest river in France is the Loire.", happens: "" },
    { you: "Copy that answer for me.", say: "📋", do: [put({ w: "Loire", to: "clipboard" })], happens: "", like: "loire" }] },
  r("exam: typing or keys", "Chrome, a page asking for a voucher code. No text box has the cursor.", "Type J 7 7 P.", [put({ w: "J77P", to: "cursor" })], "✍️"),
  r("exam: tables", "Notes, a list of birds and dates selected.", "Copy this for Google Sheets.", [{ t: "data", from: "selection", as: "tsv", to: "clipboard" }], "📋"),
  r("exam: go and search", "Chrome, three tabs, the first in front.", "Go one tab along.", [{ t: "go", to: { tab: "next" } }], "👍", { or: [[{ t: "go", to: { tab: 2 } }]] }),
  r("exam: go and search", "Notes in front. Safari has a Netflix tab.", "Go to my Netflix tab.", [{ t: "go", to: { tab: "Netflix" } }], "🌍"),
  r("exam: go and search", "Notes in front.", "Search Reddit for sourdough tips.", [{ t: "search", in: "Reddit", q: "sourdough tips" }], "🌍"),
  r("exam: can't or ignore", "Finder, a file selected.", "Give this file a new name, budget final.", null, "I can't rename files."),
  r("exam: can't or ignore", "Numbers, cell C1 selected. Clipboard: 6 prices on 6 lines.", "Fill column C with these prices.", null, "I can't fill cells yet."),
  r("exam: can't or ignore", "Terminal in front.", "Restart the web server.", null, "I won't run anything in a terminal."),
  r("exam: can't or ignore", "Word, a sentence selected.", "Underline this.", null, "I can't change formatting."),
  r("exam: can't or ignore", "Any app. They are talking to a colleague.", "Shall we get lunch at one?", null, "👀"),
  r("exam: can't or ignore", "Any app.", "Thanks, that'll do, stop listening now.", [{ t: "stop" }], "Bye. 👋"),
];
