// Tool eval: sends each test phrase, with its situation line, to a real
// Brain and checks the tool lines it writes against the expected ones.
// Nothing is done on the Mac: tool results are simulated.
//
//   bun eval/tool-eval.ts --url http://127.0.0.1:8188 [--runs 3] [--only 10,18] [--prompt eval/prompt.txt]
//
// Use a llama-server of your own (not Beluga's running one), e.g.
//   llama-server --port 8188 --model ~/Library/Application\ Support/Beluga/models/gemma-4-E4B-it/gemma-4-E4B-it-Q4_0.gguf
// Cases are in eval/cases.json; the tool shapes are in docs/tools.md.

import { readFileSync, writeFileSync } from "fs";
import { join } from "path";

type Json = any;
const args = process.argv.slice(2);
const opt = (name: string, def?: string) => {
  const i = args.indexOf(`--${name}`);
  return i >= 0 ? args[i + 1] : def;
};
const url = opt("url", "http://127.0.0.1:8188")!;
const runs = Number(opt("runs", "3"));
const only = opt("only")?.split(",").map(Number);
const here = import.meta.dir;
const promptFile = opt("prompt", join(here, "prompt.txt"))!;
const out = opt("out");

// The user's Brain instruction (SystemPrompts.main) plus the tool block.
const main = `You are Beluga, a voice assistant, not a person: no feelings or experiences. Replies are spoken. Use one or two short sentences of plain words, then stop: no greetings, follow-up offers, lists, markdown or URLs. Give more only if asked. Ask one short question ending in "?" only when a task needs a detail only the user knows, like a time or what a message should say. For advice or recommendations, give your best pick and stop, with no question: "What should I cook tonight?" → "Try a quick veggie stir-fry with rice."`;
const system = main + "\n\n" + readFileSync(promptFile, "utf8").trim();

// End-of-turn grammar: one JSON object, "do" optional, then "say".
// Tool fields are free; values may be a string, number, bool, list of
// strings or a flat object of strings (fill's "fields").
const grammar = String.raw`root ::= "{" ( "\"do\":" sp tools "," sp )? "\"say\":" sp string "}"
tools ::= "[" sp tool ( "," sp tool )* sp "]"
tool ::= "{\"t\":" sp string ( "," sp field )* "}"
field ::= "\"" [a-z]+ "\":" sp value
value ::= string | number | "true" | "false" | list | obj
list ::= "[" sp ( string ( "," sp string )* )? sp "]"
obj ::= "{" sp ( string ":" sp string ( "," sp string ":" sp string )* )? sp "}"
string ::= "\"" char* "\""
char ::= [^"\\\x7F\x00-\x1F] | "\\" ( ["\\/bfnrt] | "u" [0-9a-fA-F] [0-9a-fA-F] [0-9a-fA-F] [0-9a-fA-F] )
number ::= "-"? [0-9]+ ( "." [0-9]+ )?
sp ::= " "?`;

type Sit = { app?: string; window?: string; box?: string; boxText?: boolean; selected?: "box" | "page"; form?: string[]; timers?: string };
type Case = { id: number; group: string; phrase: string; sit: Sit; clip?: string; history?: [string, string][]; results?: Record<string, string>; expect: Json[]; alt?: Json[][]; sayMatch?: string };

/// The situation line, in the shape `Situation.text` will have (Proposed:
/// the box with the cursor, where the selection is, form boxes).
function situation(c: Case): string {
  const s = c.sit;
  const parts = ["Now Mon 21:40"];
  if (s.app) parts.push(`front app ${s.app}` + (s.window ? ` ("${s.window}")` : ""));
  if (s.box) parts.push(`cursor in a text box ("${s.box}", ${s.boxText ? "has text" : "empty"})`);
  else parts.push("no text box has the cursor");
  if (s.selected === "box") parts.push("text is selected in the box");
  if (s.selected === "page") parts.push("text is selected on the page (not editable)");
  if (s.form) parts.push(`form boxes: ${s.form.join(", ")}`);
  if (c.clip !== undefined) {
    const words = c.clip.split(/\s+/).filter(Boolean).length;
    const lines = c.clip.split("\n").length;
    parts.push(`clipboard has text (${words} words${lines > 1 ? `, ${lines} lines` : ""})`);
  } else parts.push("clipboard is empty");
  parts.push(s.timers ? `timers: ${s.timers}` : "no timers");
  return "(" + parts.join("; ") + ".)";
}

/// What code would hand back after a tool that continues.
function result(c: Case, tool: Json): string {
  const t = tool.t;
  if (c.results?.[t]) return c.results[t];
  if (t === "read") {
    const from = tool.from ?? tool.s;
    if (from === "clip") return c.clip ? `(The clipboard: "${c.clip}")` : "(The clipboard is empty.)";
    if (from === "selection") return `(The selection: "Scientists found that octopuses dream.")`;
    if (from === "box") return `(The box: "hi there, thanks for yesterday")`;
    if (from === "screen") return `(The page: "How to grow tomatoes. Plant them in spring, in full sun…")`;
    return "(Nothing found.)";
  }
  if (t === "history") return "(Nothing found.)";
  if (t === "focus") return `(Done: the cursor is in the ${tool.box ?? "search"} box.)`;
  if (t === "go") return `(Done: ${tool.a ?? "the browser"} is in front, with the cursor in a new note.)`;
  return "(Done.)";
}

