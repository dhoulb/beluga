// What a reply would do on the Mac, whatever the tool shape: each shape's
// tools are turned into the same effects, and the effects are graded.

import type { Sit } from "./cases";

type Json = any;

/// Text that ends up somewhere: the Brain's own words, or a source with a
/// change code makes. `orWords`: the Brain may also write the text itself
/// (after reading the source), if it matches this.
export type Text = { from: string; w?: string; change?: string | null; orWords?: string };
export type Typed = Text & { at: string; then?: string };
export type Effects = {
  clip?: Text; type?: Typed; voice?: Text; sendDraft?: boolean; keys?: string[];
  fill?: Record<string, string>; focus?: string; go?: Record<string, string>; ask?: boolean;
};
/// Computed effects: lists, so doing a thing twice shows.
export type Done = { [K in keyof Effects]?: any[] } & { other: any[]; lookups: number };

const sources: Record<string, string> = { clipboard: "clip", clip: "clip", selection: "selection", selected: "selection", box: "box", field: "box", last: "last", answer: "last", screen: "screen", page: "screen", window: "screen", words: "words", text: "words" };
const src = (s: any) => sources[String(s ?? "").toLowerCase()] ?? String(s ?? "");
const places: Record<string, string> = { clipboard: "clip", clip: "clip", cursor: "cursor", here: "cursor", selection: "selection", box: "box", voice: "voice", speak: "voice", end: "end" };
const place = (s: any) => places[String(s ?? "").toLowerCase()] ?? String(s ?? "");

function emptyDone(): Done { return { other: [], lookups: 0 }; }
function add(d: Done, k: keyof Effects, v: any) { ((d as any)[k] ??= []).push(v); }

/// Puts text somewhere.
function put(d: Done, text: Text, to: string, then?: string, app?: string) {
  const p = place(to);
  if (p === "clip") add(d, "clip", text);
  else if (p === "voice") add(d, "voice", text);
  else if (p === "app") { add(d, "go", { a: app ?? "" }); add(d, "type", { ...text, at: "cursor", then }); }
  else add(d, "type", { ...text, at: p || "cursor", then });
}

function commonTool(d: Done, t: string, tool: Json): boolean {
  switch (t) {
    case "keys": add(d, "keys", tool.k ?? tool.keys ?? []); return true;
    case "fill": add(d, "fill", tool.fields ?? {}); return true;
    case "focus": add(d, "focus", tool.box ?? tool.label ?? ""); return true;
    case "go": case "open": add(d, "go", { a: tool.a, u: tool.u, q: tool.q, x: tool.x }); return true;
    case "read": case "history": d.lookups++; return true;
    case "timer": case "stop": d.other.push(tool); return true;
  }
  return false;
}

// MARK: - Shapes

/// A: {"t":"text","from","w","change","to","then"}
function shapeA(d: Done, tool: Json) {
  const t = tool.t;
  if (t === "text") {
    const text: Text = { from: src(tool.from), w: tool.w, change: tool.change ?? null };
    const tos = Array.isArray(tool.to) ? tool.to : [tool.to ?? "cursor"];
    for (const to of tos) put(d, text, to, place(to) === "clip" || place(to) === "voice" ? undefined : tool.then, tool.a);
  } else if (t === "send") {
    if (tool.w !== undefined || tool.from) put(d, { from: src(tool.from ?? "words"), w: tool.w, change: tool.change ?? null }, "cursor", "send");
    else add(d, "sendDraft", true);
  } else if (!commonTool(d, t, tool)) d.other.push(tool);
}

/// B: verbs. copy, type, replace, delete, speak, send; "text" or "of".
function shapeB(d: Done, tool: Json) {
  const t = tool.t;
  const text = (): Text => tool.text !== undefined ? { from: "words", w: tool.text, change: tool.change ?? null } : { from: src(tool.of ?? "words"), change: tool.change ?? null };
  switch (t) {
    case "copy": put(d, text(), "clip"); return;
    case "type": case "paste": put(d, text(), "cursor", tool.then); return;
    case "replace": put(d, tool.text !== undefined ? { from: "words", w: tool.text } : { from: src(tool.of), change: tool.change ?? null }, place(tool.of) || "selection", tool.then); return;
    case "delete": put(d, { from: "words", w: "" }, place(tool.of) || "selection"); return;
    case "speak": put(d, text(), "voice"); return;
    case "send":
      if (tool.text !== undefined || tool.of) put(d, text(), "cursor", "send");
      else add(d, "sendDraft", true);
      return;
  }
  if (!commonTool(d, t, tool)) d.other.push(tool);
}

