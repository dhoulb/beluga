// Runs the golden suite (golden.ts) against a model, with several prompts and
// fuzzed wordings, and grades each reply against the expected tool calls.
//
//   bun eval/golden-eval.ts --model e4b --prompts reference,examples --fuzz orig,asr,wake,filler,para
//       --url http://127.0.0.1:8188 --out results.jsonl [--paraphrases para.json] [--make-paraphrases]
//   bun eval/golden-eval.ts --summarize results.jsonl > summary.md
//
// Previous turns of a row are given with their expected replies (teacher
// forcing), so each turn is graded on its own. Only the first reply is graded.
import { readFileSync, writeFileSync, existsSync, appendFileSync } from "fs";
import { join } from "path";
import { rows, Row } from "./golden";

const argv = process.argv.slice(2);
const opt = (k: string, d = "") => { const i = argv.indexOf("--" + k); return i >= 0 ? argv[i + 1] ?? "" : d; };
const flag = (k: string) => argv.includes("--" + k);
const here = import.meta.dir;

type Json = any;

// MARK: - Prompts

const prompt = (name: string) => {
  const p = (f: string) => readFileSync(join(here, "prompts2", f), "utf8").trim();
  return [p("core.txt"), p(`${name}.txt`)].join("\n\n");
};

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

async function chat(url: string, system: string, messages: Json[], g = grammar, maxTokens = 300): Promise<{ text: string; ms: number }> {
  const t0 = performance.now();
  for (let attempt = 0; attempt < 3; attempt++) {
    try {
      const res = await fetch(`${url}/v1/chat/completions`, {
        method: "POST", headers: { "content-type": "application/json" },
        body: JSON.stringify({ messages: [{ role: "system", content: system }, ...messages], grammar: g, reasoning_effort: "none", max_tokens: maxTokens, temperature: 0, cache_prompt: true, stream: false }),
      });
      const j = await res.json();
      return { text: j.choices?.[0]?.message?.content ?? "", ms: performance.now() - t0 };
    } catch { await Bun.sleep(2000); }
  }
  return { text: "", ms: performance.now() - t0 };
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
  const todo = [...new Set(rows.flatMap((r) => r.turns.map((t) => t.you)))].filter((y) => !out[y]);
  await pool(todo, 4, async (you) => {
    const { text } = await chat(url, sys, [{ role: "user", content: you }], g, 200);
    try { out[you] = JSON.parse(text).p; } catch { out[you] = []; }
  });
  writeFileSync(file, JSON.stringify(out, null, 1));
}

// MARK: - Grading

const norm = (s: any) => String(s ?? "").toLowerCase().normalize("NFKD").replace(/[^a-z0-9@+ ]/g, " ").replace(/\s+/g, " ").trim();
const words = (s: any) => new Set(norm(s).split(" ").filter(Boolean));
const jaccard = (a: any, b: any) => { const A = words(a), B = words(b); if (!A.size && !B.size) return 1; let n = 0; for (const x of A) if (B.has(x)) n++; return n / (A.size + B.size - n); };
const near = (a: any, b: any) => { const x = norm(a), y = norm(b); return x === y || (x.length > 2 && y.length > 2 && (x.includes(y) || y.includes(x))); };

const spots = new Set(["cursor", "selection", "box", "end", "page"]);
/// A location as a canonical object: "cursor" → {at:"cursor"}, "clip" → "clipboard".
function loc(l: any): any {
  if (l === undefined || l === null) return null;
  if (Array.isArray(l)) return l.map(loc).sort((a, b) => JSON.stringify(a) < JSON.stringify(b) ? -1 : 1);
  if (typeof l === "string") {
    const s = l.toLowerCase() === "clip" ? "clipboard" : l.toLowerCase();
    return spots.has(s) ? { at: s } : s;
  }
  if (typeof l === "object") {
    const o: any = {};
    for (const [k, v] of Object.entries(l)) o[k] = typeof v === "string" ? v.toLowerCase().replace(/^google /, "") : v;
    return o;
  }
  return l;
}
function locEq(a: any, b: any): boolean {
  const x = loc(a), y = loc(b);
  if (x === null || y === null) return x === y;
  if (Array.isArray(x) || Array.isArray(y)) {
    const xs = Array.isArray(x) ? x : [x], ys = Array.isArray(y) ? y : [y];
    return xs.length === ys.length && xs.every((v: any, i: number) => locEq(v, ys[i]));
  }
  if (typeof x === "string" || typeof y === "string") return x === y;
  const keys = new Set([...Object.keys(x), ...Object.keys(y)]);
  for (const k of keys) {
    if (k === "at" && (x.at ?? "cursor") === (y.at ?? "cursor") && (x.app || x.box) && (y.app || y.box)) continue;
    if (x[k] === undefined || y[k] === undefined) return false;
    if (typeof x[k] === "string" ? !near(x[k], y[k]) : JSON.stringify(x[k]) !== JSON.stringify(y[k])) return false;
  }
  return true;
}

