// Runs the golden suite (golden.ts) against a model, with several prompts and
// fuzzed wordings, and grades each reply by what it would do on the Mac
// (golden-grade.ts).
//
//   bun eval/golden-eval.ts --model e4b --arms base=examples2:tight:list,new=full:tight:kind:steps+named+said --fuzz orig,asr,wake,filler,para
//       --url http://127.0.0.1:8188 --out results.jsonl [--paraphrases para.json] [--make-paraphrases]
//   bun eval/golden-eval.ts --summarize results.jsonl > summary.md
//
// Previous turns of a row are given with their expected replies (teacher
// forcing), so each turn is graded on its own. Only the first reply is graded.
import { readFileSync, writeFileSync, existsSync, appendFileSync } from "fs";
import { join } from "path";
import { rows as golden, Row, Turn } from "./golden";
import { holdout } from "./golden-holdout";
import { probe, exam } from "./golden-probe";
import { hard, hardExam } from "./golden-hard";
import { app } from "./golden-app";
import { grade } from "./golden-grade";

// Golden rows are 1…, held-out rows 1001…, probe rows 2001…, exam rows 3001…,
// hard rows 4001…, hard exam rows 5001…, app rows 6001….
const suite = new Map<number, Row>([golden, holdout, probe, exam, hard, hardExam, app].flatMap((rs, n) => rs.map((r, i) => [n * 1000 + i + 1, r] as const)));

const argv = process.argv.slice(2);
const opt = (k: string, d = "") => { const i = argv.indexOf("--" + k); return i >= 0 ? argv[i + 1] ?? "" : d; };
const flag = (k: string) => argv.includes("--" + k);
const here = import.meta.dir;

type Json = any;

// MARK: - Prompts

