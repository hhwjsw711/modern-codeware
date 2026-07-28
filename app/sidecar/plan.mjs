// Turns an utterance plus the on-screen target list into a UI action plan.
//
// Runs through the user's own Claude Code — the SDK spawns their installed binary and
// inherits its config, so their Slack and GitHub connectors come along for free and no
// API key is involved. Requires the CLI to be logged in: credentials are stored
// separately from the desktop app, so a working desktop app is not sufficient.
//
// Tools are disabled. This call plans; it must not touch the filesystem or run
// commands. Execution happens in Swift, which is the only side that can see the AX
// tree, and the only side that can refuse an irreversible step.

import { query } from "@anthropic-ai/claude-agent-sdk";

const SYSTEM = `You convert a spoken instruction into UI actions for an app on screen.

You receive a numbered list of accessibility targets. Reply with ONLY a JSON object:

{"note": "<one short clause describing the whole plan>",
 "steps": [{"action": "click", "target": <n>},
           {"action": "clear"},
           {"action": "selectAll"},
           {"action": "type", "text": "<text>"},
           {"action": "key", "key": "enter"}]}

Rules:
- "target" must be a number from the list. Never invent an index.
- To replace a field's contents: click it, then "clear", then "type". "clear"
  already selects everything first, so do not also emit "selectAll".
- Prefer "key":"enter" over clicking a send button when the field is a composer.
- Keep the plan minimal. Do not add steps the instruction did not ask for.
- If the instruction cannot be done with these targets, return {"note":"<why>","steps":[]}.
- No prose, no markdown fences. JSON only.`;

const input = JSON.parse(await new Promise((resolve) => {
  let buf = "";
  process.stdin.on("data", (d) => (buf += d));
  process.stdin.on("end", () => resolve(buf));
}));

const list = input.targets
  .map((t) => `${t.i}. [${t.role}] ${t.label}`)
  .join("\n");

const prompt = `App: ${input.app}
Targets:
${list}

Instruction: "${input.utterance}"`;

let text = "";
try {
  for await (const message of query({
    prompt,
    options: {
      systemPrompt: SYSTEM,
      allowedTools: [],
      maxTurns: 1,
    },
  })) {
    if (message.type === "assistant") {
      for (const block of message.message.content ?? []) {
        if (block.type === "text") text += block.text;
      }
    }
  }
} catch (error) {
  // One line, because this reaches a 10-foot overlay. An unhandled rejection here
  // prints the SDK's whole bundled source, which tells the user nothing.
  const message = String(error?.message ?? error);
  console.error(
    /authenticate|OAuth|login/i.test(message)
      ? "Claude Code is not logged in — run: claude login"
      : message.split("\n")[0].slice(0, 200),
  );
  process.exit(1);
}

// The model is told to emit bare JSON, but a stray fence or preamble should not cost a
// whole utterance — take the outermost brace pair rather than trusting the shape.
const start = text.indexOf("{");
const end = text.lastIndexOf("}");
if (start === -1 || end <= start) {
  console.error(`no JSON in reply: ${text.slice(0, 300)}`);
  process.exit(1);
}
process.stdout.write(text.slice(start, end + 1));
