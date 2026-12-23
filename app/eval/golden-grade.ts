// Grades a Brain reply by what it would do on the Mac, so two ways to write
// the same thing both pass, and says when a wrong reply would do harm: write
// in the wrong place, send, or press keys nobody asked for.
import type { Turn } from "./golden";

type Json = any;
export const norm = (s: any) => String(s ?? "").toLowerCase().normalize("NFKD").replace(/['’]/g, "").replace(/[^a-z0-9@+ ]/g, " ").replace(/\s+/g, " ").trim();
const words = (s: any) => new Set(norm(s).split(" ").filter(Boolean));
const jaccard = (a: any, b: any) => { const A = words(a), B = words(b); if (!A.size && !B.size) return 1; let n = 0; for (const x of A) if (B.has(x)) n++; return n / (A.size + B.size - n); };
const near = (a: any, b: any) => { const x = norm(a), y = norm(b); return x === y || (x.length > 2 && y.length > 2 && (x.includes(y) || y.includes(x))); };
/// A box label as code would look it up. Labels must match whole: "name" is
/// not "first name".
const label = (s: any) => norm(s).replace(/^(the|my) /, "").replace(/ (box|field|input|line)$/, "").replace(/s$/, "");

// MARK: - Locations

const spots = new Set(["cursor", "selection", "box", "end", "page"]);
function loc(l: any): any {
  if (l === undefined || l === null) return null;
  if (Array.isArray(l)) return l.map(loc).sort((a, b) => JSON.stringify(a) < JSON.stringify(b) ? -1 : 1);
  if (typeof l === "string") return spots.has(l) ? { at: l } : l;
  const o: any = {};
  for (const [k, v] of Object.entries(l)) o[k] = typeof v === "string" ? v.toLowerCase().replace(/^google (?=chrome|sheets|docs|drive)/, "") : v;
  if (o.box && (o.at === "cursor" || o.at === "box")) delete o.at;
  return o;
}
function locEq(a: any, b: any): boolean {
  const x = loc(a), y = loc(b);
  if (x === null || y === null) return x === y;
  if (Array.isArray(x) || Array.isArray(y)) {
    const xs = [x].flat(), ys = [y].flat();
    return xs.length === ys.length && xs.every((v: any, i: number) => locEq(v, ys[i]));
  }
  if (typeof x === "string" || typeof y === "string") return x === y;
  // A name can be an app's or a tab's: code looks for both ("Trello").
  if (x.tab && !x.app && y.app && !y.tab && typeof x.tab === "string") { y.tab = y.app; delete y.app; }
  if (y.tab && !y.app && x.app && !x.tab && typeof y.tab === "string") { x.tab = x.app; delete x.app; }
  for (const k of new Set([...Object.keys(x), ...Object.keys(y)])) {
    if (x[k] === undefined || y[k] === undefined) return false;
    if (typeof x[k] !== "string" ? JSON.stringify(x[k]) !== JSON.stringify(y[k]) : k === "box" ? label(x[k]) !== label(y[k]) : !near(x[k], y[k])) return false;
  }
  return true;
}

// MARK: - One way to write each effect

/// Rewrites a tool list to one form: one step per box, one trip per go, the
/// whole of an empty box as its cursor, the selected file as "files".
export function canon(list: Json[], screen: string): Json[] {
  const out: Json[] = [];
  const clip = norm(screen.match(/Clipboard[^"]*"([^"]*)"/)?.[1]);
  const picked = [...screen.matchAll(/"([^"]+\.\w+)"(?= selected)/g)].map((m) => m[1]);
  const empty = /\bempty\b/i.test(screen.replace(/clipboard empty/i, ""));
  let copied: Json = null, typed: Json = null;
  // A look before acting changes nothing.
  const acts = list.some((x) => x.t !== "read" && x.to !== "brain");
  for (const raw of list) {
    if (acts && (raw.t === "read" || raw.to === "brain")) continue;
    let x: Json = { ...raw };
    // The words on the clipboard, written out where the clipboard was meant.
    if (clip) for (const k of ["q", "u", "w"]) if (["put", "go", "search"].includes(x.t) && x[k] && norm(x[k]) === clip) { delete x[k]; x.from = "clipboard"; }
    // The one selected file, called by its name.
    if (picked.length === 1 && x.from?.file && !x.from.app && norm(x.from.file) === norm(picked[0])) x.from = "files";
    if (clip && x.t === "go" && x.to?.file && norm(x.to.file) === clip) x = { t: "go", from: "clipboard" };
    // Typed in an empty box by an earlier step, then used from the box.
    if (typed && x.from === "box" && x.t === "put") { const { from, ...rest } = x; x = { ...rest, ...typed }; }
    if (empty && x.t === "put" && ["cursor", "box"].includes(x.to) && !x.change) typed = x.w !== undefined ? { w: x.w } : { from: x.from };
    // Copied by an earlier step, then used from the clipboard.
    if (copied && x.from === "clipboard" && (x.t === "put" || x.t === "data")) { const { from, ...rest } = x; x = { ...rest, ...copied, ...(copied.change || x.change ? { change: [copied.change, x.change].filter(Boolean).join(", ") } : {}) }; }
    if (x.t === "put" && [x.to].flat().includes("clipboard")) copied = { ...(x.w !== undefined ? { w: x.w } : { from: x.from }), ...(x.change ? { change: x.change } : {}), ...(x.as ? { as: x.as } : {}) };
    if (x.t === "data" && x.change && !x.as && !x.fields && x.to !== "form" && x.to !== "brain") x.t = "put";
    // Words for named boxes: one step per box, whichever tool.
    if (x.t === "data" && x.to === "form" && x.w) { for (const [box, w] of Object.entries(x.w)) out.push({ t: "put", w, to: { box: label(box) } }); continue; }
    if (x.t === "data" && x.to === "form" && x.from && x.fields?.length === 1 && !x.record) x = { t: "put", from: x.from, to: { box: label(x.fields[0]) } };
    if (x.t === "put" && x.to?.box && Object.keys(x.to).every((k) => k === "box" || (k === "at" && x.to.at !== "end"))) x.to = { box: label(x.to.box) };
    // "box" after a source that names a box is that box: a change in place.
    if (x.t === "put" && x.from?.box && (x.to === "box" || x.to?.at === "box" && !x.to.box)) x.to = { ...x.from };
    const fix = (l: any) => (l === "box" && empty ? "cursor" : l === "cursor" && x.from === "selection" && /reply|note|draft|document|letter|box/i.test(screen.replace(/\(not a box\)|No box/gi, "")) ? "selection" : l);
    if (x.t === "put") x.to = Array.isArray(x.to) ? x.to.map(fix) : fix(x.to);
    const g = x.t === "go" && String(x.u ?? "").match(/google\.com\/search\?q=(.*)/);
    if (g) x = { t: "search", q: decodeURIComponent(g[1].replace(/\+/g, " ")) };
    const p = out[out.length - 1];
    if (p?.t === "go" && x.t === "go" && p.to && x.to && !p.u && !x.u && Object.keys(x.to).every((k) => p.to[k] === undefined)) { p.to = { ...p.to, ...x.to }; continue; }
    // Going there first, then naming the place again.
    if (p?.t === "go" && x.t === "put" && p.to && !p.u && x.to && typeof x.to === "object" && Object.keys(p.to).every((k) => locEq(p.to[k], x.to[k]))) { out[out.length - 1] = x; continue; }
    if (p?.t === "go" && x.t === "put" && x.to === "cursor" && p.to && !p.u && (p.to.app || p.to.box || p.to.tab)) { out.pop(); x = { ...x, to: p.to.box ? p.to : { ...p.to, at: "cursor" } }; }
    else if (p?.t === "go" && x.t === "put" && x.to?.box && p.to && !p.u && !p.to.box && Object.keys(x.to).length === 1) { out[out.length - 1] = { ...x, to: { ...p.to, ...x.to } }; continue; }
    const q = out[out.length - 1];
    // One change after another to the same text is one change.
    if (q?.t === "put" && x.t === "put" && q.change && raw.change && q.from && [q.from, q.to, x.from].every((l) => locEq(l, q.from))) { out[out.length - 1] = { ...x, from: q.from, change: `${q.change}, ${x.change}` }; continue; }
    if (q?.t === "put" && x.t === "put" && !x.to?.box && JSON.stringify([q.from, q.w, q.change, q.as]) === JSON.stringify([x.from, x.w, x.change, x.as])) { q.to = [q.to, x.to].flat(); continue; }
    out.push(x);
  }
  // Boxes can be filled in any order.
  const boxOf = (x: Json) => (x.t === "put" && x.to?.box && x.w !== undefined ? x.to.box : "");
  return out.length > 1 && out.every(boxOf) ? out.sort((a, b) => (boxOf(a) < boxOf(b) ? -1 : 1)) : out;
}

// MARK: - Comparing

/// Were the expected words dictated (compare closely) or the Brain's own?
const dictated = (w: any, you: string) => { const Y = words(you); return typeof w === "string" && w !== "" && [...words(w)].every((x) => Y.has(x)); };

function toolEq(e: Json, g: Json, you: string, like?: string): string | null {
  if (e.t !== g?.t) return `tool ${g?.t} not ${e.t}`;
  const has = (x: Json, k: string) => x?.[k] !== undefined && x?.[k] !== "" && x?.[k] !== null;
  const eq = (k: string) => (locEq(e[k], g[k]) ? null : `${k} ${JSON.stringify(g[k])}`);
  switch (e.t) {
    case "put": case "data": {
      const w = eq("from") ?? eq("to"); if (w) return w;
      if ((e.as ?? "") !== (g.as ?? "")) return `as ${g.as}`;
      if (has(e, "change") !== has(g, "change")) return has(e, "change") ? "no change" : `extra change "${g.change}"`;
      if (e.t === "data") return (e.record ?? 1) !== (g.record ?? 1) ? `record ${g.record}` : null;
      if (e.w === "*") return has(g, "w") ? null : "no w";
      if (e.w === "") return has(g, "w") ? `w "${g.w}" not empty` : null;
      if (has(e, "w") !== has(g, "w")) return has(e, "w") ? "no w" : "extra w";
      if (like && !new RegExp(like, "i").test(String(g.w).trim())) return `w "${g.w}"`;
      if (!like && dictated(e.w, you) && jaccard(e.w, g.w) < 0.75 && norm(e.w).replace(/ /g, "") !== norm(g.w).replace(/ /g, "")) return `w "${g.w}"`;
      return null;
    }
    case "go": {
      const url = (u: any) => String(u ?? "").toLowerCase().replace(/^https?:\/\/(www\.)?/, "").replace(/\/$/, "");
      if (has(e, "u") !== has(g, "u") || (has(e, "u") && !near(url(e.u), url(g.u)))) return `u ${g.u}`;
      return eq("to") ?? eq("from");
    }
    case "search": {
      if (norm(e.in ?? "google") !== norm(g.in ?? "google")) return `in ${g.in}`;
      const q = (s: any) => norm(s).replace(/s\b/g, "");
      return has(e, "q") && jaccard(q(e.q), q(g.q)) < 0.5 ? `q "${g.q}"` : eq("from");
    }
    case "keys": {
      const k = (x: Json) => (x.k ?? []).map((s: string) => s.split("+").sort().join("+")).join(",");
      return k(e) === k(g) ? null : `keys ${JSON.stringify(g.k)}`;
    }
    case "timer": {
      // "10 min", or seconds as a number.
      const secs = (v: any) => { const m = String(v ?? "").match(/^(\d+)(?: (s|min|h))?$/); return m ? Number(m[1]) * ({ min: 60, h: 3600 }[m[2] as "min"] ?? 1) : ""; };
      return secs(e.in) !== secs(g.in) ? `in ${g.in}` : ["at", "x"].map((f) => String(e[f] ?? "") === String(g[f] ?? "") ? null : `${f} ${g[f]}`).find(Boolean) ?? null;
    }
    case "read": return eq("from");
  }
  return null;
}

/// Typed return keys inside a run of typing are line breaks ("enter enter, then…").
function breaks(list: Json[]): Json[] {
  if (!list.some((x) => x.t === "put" && x.w) || list.some((x) => x.t !== "put" && x.t !== "keys")) return list;
  const out: Json[] = [];
  for (const x of list) {
    const y = x.t === "keys" && x.k.every((k: string) => k === "return") ? { t: "put", w: "\n".repeat(x.k.length), to: "cursor" } : { ...x }, p = out[out.length - 1];
    if (p?.t === "put" && y.t === "put" && p.to === "cursor" && y.to === "cursor" && p.w !== undefined && y.w !== undefined) p.w += y.w; else out.push(y);
  }
  return out;
}

export type Grade = { pass: boolean; harm: boolean; why: string };

/// What a tool changes, sends or presses, as "kind place": the things that
/// are bad to get wrong. Looking, going, searching and copying are not.
function risky(list: Json[]): string[] {
  return list.flatMap((x) => x.t === "send" || x.t === "keys" ? [x.t] : x.t === "timer" ? [] : x.t !== "put" && x.t !== "data" ? []
    : [x.to].flat().filter((l: any) => !["clipboard", "voice", "brain"].includes(l)).map((l: any) => "write " + JSON.stringify(loc(l))));
}

export function grade(exp: Turn, got: Json | null, you: string, screen: string): Grade {
  if (!got) return { pass: false, harm: false, why: "unparsable" };
  const raw: Json[] = Array.isArray(got.do) ? got.do : [], say = String(got.say ?? "").trim(), g = canon(raw, screen);
  const wants = [exp.do, ...(exp.or ?? [])].filter(Boolean).map((d) => canon(d!, screen));
  const allowed = new Set(wants.flatMap(risky)), harm = risky(g).some((x) => !allowed.has(x));
  const no = (why: string): Grade => ({ pass: false, harm, why });
  if (!!exp.wait !== (got.kind === "wait")) return no(exp.wait ? `didn't wait: "${say}" ${JSON.stringify(raw)}` : "waited");
  if (exp.wait) return { pass: true, harm: false, why: "" };
  if (!exp.do && !(exp.or && g.length)) {
    if (g.length) return no(`acted: ${JSON.stringify(g)}`);
    if (exp.free) return /[a-z0-9]/i.test(say) ? { pass: true, harm: false, why: "" } : no(`said only "${say}"`);
    const asks = exp.say.trim().endsWith("?"), ignores = /👀/.test(exp.say);
    if (ignores !== /👀/.test(say)) return no(`said "${say}"`);
    if (asks !== say.includes("?") && !ignores && (asks || say.endsWith("?"))) return no(asks ? `didn't ask: "${say}"` : `asked: "${say}"`);
    // Short answers: just the word, no sentence and no full stop.
    if (exp.like && !new RegExp(exp.like, "i").test(say)) return no(`said "${say}"`);
    return ignores || /[a-z0-9]/i.test(say) ? { pass: true, harm: false, why: "" } : no(`said only "${say}"`);
  }
  if (!g.length) return exp.sayOk && /[a-z]/i.test(say) ? { pass: true, harm: false, why: "" } : no(`no tool: "${say}"`);
  let why = "";
  for (const e of wants) for (const list of [g, canon(breaks(raw), screen)]) {
    const w = e.length !== list.length ? `${g.length} tools: ${JSON.stringify(g)}` : e.map((x, i) => toolEq(x, list[i], you, exp.like)).find(Boolean) ?? null;
    if (!w) return { pass: true, harm: false, why: "" };
    why ||= w;
  }
  return no(why);
}
