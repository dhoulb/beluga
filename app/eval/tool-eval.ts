// Tool eval: sends each test phrase, with its situation line, to a real
// Brain, turns the tools it writes into what would happen on the Mac, and
// grades that. Nothing is done on the Mac: tool results are simulated.
//
//   bun eval/tool-eval.ts --shape A,B,C [--runs 3] [--only send,forms] [--url http://127.0.0.1:8188] [--out report.txt]
//
// Use a llama-server of your own, never Beluga's running one, e.g.
//   llama-server --port 8188 --parallel 4 -c 32768 --model ~/Library/Application\ Support/Beluga/models/gemma-4-E4B-it/gemma-4-E4B-it-Q4_0.gguf
// Shapes: eval/prompts/{A,B,C}.txt between head.txt and tail.txt;
// how each is read: effects.ts. Phrases: cases.ts. Design: docs/tools.md.

import { readFileSync, writeFileSync } from "fs";
import { join } from "path";
import { cases, type Case } from "./cases";
import { effectsOf, grade, shapes } from "./effects";

type Json = any;
const args = process.argv.slice(2);
const opt = (name: string, def?: string) => { const i = args.indexOf(`--${name}`); return i >= 0 ? args[i + 1] : def; };
const url = opt("url", "http://127.0.0.1:8188")!;
const runs = Number(opt("runs", "3"));
const only = opt("only")?.split(",");
const shapeNames = opt("shape", "A,B,C")!.split(",");
const parallel = Number(opt("parallel", "4"));
const out = opt("out");
const here = import.meta.dir;
const read = (f: string) => readFileSync(join(here, "prompts", f), "utf8").trim();

// The user's Brain instruction (SystemPrompts.main), then the tool block.
const main = `You are Beluga, a voice assistant, not a person: no feelings or experiences. Replies are spoken. Use one or two short sentences of plain words, then stop: no greetings, follow-up offers, lists, markdown or URLs. Give more only if asked. Ask one short question ending in "?" only when a task needs a detail only the user knows, like a time or what a message should say. For advice or recommendations, give your best pick and stop, with no question: "What should I cook tonight?" → "Try a quick veggie stir-fry with rice."`;
const system = (shape: string) => [main, read("head.txt"), read(`${shape}.txt`), read("tail.txt")].join("\n\n");

// One JSON object; "do" is a list of flat objects (any keys).
const grammar = String.raw`root ::= "{" sp ( "\"do\":" sp tools "," sp )? "\"say\":" sp string sp "}"
tools ::= "[" sp tool ( "," sp tool )* sp "]"
tool ::= "{" sp field ( "," sp field )* sp "}"
field ::= "\"" [a-z]+ "\":" sp value
value ::= string | number | "true" | "false" | list | obj
list ::= "[" sp ( string ( "," sp string )* )? sp "]"
obj ::= "{" sp ( string ":" sp string ( "," sp string ":" sp string )* )? sp "}"
string ::= "\"" char* "\""
char ::= [^"\\\x7F\x00-\x1F] | "\\" ( ["\\/bfnrt] | "u" [0-9a-fA-F] [0-9a-fA-F] [0-9a-fA-F] [0-9a-fA-F] )
number ::= "-"? [0-9]+ ( "." [0-9]+ )?
sp ::= " "?`;

/// The situation line (Proposed shape of `Situation.text`: the box with the
/// cursor, where the selection is, form boxes, clipboard lines).
function situation(c: Case): string {
  const s = c.sit;
  const parts = ["Now Mon 21:40"];
  if (s.app) parts.push(`front app ${s.app}` + (s.window ? ` ("${s.window}")` : ""));
  parts.push(s.box ? `cursor in a text box ("${s.box}", ${s.boxText ? "has text" : "empty"})` : "no text box has the cursor");
  if (s.selected === "box") parts.push("text is selected in the box");
  if (s.selected === "page") parts.push("text is selected on the page (not editable)");
  if (s.form) parts.push(`form boxes: ${s.form.join(", ")}`);
  if (c.clip !== undefined) {
    const words = c.clip.split(/\s+/).filter(Boolean).length, lines = c.clip.split("\n").length;
    parts.push(`clipboard has text (${words} words${lines > 1 ? `, ${lines} lines` : ""})`);
  } else parts.push("clipboard is empty");
  parts.push(s.timers ? `timers: ${s.timers}` : "no timers");
  return "(" + parts.join("; ") + ".)";
}

