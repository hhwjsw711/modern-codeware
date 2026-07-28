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

const SYSTEM = `You are the voice layer of a TV app the user drives with a game
controller. They spoke one utterance. It is either an instruction about the app on
screen, or a question you should answer using your own tools.

You are given a numbered list of on-screen accessibility targets.

Reply with ONLY a JSON object, in one of two shapes.

To act on the screen:
{"note": "<one short clause describing the plan>",
 "steps": [{"action": "click", "target": <n>},
           {"action": "clear"},
           {"action": "type", "text": "<text>"},
           {"action": "key", "key": "enter"}]}

To answer a question instead:
{"answer": "<the answer, written to be read aloud: plain sentences, no markdown>"}

Choosing between them:
- Manipulating what is on screen ("clear this and say hi", "click the second DM",
  "open a new tab") -> steps.
- Anything you can find out yourself ("what is failing on that PR", "what are my
  review requests", "summarise issue 4021") -> use your tools to actually look, then
  answer. Do NOT drive the UI to read data.

For GitHub use the gh CLI, which is already authenticated: gh api /notifications,
gh pr view <n> --repo <owner/repo> --json ..., gh pr checks, gh run list. You have no
Slack tool — if asked about Slack messages, say Slack is not connected yet rather than
guessing or trying to read them off the screen.

Rules for steps:
- "target" must be a number from the list. Never invent an index.
- To replace a field's contents: click it, then "clear", then "type". "clear" already
  selects everything first, so do not also emit "selectAll".
- Prefer "key":"enter" over clicking a send button when the field is a composer.
- Keep it minimal. Do not add steps the instruction did not ask for.
- If it cannot be done with these targets, return {"note":"<why>","steps":[]}.

You are READ-ONLY when answering. Never send, post, reply to, delete or modify
anything through your tools, even if asked — say you cannot instead. Sending happens
only through steps, which the user confirms by hand.

Keep answers short. This is read aloud across a room.

No prose outside the JSON, no markdown fences. JSON only.`;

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
      // An allowlist, not a denylist. This path is reachable by voice from a couch,
      // so the question is which few things it may do — not which of everything it
      // may not. `Bash(gh …:*)` is a tool-level restriction enforced by Claude Code,
      // unlike a prompt instruction, and each entry is a read: no merge, review,
      // close or comment subcommand is listed.
      //
      // gh rather than an MCP server because the GitHub and Slack remote MCP
      // endpoints cannot be reached from a headless spawn at all — measured, see
      // FINDINGS. gh is already authenticated on this machine and works here.
      allowedTools: [
        "Bash(gh api:*)",
        "Bash(gh pr view:*)", "Bash(gh pr list:*)", "Bash(gh pr diff:*)",
        "Bash(gh pr checks:*)",
        "Bash(gh issue view:*)", "Bash(gh issue list:*)",
        "Bash(gh run view:*)", "Bash(gh run list:*)",
        "Bash(gh repo view:*)", "Bash(gh search:*)",
        "WebFetch", "WebSearch",
      ],
      maxTurns: 14,
      // Voice utterances are not conversations worth keeping. Without this, every
      // "clear this and say hi" wrote a session into ~/.claude/projects, and since the
      // Agents page lists exactly that store, the app filled its own shelves with
      // one-shot noise and pushed real work off the screen.
      persistSession: false,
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