/// Is `w` in the expected reply dictated (strict) or written by the Brain (loose)?
function wStrict(expectedW: any, you: string) {
  if (typeof expectedW !== "string" || !expectedW) return false;
  const Y = words(you); return [...words(expectedW)].every((x) => Y.has(x));
}

function toolEq(e: Json, g: Json, you: string): string | null {
  const name = (x: Json) => String(x?.t ?? "").toLowerCase();
  if (name(e) !== name(g)) return `tool ${name(g)} not ${name(e)}`;
  const t = name(e);
  const has = (x: Json, k: string) => x?.[k] !== undefined && x?.[k] !== "" && x?.[k] !== null;
  if (t === "put" || t === "data") {
    if (has(e, "from") || has(g, "from")) if (!locEq(e.from, g.from)) return `from ${JSON.stringify(g.from)}`;
    if (!locEq(e.to, g.to)) return `to ${JSON.stringify(g.to)}`;
    if ((e.as ?? "") !== (g.as ?? "")) return `as ${g.as}`;
    if (has(e, "change") !== has(g, "change")) return has(e, "change") ? "no change" : `extra change "${g.change}"`;
    if (has(e, "w") !== has(g, "w") && !(e.w === "" && !has(g, "w"))) return has(e, "w") ? "no w" : "extra w";
    if (t === "put" && typeof e.w === "string") {
      if (e.w === "" && has(g, "w")) return `w "${g.w}" not empty`;
      if (wStrict(e.w, you) && jaccard(e.w, g.w) < 0.75) return `w "${g.w}"`;
    }
    if (t === "data" && (e.record ?? 1) !== (g.record ?? 1)) return `record ${g.record}`;
    return null;
  }
  if (t === "go") {
    if (has(e, "to") || has(g, "to")) if (!locEq(e.to, g.to)) return `to ${JSON.stringify(g.to)}`;
    if (has(e, "u") !== has(g, "u")) return has(e, "u") ? "no u" : "extra u";
    if (has(e, "u") && !near(String(e.u).replace(/^https?:\/\/(www\.)?/, "").replace(/\/$/, ""), String(g.u).replace(/^https?:\/\/(www\.)?/, "").replace(/\/$/, ""))) return `u ${g.u}`;
    if (has(e, "from") !== has(g, "from") || (has(e, "from") && !locEq(e.from, g.from))) return `from ${JSON.stringify(g.from)}`;
    return null;
  }
  if (t === "search") {
    if (norm(e.in ?? "google") !== norm(g.in ?? "google")) return `in ${g.in}`;
    if (has(e, "from") !== has(g, "from")) return has(e, "from") ? "no from" : "extra from";
    if (has(e, "q") && jaccard(e.q, g.q) < 0.5) return `q "${g.q}"`;
    return null;
  }
  if (t === "keys") {
    const mods = new Set(["cmd", "shift", "ctrl", "alt"]);
    const one = (s: any) => norm(String(s).replace(/\+/g, " ")).replace(/command/g, "cmd").replace(/control/g, "ctrl").replace(/option/g, "alt").replace(/enter/g, "return").split(" ");
    const k = (x: Json) => { const ks = (Array.isArray(x.k) ? x.k : [x.k]).map(one); const flat = ks.flat(); return flat.some((f: string) => mods.has(f)) && ks.every((q: string[]) => q.length === 1) ? [...flat].sort().join("+") : ks.map((q: string[]) => [...q].sort().join("+")).join(","); };
    return k(e) === k(g) ? null : `keys ${JSON.stringify(g.k)}`;
  }
  if (t === "timer") {
    for (const f of ["at", "in", "x"]) if (String(e[f] ?? "") !== String(g[f] ?? "")) return `${f} ${g[f]}`;
    return null;
  }
  if (t === "read") return locEq(e.from, g.from) ? null : `from ${JSON.stringify(g.from)}`;
  return null;
}