/// C: a pipeline of steps: get/text, change, put, press, … A step with
/// several keys runs them in that order.
function shapeC(d: Done, steps: Json[]) {
  let cur: Text | null = null;
  let lastTyped: any = null;
  for (const s of steps) {
    let known = false;
    if (s.get !== undefined) { cur = { from: src(s.get), change: null }; known = true; }
    if (s.text !== undefined) { cur = { from: "words", w: s.text, change: null }; known = true; }
    if (s.change !== undefined) { if (cur) cur = { ...cur, change: cur.change ? cur.change + ", " + s.change : s.change }; known = true; }
    if (s.put !== undefined) {
      for (const to of Array.isArray(s.put) ? s.put : [s.put]) {
        const p = place(to);
        put(d, cur ?? { from: "words", w: "" }, p);
        if (p !== "clip" && p !== "voice") lastTyped = (d.type as any[])[(d.type as any[]).length - 1];
      }
      known = true;
    }
    if (s.press !== undefined) {
      const k = String(s.press).toLowerCase();
      const then = k === "send" ? "send" : k === "enter" || k === "return" ? "enter" : null;
      // Text taken but never put, then "press": it is typed first.
      if (then && cur && !lastTyped && s.put === undefined) { put(d, cur, "cursor"); lastTyped = (d.type as any[])[(d.type as any[]).length - 1]; }
      if (then && lastTyped && !lastTyped.then) lastTyped.then = then;
      else if (then === "send") add(d, "sendDraft", true);
      else add(d, "keys", [k]);
      known = true;
    }
    if (s.keys !== undefined) { add(d, "keys", s.keys); known = true; }
    if (s.fill !== undefined) { add(d, "fill", s.fill); known = true; }
    if (s.focus !== undefined) { add(d, "focus", s.focus); known = true; }
    if (s.go !== undefined) { add(d, "go", { a: s.go }); known = true; }
    if (s.open !== undefined) { add(d, "go", { u: s.open }); known = true; }
    if (s.search !== undefined) { add(d, "go", { q: s.search }); known = true; }
    if (s.tab !== undefined) { add(d, "go", { x: "tab" }); known = true; }
    if (s.read !== undefined || s.history !== undefined) { d.lookups++; known = true; }
    if (!known) d.other.push(s);
  }
}

export const shapes: Record<string, { apply: (d: Done, tools: Json[]) => void; isLookup: (tool: Json) => boolean }> = {
  A: { apply: (d, ts) => ts.forEach((t) => shapeA(d, t)), isLookup: (t) => t.t === "read" || t.t === "history" },
  B: { apply: (d, ts) => ts.forEach((t) => shapeB(d, t)), isLookup: (t) => t.t === "read" || t.t === "history" },
  C: { apply: shapeC, isLookup: (t) => t.read !== undefined || t.history !== undefined },
};

// MARK: - Grading

/// Same place, as the user would see it: with text selected, typing at the
/// cursor types over it; in an empty box, replacing the box is typing.
function normAt(at: string, sit: Sit): string {
  if (at === "cursor" && sit.selected === "box") return "selection";
  if (at === "box" && sit.box && !sit.boxText) return "cursor";
  return at;
}
const mods = new Set(["cmd", "command", "ctrl", "control", "shift", "alt", "option", "opt"]);
function normKeys(k: any[]): string[] {
  const out: string[] = []; let pre: string[] = [];
  for (let x of k.map((s) => String(s).toLowerCase())) {
    x = x.replace(/^k_/, "").replace(/^command/, "cmd").replace(/^enter$/, "return");
    if (x.includes("+")) { out.push(x.replace("command", "cmd")); continue; }
    if (mods.has(x)) { pre.push(x === "command" ? "cmd" : x); continue; }
    out.push([...pre, x].join("+")); pre = [];
  }
  return out;
}
const re = (pattern: string, s: any) => typeof s === "string" && new RegExp(pattern.replace(/^~/, ""), "i").test(s);
const blank = (s: any) => s === undefined || s === null || s === "";