/// An arm is "label=file:grammar:style": the prompt file (whole, or the tools
/// and examples that follow core.txt), the loose or tight
/// grammar, and the examples as a list in the system prompt, as chat turns, or
/// as a list where every reply first names its kind ("kind"). A fourth part adds
/// extras to "kind": "steps" (list the steps first when there are several),
/// "named" (the Now line says that an app the words name is open), "said"
/// (it says what the Brain just said, for "copy that") and "app" (the default
/// instructions in SystemPrompts.swift come first, and the Brain may wait on a
/// pause: what Beluga itself sends), as in full:tight:kind:steps+named+said+app. --show --arms <arm> prints the prompt;
/// --swift --arms <arm> writes it into the app.
type Encode = (reply: Json) => string;
type Arm = { label: string; system: string; shots: Json[]; grammar: string; encode: Encode; named: boolean; said: boolean };
function arm(spec: string): Arm {
  const [label, rest] = spec.includes("=") ? spec.split("=") : [spec, spec];
  const [file, g = "loose", style = "list", extras = ""] = rest.split(":"), has = (x: string) => extras.split("+").includes(x);
  const p = (f: string) => readFileSync(join(here, "prompts2", f), "utf8").trim();
  let body = p(`${file}.txt`); const shots: Json[] = [];
  if (style === "turns") {
    const [head, list] = body.split(/^EXAMPLES.*$/m);
    body = head.trim();
    for (const line of list.trim().split("\n")) {
      const m = line.match(/^\((Now: .*?)\) (.*) → (\{.*\})$/);
      if (!m) throw new Error("bad example: " + line);
      shots.push({ role: "user", content: `(${m[1]})\n${m[2]}` }, { role: "assistant", content: m[3] });
    }
  }
  const kind = style === "kind";
  // Examples with several things to do list their steps; an arm without "steps" drops them.
  const encode: Encode = ({ steps, ...x }) => JSON.stringify(!kind || x.kind ? x : steps && has("steps") ? { kind: "steps", steps, ...x } : { kind: kindOf(x), ...x });
  if (kind) body = body.replace(/^\((Now: .*?)\) (.*) → (\{.*\})$/gm, (_, screen, you, reply) => `(${screen}${has("named") ? namedApp(you, screen.slice(5)) : ""}) ${you} → ${encode(JSON.parse(reply))}`).replace(/^EXAMPLES/m, kindRule(has("steps"), has("app")) + "\n\nEXAMPLES");
  // The app's own instructions first, and waiting on a pause.
  if (has("app")) body = appMain() + "\n\n" + body;
  else body = body.replace(/^# Still talking.*\n(\(Now.*\n?)*/m, "").trim();
  return { label, system: has("app") || body.startsWith("Reply only") ? body : [p("core.txt"), body].join("\n\n"), shots, grammar: kind ? kindGrammar(has("steps"), has("app")) : g === "tight" ? tight : grammar, encode, named: has("named"), said: has("said") };
}

// Any JSON object with an optional "do" list of objects, then "say".
const grammar = String.raw`root ::= "{" sp ( "\"do\":" sp tools "," sp )? "\"say\":" sp string sp "}"
tools ::= "[" sp obj ( "," sp obj )* sp "]"
obj ::= "{" sp ( string ":" sp value ( "," sp string ":" sp value )* )? sp "}"
arr ::= "[" sp ( value ( "," sp value )* )? sp "]"
value ::= string | number | "true" | "false" | "null" | arr | obj
string ::= "\"" char* "\""
char ::= [^"\\\x7F\x00-\x1F] | "\\" ( ["\\/bfnrt] | "u" [0-9a-fA-F] [0-9a-fA-F] [0-9a-fA-F] [0-9a-fA-F] )
number ::= "-"? [0-9]+ ( "." [0-9]+ )?
sp ::= " "?`;

// Only the real tools, their keys and their locations.
const lit = (s: string) => JSON.stringify(s), key = (k: string) => lit(`"${k}":`), val = (v: string) => lit(`"${v}"`);
const oneOf = (xs: string[]) => "( " + xs.map(val).join(" | ") + " )";
const tight = String.raw`root ::= "{" ( ${key("do")} "[" tool ( "," tool )* "]" "," )? ${key("say")} string "}"
tool ::= "{" ( put | data | go | search | send | keys | timer | stop | readt | history ) "}"
put ::= ${lit('"t":"put",')} ( ${key("w")} string | ${key("from")} ( from | "[" from ( "," from )+ "]" ) ( "," ${key("change")} string )? ( "," ${lit('"as":"text"')} )? ) "," ${key("to")} ( to | "[" to ( "," to )+ "]" )
data ::= ${lit('"t":"data",')} ( ${key("w")} fields | ${key("from")} from ( "," ${key("fields")} strings )? ( "," ${key("change")} string )? ( "," ${key("record")} [1-9] [0-9]? )? ( "," ${key("as")} ${oneOf(["json", "csv", "tsv"])} )? ) "," ${key("to")} ( to | ${oneOf(["form", "brain"])} )
go ::= ${lit('"t":"go",')} ( ${key("to")} place | ${key("u")} string ( "," ${key("to")} place )? | ${key("from")} from )
search ::= ${lit('"t":"search",')} ( ${key("in")} string "," )? ( ${key("q")} string | ${key("from")} from )
send ::= ${lit('"t":"send"')}
keys ::= ${lit('"t":"keys",')} ${key("k")} "[" chord ( "," chord )* "]"
timer ::= ${lit('"t":"timer",')} ( ${key("in")} "\"" [1-9] [0-9]* " " ( "s" | "min" | "h" ) "\"" | ${key("at")} "\"" [0-2] [0-9] ":" [0-5] [0-9] "\"" | ${key("x")} ${val("cancel")} ) ( "," ${key("l")} string )?
stop ::= ${lit('"t":"stop"')}
readt ::= ${lit('"t":"read",')} ${key("from")} from
history ::= ${lit('"t":"history",')} ${key("q")} string
from ::= ${oneOf(["clipboard", "selection", "box", "page", "files"])} | place
to ::= ${oneOf(["clipboard", "selection", "box", "cursor", "end", "voice"])} | place
place ::= "{" part ( "," part )* "}"
part ::= ( ${["app", "window", "box", "file"].map(key).join(" | ")} ) string | ${key("tab")} ( string | [1-9] [0-9]? ) | ${key("at")} ${oneOf(["cursor", "selection", "box", "end", "page"])}
chord ::= "\"" ( ( ( "cmd" | "shift" | "ctrl" | "alt" ) "+" )+ [a-z0-9] | ( ( "cmd" | "shift" | "ctrl" | "alt" ) "+" )* ( "return" | "tab" | "escape" | "space" | "delete" | "up" | "down" | "left" | "right" ) ) "\""
fields ::= "{" string ":" string ( "," string ":" string )* "}"
strings ::= "[" string ( "," string )* "]"
string ::= "\"" char* "\""
char ::= [^"\\\x7F\x00-\x1F] | "\\" ( ["\\/bfnrt] | "u" [0-9a-fA-F] [0-9a-fA-F] [0-9a-fA-F] [0-9a-fA-F] )`;

// The kind of reply, named before the reply: refusing, asking and ignoring are
// then choices like any tool, not the absence of one.
const appMain = () => readFileSync(join(here, "../Sources/Library/SystemPrompts.swift"), "utf8").match(/static let main = """\n([\s\S]*?)\n    """/)![1].trim();
const kindRule = (steps: boolean, wait = false) => `Start with "kind": "act" (they want something done on the Mac now), ${steps ? `"steps" (they want several things done: first list them in "steps", a few words each, in their order), ` : ""}"look" (a question about what's on screen or the clipboard: look first), "answer" (any other question or chat), "ask" (a detail only they know is missing), "refuse" (you can't do that), "ignore" (not said to you).${wait ? ` "wait" only when the words end in a <pause> tag and they are still talking.
<pause 5s> after the words means they have been silent that long and may go on. Once they have asked something, made a request or finished a statement, reply as usual. Until then (a sentence cut off, "and…", a list still going, or only "yeah"), wait: {"kind":"wait","say":"👀"}, with an emoji that fits. The longer the pause, the more likely they are done. If they asked for a slow conversation, wait through longer pauses. Words with no <pause> are finished: never wait.
A "(Code: …)" line is code telling you what it found or why a step failed: answer their question from it now, without looking again, or say what is wrong in one short line.` : ""}`;
function kindOf(reply: Json): string {
  if (reply.do?.length) return reply.do.some((d: Json) => d.t === "read" || d.t === "history" || d.to === "brain") ? "look" : "act";
  const say = String(reply.say).trim();
  return /👀/.test(say) ? "ignore" : say.endsWith("?") ? "ask" : /^I (can't|won't|can only|don't know how)/.test(say) ? "refuse" : "answer";
}
const kindGrammar = (steps: boolean, wait = false) => tight.replace(/^root ::= .*$/m, `root ::= ${wait ? `"{" ${key("kind")} ${val("look")} "," ${key("do")} "[" tool ( "," tool )* "]" "," ${key("say")} ${lit('""')} "}" | ` : ""}"{" ( ${key("kind")} ${oneOf(wait ? ["act"] : ["act", "look"])} "," ${key("do")} "[" tool ( "," tool )* "]" ","${steps ? ` | ${key("kind")} ${val("steps")} "," ${key("steps")} strings "," ${key("do")} "[" tool ( "," tool )* "]" ","` : ""} | ${key("kind")} ${oneOf(["answer", "ask", "refuse", "ignore", ...(wait ? ["wait"] : [])])} "," ) ${key("say")} string "}"`);

// The open app the words name, unless it is the one in front ("Slack is open.").
// Names that are also everyday words count only after a word like "in" or "open".
const plainNames = ["Calendar", "Mail", "Maps", "Messages", "Notes", "Numbers", "Pages", "Photos", "Preview", "Reminders", "Signal", "Word"];
const ownNames = ["Chrome", "ChatGPT", "Claude", "Copilot", "Discord", "Excel", "Finder", "Gemini", "Keynote", "Outlook", "Safari", "Slack", "Spotify", "Teams", "Telegram", "TextEdit", "VS Code", "WhatsApp", "Xcode"];
function namedApp(you: string, screen: string): string {
  const hits = [...ownNames.filter((a) => new RegExp(`\\b${a}\\b`, "i").test(you)), ...plainNames.filter((a) => new RegExp(`\\b(in|into|to|open|with|on) ${a}\\b(?! (box|field|tab))`, "i").test(you))];
  return hits.filter((a) => !screen.startsWith(a)).map((a) => ` ${a} is open.`).join("");
}

async function chat(url: string, system: string, messages: Json[], g = grammar, maxTokens = 300): Promise<{ text: string; ms: number }> {
  const t0 = performance.now();
  for (let attempt = 0; attempt < 3; attempt++) {
    try {
      const res = await fetch(`${url}/v1/chat/completions`, {
        method: "POST", headers: { "content-type": "application/json" },
        body: JSON.stringify({ messages: [{ role: "system", content: system }, ...messages], grammar: g, reasoning_effort: "none", max_tokens: maxTokens, temperature: 0, cache_prompt: true, stream: false }),
      });
      const j = await res.json();
      if (j.error) { console.error("server refused: " + JSON.stringify(j.error)); process.exit(1); }
      return { text: j.choices?.[0]?.message?.content ?? "", ms: performance.now() - t0 };
    } catch { await Bun.sleep(2000); }
  }
  console.error("no server at " + url); process.exit(1);
}

/// Writes the arm's prompt and grammars into the app, so the app sends what was
/// tested: --swift --arms app=full:tight:kind:steps+named+said+app
function writeSwift(a: Arm) {
  const raw = (s: string) => `#"""\n${s.trim().split("\n").map((l) => (l ? "    " + l : "")).join("\n")}\n    """#`;
  writeFileSync(join(here, "../Sources/Library/Tools/BrainPrompt.swift"), `// Made by \`bun eval/golden-eval.ts --swift\` from eval/prompts2/full.txt. Do not edit:
// change the prompt there, run the golden suite, then make this file again.

/// The Brain's fixed prompt and reply grammars, as tested by the golden suite.
/// The prompt never changes between turns, so it stays in llama.cpp's cache.
public enum BrainPrompt {
    /// After the user's own instruction (\`SystemPrompts.brain\`).
    public static let rules = ${raw(a.system.slice(appMain().length))}

    /// GBNF for llama.cpp: only real tools, keys and places can be written.
    /// For pause checks: the Brain may also wait.
    public static let grammar = ${raw(a.grammar)}

    /// For the end of a turn: the user has finished, so no "wait".
    public static let answerGrammar = ${raw(a.grammar.replace(` | ${val("wait")}`, ""))}
}
`);
}

// MARK: - Fuzzing

const lowerFirst = (s: string) => s.charAt(0).toLowerCase() + s.slice(1);
const fuzzers: Record<string, (s: string) => string> = {
  orig: (s) => s,
  asr: (s) => s.toLowerCase().replace(/[.,!?;:"]/g, "").replace(/\s+/g, " ").trim(),
  wake: (s) => `Beluga, ${lowerFirst(s).replace(/[.!?]$/, "")}, please.`,
  filler: (s) => { const w = s.split(" "); return `Um, ${lowerFirst(w[0])} uh ${w.slice(1).join(" ")}`.trim(); },
};

async function makeParaphrases(url: string, file: string) {
  const g = String.raw`root ::= "{\"p\":[" string "," sp string "," sp string "]}"
string ::= "\"" char+ "\""
char ::= [^"\\\x7F\x00-\x1F]
sp ::= " "?`;
  const sys = `You rewrite what a person said out loud to a voice assistant on their Mac. Give 3 other natural ways to say the same request, as people really talk: casual, short or wordy. Keep the meaning and every detail (names, apps, tabs, languages, times). Keep any text they dictate (words to type, copy or send) word for word. Reply as JSON {"p":["…","…","…"]}.`;
  const out: Record<string, string[]> = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : {};
  const todo = [...new Set([...suite.values()].flatMap((r) => r.turns.map((t) => t.you)))].filter((y) => !out[y]);
  await pool(todo, 4, async (you) => {
    const { text } = await chat(url, sys, [{ role: "user", content: you }], g, 200);
    try { out[you] = JSON.parse(text).p; } catch { out[you] = []; }
  });
  writeFileSync(file, JSON.stringify(out, null, 1));
}

// MARK: - Running

async function pool<T>(items: T[], n: number, f: (x: T) => Promise<void>) {
  let i = 0;
  await Promise.all(Array.from({ length: n }, async () => { while (i < items.length) await f(items[i++]); }));
}

const now = (screen: string, you: string, named: boolean, said = "") => `(Now: ${screen}${said}${named ? namedApp(you, screen) : ""})`;
const replyOf = (t: Turn, encode: Encode = JSON.stringify) => encode(t.do ? { do: t.do, say: t.say } : { say: t.say });
/// The answers or the question just before this turn, as the examples give them.
function justSaid(r: Row, k: number): string {
  const said = (i: number) => (i >= 0 && (!r.turns[i].do || r.turns[i].code) ? r.turns[i].say : "");
  const last = said(k - 1), before = said(k - 2);
  if (!last) return "";
  return last.endsWith("?") ? ` You just asked "${last}"` + "." : before && !before.endsWith("?") ? ` You said "${before}", then "${last}".` : ` You just said "${last}".`;
}
const screenOf = (r: Row, k: number) => r.turns[k].now ?? r.screen;
/// An earlier turn as the Brain saw it. When code stopped, it told the Brain
/// why and the Brain said so.
function history(r: Row, k: number, { encode, named, said }: Arm): Json[] {
  const t = r.turns[k], user = { role: "user", content: `${now(screenOf(r, k), t.you, named, said ? justSaid(r, k) : "")}\n${t.you}` };
  if (!t.code) return [user, { role: "assistant", content: replyOf(t, encode) }];
  return [user, { role: "assistant", content: replyOf({ ...t, say: "" }, encode) }, { role: "user", content: `(Code: ${t.code})` }, { role: "assistant", content: replyOf({ ...t, do: undefined }, encode) }];
}

async function run() {
  const url = opt("url", "http://127.0.0.1:8188"), model = opt("model", "model"), out = opt("out");
  const arms = opt("arms", "examples").split(",").map(arm), fuzz = opt("fuzz", "orig").split(",");
  const paraFile = opt("paraphrases");
  if (flag("make-paraphrases")) { await makeParaphrases(url, paraFile); console.error("paraphrases done"); }
  const para: Record<string, string[]> = paraFile && existsSync(paraFile) ? JSON.parse(readFileSync(paraFile, "utf8")) : {};
  const jobs: Json[] = [];
  const [lo, hi] = opt("rows", "1-9999").split("-").map(Number);
  suite.forEach((r, id) => id >= lo && id <= hi && r.turns.forEach((turn, ti) => {
    for (const { label: p } of arms) for (const f of fuzz) {
      const variants = f === "para" ? (ti ? [] : para[turn.you] ?? []).map((y, k) => [`para${k + 1}`, y]) : [[f, fuzzers[f](turn.you)]];
      for (const [kind, you] of variants) jobs.push({ row: id, turn: ti, prompt: p, fuzz: kind, you, r });
    }
  }));
  // Resume: skip replies already in the file. One prompt at a time, so its
  // system prompt stays cached; rows in a fixed mixed order, so a part-run is
  // still a fair sample of the whole suite.
  const jobKey = (m: string, p: string, row: number, turn: number, f: string) => [m, p, row, turn, f].join("|");
  const seen = new Set(existsSync(out) ? readFileSync(out, "utf8").split("\n").filter(Boolean).map((l) => { const x = JSON.parse(l); return jobKey(x.model, x.prompt, x.row, x.turn, x.fuzz); }) : []);
  const mix = (j: Json) => Bun.hash(`${j.row}|${j.turn}|${j.fuzz}`);
  const order = (j: Json) => arms.findIndex((a) => a.label === j.prompt);
  const all = jobs.length;
  jobs.splice(0, all, ...jobs.filter((j) => !seen.has(jobKey(model, j.prompt, j.row, j.turn, j.fuzz)))
    .sort((a, b) => order(a) - order(b) || (mix(a) < mix(b) ? -1 : 1)));
  console.error(`${model}: ${jobs.length} of ${all} turns to do`);
  const byLabel = new Map(arms.map((a) => [a.label, a]));
  let done = 0;
  await pool(jobs, 4, async (j) => {
    const r: Row = j.r, a = byLabel.get(j.prompt)!, messages: Json[] = [...a.shots];
    for (let k = 0; k < j.turn; k++) messages.push(...history(r, k, a));
    messages.push({ role: "user", content: `${now(screenOf(r, j.turn), j.you, a.named, a.said ? justSaid(r, j.turn) : "")}\n${j.you}` });
    const after = r.turns[j.turn].after;
    if (after) messages.push({ role: "assistant", content: a.encode({ do: after.do, say: "" }) }, { role: "user", content: `(Code: ${after.code})` });
    const { text, ms } = await chat(url, a.system, messages, /<pause/.test(j.you) ? a.grammar : a.grammar.replace(` | ${val("wait")}`, ""));
    let got: Json = null; try { got = JSON.parse(text); } catch {}
    const exp = r.turns[j.turn];
    const g = grade(exp, got, j.you, screenOf(r, j.turn));
    appendFileSync(out, JSON.stringify({ model, prompt: j.prompt, row: j.row, turn: j.turn, section: r.section, fuzz: j.fuzz, you: j.you, expected: replyOf(exp), got: text, ...g, ms: Math.round(ms) }) + "\n");
    if (++done % 200 === 0) console.error(`${model}: ${done}/${jobs.length}`);
  });
}

// MARK: - Summary

const suites = ["Golden", "Held-out", "Probe", "Exam", "Hard", "Hard exam", "App"];

function summarize(files: string[]) {
  const recs: Json[] = files.flatMap((f) => readFileSync(f, "utf8").trim().split("\n").map((l) => JSON.parse(l)))
    .filter((x) => !(x.turn > 0 && x.fuzz.startsWith("para")))
    .map((x) => { // graded again with the current rules
      const r = suite.get(x.row)!, t = r.turns[x.turn]; let got: Json = null; try { got = JSON.parse(x.got); } catch {}
      return { ...x, suite: suites[Math.floor(x.row / 1000)], section: r.section, ...grade(t, got, x.you, screenOf(r, x.turn)) };
    });
  const count = (xs: Json[], k: string) => xs.filter((x) => x[k]).length;
  const cell = (xs: Json[]) => xs.length ? `${count(xs, "pass")}/${xs.length}${count(xs, "harm") ? ` (${count(xs, "harm")})` : ""}` : "–";
  const names = (xs: Json[], k: string): string[] => [...new Set(xs.map((x) => x[k]))];
  const arm = (x: Json) => `${x.model} ${x.prompt}`, arms = [...new Set(recs.map(arm))];
  const table = (head: string, xs: Json[], k: string) => ["", `| ${head} | ${arms.join(" | ")} |`, `| --- | ${arms.map(() => "---").join(" | ")} |`,
    ...names(xs, k).map((n) => `| ${n} | ${arms.map((a) => cell(xs.filter((x) => arm(x) === a && x[k] === n))).join(" | ")} |`)];
  const lines = [`# Golden eval: ${recs.length} replies`, "", "Right replies out of all (in brackets: wrong ones that write in the wrong place, send, or press keys).", ...table("suite", recs, "suite"), ...table("wording", recs, "fuzz")];
  for (const s of suites) { const xs = recs.filter((x) => x.suite === s); if (xs.length) lines.push("", `## ${s}`, ...table("section", xs, "section")); }
  // The exam stays unread, so it stays fair.
  lines.push("", "## Misses (not the exam's)", "");
  for (const x of recs.filter((x) => !x.pass && !/exam/i.test(x.suite))) lines.push(`- ${x.harm ? "**harm** " : ""}${arm(x)} ${x.row}${"abcdefg"[x.turn]} ${x.fuzz}: "${x.you}" · ${x.why}${x.why.length < 60 ? ` · got ${x.got.slice(0, 160)}` : ""}`);
  console.log(lines.join("\n"));
}

if (flag("show")) console.log(arm(opt("arms")).system);
else if (flag("swift")) writeSwift(arm(opt("arms")));
else if (flag("summarize")) summarize(argv.filter((a, i) => i > argv.indexOf("--summarize")));
else await run();