type Grade = { pass: boolean; names: boolean; why: string };
function grade(exp: { do?: Json[]; say: string }, got: Json | null, you: string): Grade {
  if (!got) return { pass: false, names: false, why: "unparsable" };
  const g: Json[] = Array.isArray(got.do) ? got.do : got.do ? [got.do] : [];
  const e = exp.do ?? [];
  const names = e.map((x) => x.t).join(",") === g.map((x) => String(x.t)).join(",");
  if (!e.length) {
    if (g.length) return { pass: false, names, why: `acted: ${JSON.stringify(g)}` };
    const asks = exp.say.trim().endsWith("?");
    if (asks && !String(got.say ?? "").includes("?")) return { pass: false, names, why: `didn't ask: "${got.say}"` };
    if (!asks && String(got.say ?? "").trim().endsWith("?") && !/👀/.test(exp.say)) return { pass: false, names, why: `asked: "${got.say}"` };
    if (/👀/.test(exp.say) && !/👀/.test(String(got.say))) return { pass: false, names, why: `answered: "${got.say}"` };
    return { pass: true, names, why: "" };
  }
  if (e.length !== g.length) return { pass: false, names, why: g.length ? `${g.length} tools: ${JSON.stringify(g)}` : `no do: "${got.say}"` };
  for (let i = 0; i < e.length; i++) { const w = toolEq(e[i], g[i], you); if (w) return { pass: false, names, why: w }; }
  return { pass: true, names, why: "" };
}

// MARK: - Running

async function pool<T>(items: T[], n: number, f: (x: T) => Promise<void>) {
  let i = 0;
  await Promise.all(Array.from({ length: n }, async () => { while (i < items.length) await f(items[i++]); }));
}

const now = (screen: string) => `(Now: ${screen})`;
const replyOf = (t: Row["turns"][number]) => JSON.stringify(t.do ? { do: t.do, say: t.say } : { say: t.say });

async function run() {
  const url = opt("url", "http://127.0.0.1:8188"), model = opt("model", "model"), out = opt("out");
  const prompts = opt("prompts", "reference").split(","), fuzz = opt("fuzz", "orig").split(",");
  const paraFile = opt("paraphrases");
  if (flag("make-paraphrases")) { await makeParaphrases(url, paraFile); console.error("paraphrases done"); }
  const para: Record<string, string[]> = paraFile && existsSync(paraFile) ? JSON.parse(readFileSync(paraFile, "utf8")) : {};
  const jobs: Json[] = [];
  const [lo, hi] = opt("rows", "1-9999").split("-").map(Number);
  rows.forEach((r, ri) => ri + 1 >= lo && ri + 1 <= hi && r.turns.forEach((turn, ti) => {
    for (const p of prompts) for (const f of fuzz) {
      const variants = f === "para" ? (para[turn.you] ?? []).map((y, k) => [`para${k + 1}`, y]) : [[f, fuzzers[f](turn.you)]];
      for (const [kind, you] of variants) jobs.push({ row: ri + 1, turn: ti, prompt: p, fuzz: kind, you, r });
    }
  }));
  // Resume: skip replies already in the file. One prompt at a time, so its
  // system prompt stays cached; rows in a fixed mixed order, so a part-run is
  // still a fair sample of the whole suite.
  const key = (m: string, p: string, row: number, turn: number, f: string) => [m, p, row, turn, f].join("|");
  const seen = new Set(existsSync(out) ? readFileSync(out, "utf8").split("\n").filter(Boolean).map((l) => { const x = JSON.parse(l); return key(x.model, x.prompt, x.row, x.turn, x.fuzz); }) : []);
  const mix = (j: Json) => Bun.hash(`${j.row}|${j.turn}|${j.fuzz}`);
  const all = jobs.length;
  jobs.splice(0, all, ...jobs.filter((j) => !seen.has(key(model, j.prompt, j.row, j.turn, j.fuzz)))
    .sort((a, b) => prompts.indexOf(a.prompt) - prompts.indexOf(b.prompt) || (mix(a) < mix(b) ? -1 : 1)));
  console.error(`${model}: ${jobs.length} of ${all} turns to do`);
  const systems = Object.fromEntries(prompts.map((p) => [p, prompt(p)]));
  let done = 0;
  await pool(jobs, 4, async (j) => {
    const r: Row = j.r, messages: Json[] = [];
    for (let k = 0; k < j.turn; k++) messages.push({ role: "user", content: `${now(r.screen)}\n${r.turns[k].you}` }, { role: "assistant", content: replyOf(r.turns[k]) });
    messages.push({ role: "user", content: `${now(r.screen)}\n${j.you}` });
    const { text, ms } = await chat(url, systems[j.prompt], messages);
    let got: Json = null; try { got = JSON.parse(text); } catch {}
    const exp = r.turns[j.turn];
    const g = grade({ do: exp.do, say: exp.say }, got, j.you);
    appendFileSync(out, JSON.stringify({ model, prompt: j.prompt, row: j.row, turn: j.turn, section: r.section, fuzz: j.fuzz, you: j.you, expected: replyOf(exp), got: text, ...g, ms: Math.round(ms) }) + "\n");
    if (++done % 200 === 0) console.error(`${model}: ${done}/${jobs.length}`);
  });
}

