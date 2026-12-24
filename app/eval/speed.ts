// How fast the Brain answers with Beluga's real prompt and cache: starts its own
// llama-server (never Beluga's), goes through a short conversation the way the
// app does (warm-up at launch, the Now line ahead of the words, pause checks,
// the answer, a text change, the next turn) and prints how many tokens were
// read again and how long the first words took.
//
//   bun eval/speed.ts --model <file.gguf> [--runs 2] [--short] [--server llama-server] [-- <extra llama-server flags>]
import { readFileSync } from "fs";
import { join } from "path";
import { pauseNote } from "./reply-format";

const argv = process.argv.slice(2), dash = argv.indexOf("--");
const own = dash < 0 ? argv : argv.slice(0, dash), extra = dash < 0 ? [] : argv.slice(dash + 1);
const opt = (k: string, d = "") => { const i = own.indexOf("--" + k); return i >= 0 ? own[i + 1] ?? "" : d; };
const swift = (file: string, name: string) => {
  const text = readFileSync(join(import.meta.dir, "../Sources/Library", file), "utf8");
  const block = text.match(new RegExp(`static let ${name} = #?"""\\n([\\s\\S]*?)\\n    """`))![1];
  return block.split("\n").map((l) => l.replace(/^ {4}/, "")).join("\n");
};
// --short: the rules and instruction without the examples, as a fine-tuned model is given.
const system = [swift("Tools/BrainPrompt.swift", "rules"), swift("SystemPrompts.swift", "main"), ...(own.includes("--short") ? [] : [swift("Tools/BrainPrompt.swift", "examples")])].map((s) => s.trim()).join("\n\n");
const waits = swift("Tools/BrainPrompt.swift", "grammar"), answers = swift("Tools/BrainPrompt.swift", "answerGrammar");
const change = swift("SystemPrompts.swift", "change");

const paused = (you: string) => you + pauseNote(you);

type Message = { role: string; content: string };
const port = 18_000 + Math.floor(Math.random() * 900), url = `http://127.0.0.1:${port}`;

async function ask(name: string, messages: Message[], o: { grammar?: string; max?: number; system?: string } = {}) {
  const start = performance.now();
  const res = await fetch(`${url}/v1/chat/completions`, {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ model: "x", messages: [{ role: "system", content: o.system ?? system }, ...messages], stream: true, reasoning_effort: "none", temperature: 0, ...(o.max ? { max_tokens: o.max } : {}), ...(o.grammar ? { grammar: o.grammar } : {}) }),
  });
  let first = 0, text = "", timings: any = {}, left = "";
  const decoder = new TextDecoder();
  for await (const bytes of res.body as any) {
    left += decoder.decode(bytes, { stream: true });
    const lines = left.split("\n");
    left = lines.pop()!;
    for (const line of lines) {
      if (!line.startsWith("data: {")) continue;
      const event = JSON.parse(line.slice(6));
      const piece = event.choices?.[0]?.delta?.content ?? "";
      if (piece && !first) first = performance.now() - start;
      text += piece;
      if (event.timings) timings = event.timings;
    }
  }
  const total = performance.now() - start;
  console.log([name.padEnd(26), `${timings.prompt_n ?? "?"} read again`.padEnd(18), `${timings.cache_n ?? "?"} cached`.padEnd(16), `first ${Math.round(first || total)} ms`.padEnd(16), `all ${Math.round(total)} ms`.padEnd(14), text.slice(0, 70).replace(/\n/g, " ")].join(" "));
  return text;
}

const user = (content: string): Message => ({ role: "user", content }), said = (content: string): Message => ({ role: "assistant", content });

for (let run = 1; run <= Number(opt("runs", "2")); run++) {
  const server = Bun.spawn([opt("server", "llama-server"), "-m", opt("model"), "--host", "127.0.0.1", "--port", String(port), "--offline", ...extra], { stdout: "ignore", stderr: "ignore" });
  try {
    for (let i = 0; i < 240; i++) { if ((await fetch(`${url}/health`).catch(() => null))?.ok) break; await Bun.sleep(250); }
    const slots = await fetch(`${url}/slots`).then((r) => r.json()).catch(() => []);
    console.log(`\nRun ${run}: ${Array.isArray(slots) ? slots.length : "?"} slots of ${slots[0]?.n_ctx ?? "?"} tokens. Flags: ${extra.join(" ") || "none"}`);
    const now = (s: string) => `(Now: ${s})\n`;
    const one = "Safari, \"BBC News\". Nothing selected, no box has the cursor. Clipboard: 12 words. It's Wed 20:15.";
    const two = "Mail, \"Re: Dinner\". Cursor in a box with text. Clipboard: 12 words. It's Wed 20:16.";
    const words = "What's the capital of Peru?";
    await ask("launch warm-up", [user("Hi")], { max: 1 });
    await ask("turn 1, Now line ahead", [user(now(one) + "ok")], { max: 1 });
    await ask("pause check, waits", [user(now(one) + paused("What's the capital <pause 0.4s>"))], { grammar: waits });
    await ask("pause check, answers", [user(now(one) + paused(words + " <pause 0.4s>"))], { grammar: waits });
    const history = [user(now(one) + words), said(await ask("end of turn", [user(now(one) + words)], { grammar: answers }))];
    await ask("turn 2, Now line ahead", [...history, user(now(two + ' You just said "Lima".') + "ok")], { max: 1 });
    const second = user(now(two + ' You just said "Lima".') + "Make this shorter");
    const reply = await ask("turn 2, tools", [...history, second], { grammar: answers });
    await ask("changing 90 words", [user(`Instruction: shorter\n<text>\n${"Hi Sam, thanks so much for dinner last night, it was lovely to see everyone again and the food was great. ".repeat(5)}\n</text>`)], { system: change });
    const longer = [...history, second, said(reply)];
    await ask("turn 3, Now line ahead", [...longer, user(now(two) + "ok")], { max: 1 });
    await ask("turn 3, answer", [...longer, user(now(two) + "How many grams in a pound?")], { grammar: answers });
    const rss = Number(new TextDecoder().decode(Bun.spawnSync(["ps", "-o", "rss=", "-p", String(server.pid)]).stdout)) / 1e6;
    console.log(`Memory ${rss.toFixed(1)} GB`);
  } finally {
    server.kill();
    await server.exited;
  }
}