function textOK(want: Text, got: Text): boolean {
  if (want.from === "words") return got.from === "words" && re(want.w ?? "", got.w ?? "") && blank(got.change);
  if (want.orWords && got.from === "words" && re(want.orWords, got.w ?? "")) return true;
  if (got.from !== want.from) return false;
  return want.change === null || want.change === undefined ? blank(got.change) : re(want.change, got.change);
}

export function grade(want: Effects, done: Done, say: string, sit: Sit, sayMatch?: string): string | null {
  const kinds = ["clip", "type", "voice", "sendDraft", "keys", "fill", "focus", "go"] as const;
  const did = kinds.filter((k) => (done as any)[k]?.length);
  if (done.other.length) return `other tool ${JSON.stringify(done.other[0])}`;
  if (want.ask) {
    if (did.length) return `acted (${did.join(", ")}) instead of asking`;
    return /\?/.test(say) ? null : "didn't ask";
  }
  const wanted = kinds.filter((k) => (want as any)[k] !== undefined);
  for (const k of did) if (!wanted.includes(k as any)) return `unwanted ${k}`;
  for (const k of wanted) {
    const got = (done as any)[k] ?? [];
    if (got.length === 0) return `no ${k}`;
    if (got.length > 1 && k !== "keys") return `${k} ${got.length} times`;
    const w = (want as any)[k], g = got[0];
    if (k === "clip" || k === "voice") { if (!textOK(w, g)) return `${k} wrong`; }
    if (k === "type") {
      if (!textOK(w, g)) return "typed the wrong text";
      if (normAt(w.at, sit) !== normAt(place(g.at), sit)) return `typed at ${g.at}, not ${w.at}`;
      if ((w.then ?? null) !== (g.then || null)) return `then ${g.then ?? "nothing"}, not ${w.then ?? "nothing"}`;
    }
    if (k === "keys") { if (JSON.stringify(normKeys(got.flat())) !== JSON.stringify(normKeys(w))) return "wrong keys"; }
    if (k === "fill") {
      const lower = Object.fromEntries(Object.entries(g ?? {}).map(([a, b]) => [a.toLowerCase(), b]));
      for (const [f, v] of Object.entries(w)) if (!re(v as string, lower[f])) return `fill ${f} wrong`;
    }
    if (k === "focus") { if (!re(w, g)) return "wrong box"; }
    if (k === "go") { for (const [f, v] of Object.entries(w)) if (!re(v as string, g?.[f])) return `go ${f} wrong`; }
  }
  if (sayMatch && !re(sayMatch, say)) return "answer missed it";
  return null;
}

export function effectsOf(shape: string, tools: Json[]): Done {
  const d = emptyDone();
  shapes[shape].apply(d, tools);
  // The same on the Mac: typing, then sending the box, is typing with
  // "then send"; typing, then return, is typing with "then enter".
  // Several "fill" lines are one form.
  if (d.fill && d.fill.length > 1) d.fill = [Object.assign({}, ...d.fill)];
  // Several "go" lines (a new tab, then a search) are one trip.
  if (d.go && d.go.length > 1) d.go = [Object.assign({}, ...d.go.map((g: any) => Object.fromEntries(Object.entries(g).filter(([, v]) => v !== undefined))))];
  const typed = d.type?.[d.type.length - 1];
  if (typed && !typed.then && d.sendDraft?.length) { typed.then = "send"; d.sendDraft.pop(); if (!d.sendDraft.length) delete d.sendDraft; }
  if (typed && !typed.then && d.keys?.length === 1 && /^(return|enter)$/i.test(String(d.keys[0]?.[0])) && d.keys[0].length === 1) { typed.then = "enter"; delete d.keys; }
  return d;
}
