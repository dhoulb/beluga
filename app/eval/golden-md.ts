// Writes docs/golden.md from eval/golden.ts: numbered rows for review.
//   bun eval/golden-md.ts
import { writeFileSync } from "fs";
import { join } from "path";
import { rows, sections } from "./golden";

const cell = (s: string) => s.replace(/\|/g, "\\|").replace(/\n/g, "<br>");
const code = (d: any) => "`" + JSON.stringify(d).replace(/\|/g, "\\|") + "`";
const out: string[] = [
  "# Golden suite",
  "",
  "How Beluga should behave, turn by turn. Generated from `app/eval/golden.ts` by `bun eval/golden-md.ts`: edit that file, not this one. The tools and decisions D1–D12 are in [`tools.md`](tools.md).",
  "",
  "Each row: what is on screen, the conversation (your words and Beluga's spoken reply; an emoji alone shows on the notch and is not spoken), what should happen on the Mac, and the tool line (in the from/to shape). With several turns, the lines match by letter. **Note** marks an open question.",
  "",
];
let n = 0;
for (const section of sections) {
  const inSection = rows.filter((r) => r.section === section);
  if (!inSection.length) continue;
  out.push(`## ${section}`, "", "| # | On screen | Conversation | What should happen | Tool line |", "| --- | --- | --- | --- | --- |");
  for (const r of inSection) {
    n++;
    const many = r.turns.length > 1;
    const tag = (i: number) => (many ? `**${String.fromCharCode(97 + i)}.** ` : "");
    const convo = r.turns.map((t, i) => `${tag(i)}**You:** ${t.you}<br>**Beluga:** ${t.say || "*(code says the failure line)*"}`).join("<br>");
    const happens = r.turns.map((t, i) => tag(i) + t.happens).join("<br>") + (r.note ? `<br>**Note:** ${r.note}` : "");
    const tools = r.turns.map((t, i) => tag(i) + (t.do ? t.do.map(code).join("<br>") : "none")).join("<br>");
    out.push(`| ${n} | ${cell(r.screen)} | ${cell(convo)} | ${cell(happens)} | ${tools.replace(/\n/g, "\\n")} |`);
  }
  out.push("");
}
writeFileSync(join(import.meta.dir, "..", "..", "docs", "golden.md"), out.join("\n"));
console.log(`${n} rows`);