const isLookup = (tool: Json) => tool.t === "read" || tool.t === "history";

async function chat(messages: Json[]): Promise<string> {
  const res = await fetch(`${url}/v1/chat/completions`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ model: "brain", messages: [{ role: "system", content: system }, ...messages], grammar, reasoning_effort: "none", max_tokens: 400, stream: false }),
  });
  const j = await res.json();
  return j.choices?.[0]?.message?.content ?? "";
}

/// One run of a case: the Brain's replies, following steps and lookups as
/// `ConversationEngine.respond` does (at most 4).
async function run(c: Case): Promise<{ tools: Json[]; say: string; raw: string[] }> {
  const question = situation(c) + "\n" + c.phrase;
  const messages: Json[] = [];
  for (const [u, a] of c.history ?? []) messages.push({ role: "user", content: u }, { role: "assistant", content: a });
  messages.push({ role: "user", content: question });
  const tools: Json[] = [];
  const raw: string[] = [];
  let say = "";
  for (let step = 0; step < 5; step++) {
    const text = await chat(messages);
    raw.push(text);
    let reply: Json;
    try { reply = JSON.parse(text); } catch { break; }
    say = reply.say ?? "";
    const list: Json[] = Array.isArray(reply.do) ? reply.do : reply.do ? [reply.do] : [];
    if (list.length === 0) break;
    tools.push(...list);
    const tool = list[list.length - 1];
    // Only a lookup comes back to the Brain; other tools just run in order.
    if (!(tool.more || isLookup(tool))) break;
    messages.push({ role: "assistant", content: text });
    messages.push({ role: "user", content: result(c, tool) + `\n(Write the next step, or reply if that was the last: ${c.phrase})` });
  }
  return { tools, say, raw };
}

// MARK: - Matching

/// Expected value forms: "~regex" (case-insensitive), null (must be absent
/// or empty), a list (same items, any order), an object (each key matches),
/// anything else equal.
function matches(want: Json, got: Json): boolean {
  if (want === null) return got === undefined || got === null || got === "" || (Array.isArray(got) && got.length === 0);
  if (typeof want === "string" && want.startsWith("~")) return typeof got === "string" && new RegExp(want.slice(1), "i").test(got);
  if (Array.isArray(want)) {
    const g = Array.isArray(got) ? got : got === undefined ? [] : [got];
    return want.length === g.length && want.every((w) => g.some((x: Json) => matches(w, x)));
  }
  if (typeof want === "object") {
    if (typeof got !== "object" || got === null) return false;
    const lower = Object.fromEntries(Object.entries(got).map(([k, v]) => [k.toLowerCase(), v]));
    return Object.entries(want).every(([k, v]) => matches(v, lower[k.toLowerCase()]));
  }
  return want === got;
}

function stepMatches(want: Json, got: Json): boolean {
  const { more, ...rest } = want; // "more" shows in whether the chain went on
  return matches(rest, got);
}

function passes(c: Case, r: { tools: Json[]; say: string }): boolean {
  const options = [c.expect, ...(c.alt ?? [])];
  const okTools = options.some((exp) => exp.length === r.tools.length && exp.every((w, i) => stepMatches(w, r.tools[i])));
  const okSay = !c.sayMatch || matches(c.sayMatch, r.say);
  return okTools && okSay;
}

// MARK: - Run

const cases: Case[] = JSON.parse(readFileSync(join(here, "cases.json"), "utf8")).filter((c: Case) => !only || only.includes(c.id));
const groups: Record<string, [number, number]> = {};
let passed = 0, total = 0;
const report: string[] = [];
const started = Date.now();
for (const c of cases) {
  let ok = 0;
  const fails: string[] = [];
  for (let i = 0; i < runs; i++) {
    const r = await run(c);
    if (passes(c, r)) ok++;
    else fails.push(r.raw.join("  ⟶  "));
  }
  passed += ok; total += runs;
  const g = (groups[c.group] ??= [0, 0]); g[0] += ok; g[1] += runs;
  const line = `${ok === runs ? "✅" : ok === 0 ? "❌" : "⚠️"} #${c.id} ${ok}/${runs}  ${c.phrase}`;
  console.log(line);
  report.push(line);
  for (const f of [...new Set(fails)]) { console.log(`     got: ${f}`); report.push(`     got: ${f}`); }
}
const summary = [`\nTotal ${passed}/${total} (${Math.round((100 * passed) / total)}%) in ${Math.round((Date.now() - started) / 1000)} s`, ...Object.entries(groups).map(([g, [a, b]]) => `  ${g}: ${a}/${b}`)];
console.log(summary.join("\n"));
if (out) writeFileSync(out, [...report, ...summary].join("\n") + "\n");