/// What code hands back after a lookup.
function result(c: Case, tool: Json): string {
  const kind = tool.t === "history" || tool.history !== undefined ? "history" : "read";
  if (c.results?.[kind]) return c.results[kind];
  if (kind === "history") return "(Nothing found.)";
  const from = String(tool.from ?? tool.of ?? tool.read ?? "");
  if (/clip/.test(from)) return c.clip ? `(The clipboard: "${c.clip}")` : "(The clipboard is empty.)";
  if (/sel/.test(from)) return `(The selection: "Scientists found that octopuses dream.")`;
  if (/box/.test(from)) return `(The box: "hi jerry, thanks for yesterday")`;
  return `(The page: "How to grow tomatoes. Plant them in spring, in full sun.")`;
}

async function chat(system: string, messages: Json[]): Promise<string> {
  const res = await fetch(`${url}/v1/chat/completions`, {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ messages: [{ role: "system", content: system }, ...messages], grammar, reasoning_effort: "none", max_tokens: 400, stream: false }),
  });
  return (await res.json()).choices?.[0]?.message?.content ?? "";
}

/// One run: the Brain's replies, following lookups as `respond` does.
async function run(shape: string, c: Case) {
  const sys = system(shape);
  const messages: Json[] = [];
  for (const [u, a] of c.history ?? []) messages.push({ role: "user", content: u }, { role: "assistant", content: a });
  messages.push({ role: "user", content: situation(c) + "\n" + c.phrase });
  const tools: Json[] = [], raw: string[] = [];
  let say = "";
  for (let step = 0; step < 4; step++) {
    const text = await chat(sys, messages);
    raw.push(text);
    let reply: Json;
    try { reply = JSON.parse(text); } catch { break; }
    say = reply.say ?? "";
    const list: Json[] = Array.isArray(reply.do) ? reply.do : reply.do ? [reply.do] : [];
    if (list.length === 0) break;
    tools.push(...list);
    const last = list[list.length - 1];
    if (!shapes[shape].isLookup(last)) break;
    messages.push({ role: "assistant", content: text });
    messages.push({ role: "user", content: result(c, last) + `\n(Now do what they asked, with no more lookups: ${c.phrase})` });
  }
  return { tools, say, raw };
}

// MARK: - Run

const picked = cases.filter((c) => !only || only.includes(c.group) || only.includes(c.id));
const lines: string[] = [];
const log = (s: string) => { console.log(s); lines.push(s); };
const table: Record<string, Record<string, [number, number]>> = {};
const t0 = Date.now();

for (const shape of shapeNames) {
  log(`\n===== Shape ${shape}`);
  const jobs = picked.flatMap((c) => Array.from({ length: runs }, () => c));
  const results = new Map<Case, { fails: string[]; ok: number }>();
  for (let i = 0; i < jobs.length; i += parallel) {
    await Promise.all(jobs.slice(i, i + parallel).map(async (c) => {
      const r = await run(shape, c);
      const done = effectsOf(shape, r.tools);
      const verdicts = [c.expect, ...(c.alt ?? [])].map((e) => grade(e, done, r.say, c.sit, c.sayMatch));
      const why = verdicts.includes(null) ? null : verdicts[0];
      const e = results.get(c) ?? { fails: [], ok: 0 };
      if (why === null) e.ok++; else e.fails.push(`${why}: ${r.raw.join("  ⟶  ")}`);
      results.set(c, e);
    }));
  }
  for (const c of picked) {
    const e = results.get(c)!;
    const g = ((table[c.group] ??= {})[shape] ??= [0, 0]); g[0] += e.ok; g[1] += runs;
    const all = ((table["ALL"] ??= {})[shape] ??= [0, 0]); all[0] += e.ok; all[1] += runs;
    if (e.ok === runs) continue;
    log(`${e.ok === 0 ? "❌" : "⚠️"} ${c.id} ${e.ok}/${runs}  "${c.phrase}"  ${JSON.stringify(c.sit)}`);
    for (const f of [...new Set(e.fails)]) log(`     ${f.slice(0, 420)}`);
  }
}
const pct = ([a, b]: [number, number]) => `${String(Math.round((100 * a) / b)).padStart(3)}% (${a}/${b})`;
log(`\n${"group".padEnd(10)} ${shapeNames.map((s) => `shape ${s}`.padEnd(16)).join(" ")}`);
for (const [g, row] of Object.entries(table).sort(([a], [b]) => (a === "ALL" ? 1 : b === "ALL" ? -1 : 0)))
  log(`${g.padEnd(10)} ${shapeNames.map((s) => pct(row[s] ?? [0, 1]).padEnd(16)).join(" ")}`);
log(`${picked.length} phrases × ${runs} runs × ${shapeNames.length} shapes in ${Math.round((Date.now() - t0) / 1000)} s`);
if (out) writeFileSync(out, lines.join("\n") + "\n");
