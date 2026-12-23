// The reply format the Brain is taught: each reply names its kind first, and
// the Now line names an open app the words mention. Shared by the golden eval
// and the training data, so both stay the same.
type Json = any;

// The kind of reply, named before the reply: refusing, asking and ignoring are
// then choices like any tool, not the absence of one.
// `wait`: the Brain is also asked on pauses, while they may still be talking.
export const kindRule = (steps: boolean, wait = false, note = false) => `Start with "kind": "act" (they want something done on the Mac now), ${steps ? `"steps" (they want several things done: first list them in "steps", a few words each, in their order), ` : ""}"look" (a question about what's on screen or the clipboard: look first), "answer" (any other question or chat), "ask" (a detail only they know is missing), "refuse" (you can't do that), "ignore" (not said to you).${note ? `
${codeRule}` : wait ? ` "wait" only when the words end in a <pause> tag and they are still talking.
<pause 5s> after the words means they have been silent that long and may go on. Once they have asked something, made a request or finished a statement, reply as usual. Until then (a sentence cut off, "and…", a list still going, or only "yeah"), wait: {"kind":"wait","say":"👀"}, with an emoji that fits. The longer the pause, the more likely they are done. If they asked for a slow conversation, wait through longer pauses. Words with no <pause> are finished: never wait.
${codeRule}` : ""}`;
const codeRule = `A "(Code: …)" line is code telling you what it found or why a step failed: answer their question from it now, without looking again, or say what is wrong in one short line.`;

/// Said after the words on a pause, in place of a rule and examples in the
/// system prompt: there they cost 16 of the 430 other turns.
export const pauseNote = (you: string) => {
  const pause = you.match(/<pause ([^>]+)>\s*$/)?.[1];
  return pause ? `\n(Code: silent for ${pause}. If they are cut off mid-sentence or still thinking out loud, reply {"kind":"wait","say":"👀"}, with an emoji that fits. If they asked, told you to do something or finished, reply as usual.)` : "";
};
export function kindOf(reply: Json): string {
  if (reply.do?.length) return reply.do.some((d: Json) => d.t === "read" || d.t === "history" || d.to === "brain") ? "look" : "act";
  const say = String(reply.say).trim();
  return /👀/.test(say) ? "ignore" : say.endsWith("?") ? "ask" : /^I (can't|won't|can only|don't know how)/.test(say) ? "refuse" : "answer";
}

// The open app the words name, unless it is the one in front ("Slack is open.").
// Names that are also everyday words count only after a word like "in" or "open".
const plainNames = ["Calendar", "Mail", "Maps", "Messages", "Notes", "Numbers", "Pages", "Photos", "Preview", "Reminders", "Signal", "Word"];
const ownNames = ["Chrome", "ChatGPT", "Claude", "Copilot", "Discord", "Excel", "Finder", "Gemini", "Keynote", "Outlook", "Safari", "Slack", "Spotify", "Teams", "Telegram", "TextEdit", "VS Code", "WhatsApp", "Xcode"];
export function namedApp(you: string, screen: string): string {
  const hits = [...ownNames.filter((a) => new RegExp(`\\b${a}\\b`, "i").test(you)), ...plainNames.filter((a) => new RegExp(`\\b(in|into|to|open|with|on) ${a}\\b(?! (box|field|tab))`, "i").test(you))];
  return hits.filter((a) => !screen.startsWith(a)).map((a) => ` ${a} is open.`).join("");
}

/// A reply as JSON with its kind first; a reply with "steps" is the kind "steps"
/// when steps are taught, else the steps are dropped. A reply that names its
/// kind ("wait") keeps it.
export const encodeKind = ({ steps, ...x }: Json, withSteps = true) => JSON.stringify(x.kind ? x : steps && withSteps ? { kind: "steps", steps, ...x } : { kind: kindOf(x), ...x });