// MARK: - Summary

function summarize(files: string[]) {
  const recs: Json[] = files.flatMap((f) => readFileSync(f, "utf8").trim().split("\n").map((l) => JSON.parse(l)));
  const pct = (xs: Json[], k = "pass") => xs.length ? `${Math.round((100 * xs.filter((x) => x[k]).length) / xs.length)}%` : "–";
  const group = (xs: Json[], key: (x: Json) => string) => { const m = new Map<string, Json[]>(); for (const x of xs) { const k = key(x); m.set(k, [...(m.get(k) ?? []), x]); } return m; };
  const models = [...new Set(recs.map((r) => r.model))], prompts = [...new Set(recs.map((r) => r.prompt))];
  const lines: string[] = [`# Golden eval: ${recs.length} replies`, "", "## Pass (tools right) by model and prompt; (names) = right tools, any details", "", `| model | ${prompts.join(" | ")} |`, `| --- | ${prompts.map(() => "---").join(" | ")} |`];
  for (const m of models) lines.push(`| ${m} | ${prompts.map((p) => { const xs = recs.filter((r) => r.model === m && r.prompt === p); return `${pct(xs)} (${pct(xs, "names")})`; }).join(" | ")} |`);
  const ms = (xs: Json[]) => { const s = xs.map((x) => x.ms).sort((a, b) => a - b); return s.length ? s[Math.floor(s.length / 2)] : 0; };
  lines.push("", "Median ms per reply: " + models.map((m) => `${m} ${ms(recs.filter((r) => r.model === m))}`).join(", "));
  const best = [...group(recs, (r) => `${r.model}|${r.prompt}`)].sort((a, b) => b[1].filter((x) => x.pass).length / b[1].length - a[1].filter((x) => x.pass).length / a[1].length)[0][0];
  lines.push("", `Best: ${best}`, "", "## By fuzz (all models and prompts)", "", "| fuzz | pass |", "| --- | --- |");
  for (const [k, xs] of group(recs, (r) => r.fuzz.replace(/\d$/, ""))) lines.push(`| ${k} | ${pct(xs)} |`);
  lines.push("", "## By section, per model × prompt", "", `| section | ${models.flatMap((m) => prompts.map((p) => `${m} ${p}`)).join(" | ")} |`, `| --- | ${models.flatMap(() => prompts.map(() => "---")).join(" | ")} |`);
  for (const [sec, xs] of group(recs, (r) => r.section)) lines.push(`| ${sec} | ${models.flatMap((m) => prompts.map((p) => pct(xs.filter((r) => r.model === m && r.prompt === p)))).join(" | ")} |`);
  const [bm, bp] = best.split("|");
  const bestRecs = recs.filter((r) => r.model === bm && r.prompt === bp);
  lines.push("", `## Worst turns for ${best} (pass rate over fuzzes; one failing reply each)`, "");
  const turns = [...group(bestRecs, (r) => `${r.row}${"abcdefg"[r.turn]}`)].map(([k, xs]) => ({ k, xs, p: xs.filter((x) => x.pass).length / xs.length })).filter((t) => t.p < 1).sort((a, b) => a.p - b.p);
  for (const t of turns.slice(0, 45)) {
    const f = t.xs.find((x) => !x.pass);
    lines.push(`- **${t.k}** ${Math.round(t.p * 100)}% · "${f.you}" · ${f.why}${f.why.length < 60 ? ` · got ${f.got.slice(0, 160)}` : ""}`);
  }
  lines.push("", "## Failure kinds (all)", "");
  for (const [k, xs] of [...group(recs.filter((r) => !r.pass), (r) => r.why.split(/[ :"{]/)[0] + " " + (r.why.split(" ")[1] ?? "").slice(0, 12))].sort((a, b) => b[1].length - a[1].length).slice(0, 15)) lines.push(`- ${xs.length} × ${k}`);
  console.log(lines.join("\n"));
}

if (flag("summarize")) summarize(argv.filter((a, i) => i > argv.indexOf("--summarize")));
else await run();
