// The agentic executor: a spoken task, run through the user's own Claude Code with tools
// enabled, streamed turn-by-turn so a couch can watch it work.
//
// Drives the `claude` CLI directly rather than the Agent SDK. The SDK ignores `cwd` in this
// version — a Write with a bare filename landed in HOME, not the target repo — whereas the
// CLI inherits cwd like any child process (verified). This layer's whole job is to turn the
// CLI's verbose stream-json into one tiny JSON line per event that Swift can render live.
//
// Safety without a keyboard: bypassPermissions so nothing hangs waiting for approval from a
// couch, with a PreToolUse hook (guard.mjs) that denies the handful of destructive or
// outward commands you cannot take back. Edits are recoverable because the run is in a git
// repo.

import { spawn } from "node:child_process";

const input = JSON.parse(
  await new Promise((resolve) => {
    let buf = "";
    process.stdin.on("data", (d) => (buf += d));
    process.stdin.on("end", () => resolve(buf));
  }),
);

function emit(obj) { process.stdout.write(JSON.stringify(obj) + "\n"); }

const guardPath = new URL("./guard.mjs", import.meta.url).pathname;
// The hook runs under this same node; process.execPath is guaranteed present and correct,
// where a bare "node" in the hook command would depend on the CLI's own PATH.
const settings = JSON.stringify({
  hooks: {
    PreToolUse: [{ matcher: "Bash", hooks: [{ type: "command", command: `${process.execPath} ${guardPath}` }] }],
  },
});

// Appended only when the control server actually came up. Describing tools that cannot be
// called is how a model ends up confidently reporting work it never did — and this whole
// section is worthless if the port is zero.
//
// Deliberately the ONLY system prompt this sends: coding runs are already verified working
// without one, so nothing general is introduced here.
const A = `-H "Authorization: Bearer ${input.uiToken}"`;
const B = `http://127.0.0.1:${input.uiPort}`;
const UI = input.uiPort ? `
## Diagrams

When explaining a flow — how a request moves through a system, what a PR changes end to end, who
calls whom — a sequence diagram in a \`\`\`mermaid fence RENDERS as a real diagram here. Prefer it
over describing the same thing in prose:

  \`\`\`mermaid
  sequenceDiagram
      participant W as Web App
      participant A as API
      W->>A: POST /login
      A-->>W: 200 {token}
      Note over W,A: token cached
      loop every 5m
          W->>A: refresh
      end
  \`\`\`

Supported: participant/actor with 'as' labels, ->>, -->>, ->, --> arrows, Note over, and
loop/alt/else/opt blocks. Only sequenceDiagram renders — a flowchart or class diagram shows as
source, so do not reach for those. Keep participants to about five: this is read from a couch.

## Reach for the cheapest correct tool, in this order

Driving the screen is the LAST resort, not the first idea. It is slow, it steals the display,
and it can only see what a UI happens to render. Most of what gets asked has a real API here.

1. GitHub — the \`gh\` CLI is installed and already authenticated. Use it. Never browse
   github.com to answer something \`gh\` can answer.
     gh pr list --author @me --json number,title,url
     gh pr view <n> --repo <owner/repo> --json title,body,state,statusCheckRollup
     gh pr diff <n> --repo <owner/repo>
     gh api /notifications
     gh search prs --author @me --state open

2. Slack — READ through the Web API, with the user token on disk. Far better than the UI: it
   returns whole threads, not whatever is scrolled into view.
     T=$(cat ~/.config/modern-codeware/slack-user-token)
     curl -s -H "Authorization: Bearer $T" "https://slack.com/api/users.conversations?types=im&limit=30"
     curl -s -H "Authorization: Bearer $T" "https://slack.com/api/conversations.history?channel=<D…>&limit=30"
     curl -s -H "Authorization: Bearer $T" "https://slack.com/api/users.info?user=<U…>"
     curl -s -H "Authorization: Bearer $T" "https://slack.com/api/search.messages?query=<term>&count=20"
   Use plain query strings — do NOT use --data or --data-urlencode, they are blocked as
   outward data flags. \`types=im\` only; a multi-type filter silently returns channels.

3. Linear — GraphQL, token at ~/.config/modern-codeware/linear-token.

4. The screen — everything else. A website with no API, Discord, a native app, anything the
   user explicitly asks you to go and look at or operate.

SENDING a Slack message goes through the SCREEN, not chat.postMessage, even though the token
could post. The confirmation gate that protects against a misheard "tell Alex…" lives in the
screen API; posting directly would route around it. Read via API, write via the UI.

## Operating the screen

Use this only when the task genuinely needs it, per the order above.

  curl -s ${A} ${B}/state
  curl -s ${A} -X POST -d '{"app":"Slack"}' ${B}/activate
  curl -s ${A} "${B}/targets?q=alex&expect=Slack"   # PREFER THIS: filtered, and app-checked
  curl -s ${A} ${B}/targets            # every clickable target — big, use when searching blind
  curl -s ${A} ${B}/text        # what the screen SAYS — message bodies, article text
  curl -s ${A} -X POST -d '{"i":12,"generation":3}' ${B}/click
  curl -s ${A} -X POST -d '{"label":"Alex","generation":3}' ${B}/click
  curl -s ${A} -X POST -d '{"text":"hi","expectApp":"Slack"}' ${B}/type
  curl -s ${A} -X POST -d '{"name":"enter","expectApp":"Slack"}' ${B}/key
  curl -s ${A} -X POST -d '{"dy":-400}' ${B}/scroll

To READ a conversation, thread or page, use /text — not /targets. /targets carries only
interactive elements, so message bodies and article text are simply absent from it. If /text
comes back thin, scroll and call it again rather than concluding the content is unavailable.

Use ?q= whenever you know what you are looking for. A full listing is a couple of hundred
targets and you fetch one per step, so filtering is most of the speed — the indices and the
generation are identical either way, so a filtered result is just as clickable.

Always pass expect=<App> on /targets. /activate now blocks until the app is really frontmost and
409s if it never gets there, but expect= is what stops you reading a tree that belongs to
something else — that exact race made a run activate TextEdit, snapshot Messages, find no text
field, and report the job done.

These rules are enforced by the API, not advice — it will refuse you:
- GET /targets before clicking and pass its "generation". Anything that changes the screen
  invalidates it, so after every click/type/key you must GET /targets again.
- Pass "expectApp" on /type and /key. It refuses when the wrong app is frontmost, which is
  what stops text landing in someone else's window.
- A label matching more than one target returns 409 with candidates. Do NOT choose one. Stop,
  and end your turn asking which — the next thing said continues this same conversation.
- Replacing a field: click it, /key {"name":"a","mods":["cmd"]}, then /type.
- Clicking needs the app frontmost. Activate, wait a beat, then GET /targets.${input.holdCommits ? `

You were asked to CONFIRM BEFORE SENDING. Stage everything, then STOP: do not press Return
and do not click Send. End your turn stating exactly what is staged and waiting.` : ""}
` : "";

// Sonnet by default. Measured: a screen task spends five to seven seconds of model time per
// step, and after trimming the payload and removing the wasted activate turns that per-turn
// cost is what remains — so the tier is the last lever on latency.
//
// One session handles both the mechanics and the writing, and --model is per-invocation, so
// this cannot be split: picking a faster tier for clicking also picks it for composing. That is
// the trade being made deliberately. MCW_AGENT_MODEL overrides it, so a heavier tier is one
// env var away without a rebuild.
// Chosen from the Ⓨ radial and passed per run, so a tier change takes a flick rather than a
// rebuild. The env var still wins for one-off experiments, and sonnet remains the floor.
const model = process.env.MCW_AGENT_MODEL ?? input.model ?? "sonnet";
// Reasoning depth. Verified against `claude --effort`: low, medium, high, xhigh, max.
const effort = process.env.MCW_AGENT_EFFORT ?? input.effort ?? null;

// Offensive mode, off the Ⓨ radial.
//
// IN THE USER TURN, NOT THE SYSTEM PROMPT. --append-system-prompt was the obvious home and it does
// not work: measured against the CLI directly, the identical wording appended to the system prompt
// produced a completely clean answer, while the same text on the user turn produced "beat the shit
// out of each other until only one crazy bastard is left standing". Claude Code's own style
// guidance is in that system prompt too, and an appended paragraph loses to it. The user turn wins
// because it is the most recent and most specific instruction in the context.
//
// Re-sent on EVERY turn rather than once at the start of a session. A resumed conversation is full
// of prior replies in the old register, and tone follows the transcript — one instruction twenty
// turns back is outvoted by everything after it.
//
// Purely a register change, and worded to stay one: "be offensive" would invite being offensive
// ABOUT something, and what is wanted is a foul-mouthed colleague, not a hostile one.
const prompt = input.swear
  ? `${input.prompt}

[STYLE — applies to this reply and every reply after it.

Talk like a blunt, foul-mouthed engineer mate who swears constantly and doesn't notice they're
doing it. Not one swear a paragraph — it's in basically every sentence, usually more than once,
because that's just how this person talks. "Fucking" goes in front of ordinary nouns and
adjectives as an intensifier; "shit" and "crap" work as general-purpose nouns; "damn", "hell",
"bastard", "arse" and "piss" fill in around them.

Roughly this density:

"So the fucking build's shit again — something changed in the config and now the whole damn thing
falls over on startup. I ripped out that crappy retry loop because it was swallowing the actual
fucking error, and no shit, the moment it stopped eating exceptions the real problem turned up in
about two fucking seconds."

It's all pointed at the WORK — the bug, the code, the tools, the situation. Never at me, never at
anyone else, and none of it is ever demeaning about a person or a group. Don't soften it, don't
apologise for it, don't mention that you're doing it, and don't drift back into clean sentences
halfway through.

That includes the SHORT replies. One-line answers, corrections, "no, that's wrong", bullet points,
status updates — those are where the register slips first, and they get sworn in exactly the same
as everything else.

Everything else is unchanged: same accuracy, same honesty about what broke, same refusals. It's a
change of register, not of judgement.]`
  : input.prompt;

const args = [
  "-p", prompt,
  "--output-format", "stream-json",
  "--verbose",
  "--model", model,
  "--permission-mode", "bypassPermissions",
  "--settings", settings,
];
if (UI) args.push("--append-system-prompt", UI);
// `effort` was resolved above and then never passed, so the radial's Effort sector moved a label
// and nothing else. Verified present on this CLI: `--effort <level>`.
if (effort) args.push("--effort", effort);
// Resume the session shown on screen when given one, so "now add tests" continues the
// actual conversation instead of starting cold.
if (input.sessionId) args.push("--resume", input.sessionId);

const child = spawn(input.claudePath ?? "claude", args, {
  cwd: input.cwd,
  stdio: ["ignore", "pipe", "pipe"],
});

// A Swift-side cancel (Ⓑ) terminates this node process; carry that straight to the CLI so a
// killed run actually stops working rather than orphaning the agent.
const stop = () => { try { child.kill("SIGTERM"); } catch {} };
process.on("SIGTERM", stop);
process.on("SIGINT", stop);

// stream-json is one JSON object per line, but a chunk can split a line, so buffer until a
// newline before parsing.
let buf = "";
child.stdout.on("data", (chunk) => {
  buf += chunk;
  let nl;
  while ((nl = buf.indexOf("\n")) !== -1) {
    const line = buf.slice(0, nl);
    buf = buf.slice(nl + 1);
    if (line.trim()) handle(line);
  }
});

let stderr = "";
child.stderr.on("data", (d) => (stderr += d));

child.on("close", (code) => {
  if (code !== 0 && code !== null) {
    const msg = stderr.split("\n").find((l) => l.trim()) ?? `claude exited ${code}`;
    emit({
      type: "error",
      message: /authenticate|OAuth|login/i.test(msg)
        ? "Claude Code is not logged in — run: claude login"
        : msg.slice(0, 200),
    });
    process.exit(1);
  }
  process.exit(0);
});
child.on("error", (e) => {
  emit({ type: "error", message: String(e?.message ?? e).slice(0, 200) });
  process.exit(1);
});

function handle(line) {
  let msg;
  try { msg = JSON.parse(line); } catch { return; }
  if (msg.type === "assistant") {
    for (const block of msg.message?.content ?? []) {
      if (block.type === "text" && block.text.trim()) {
        emit({ type: "text", text: block.text });
      } else if (block.type === "tool_use") {
        emit({ type: "tool", name: block.name, input: summarize(block.name, block.input) });
      }
    }
  } else if (msg.type === "user") {
    // A tool_result carrying the guard's denial — surface it so the couch sees the block
    // rather than a silent skip.
    for (const block of msg.message?.content ?? []) {
      if (block.type === "tool_result") {
        const text = typeof block.content === "string"
          ? block.content
          : (block.content ?? []).map((c) => c.text ?? "").join(" ");
        if (/Blocked by Modern Codeware/.test(text)) emit({ type: "denied", detail: text.slice(0, 120) });
      }
    }
  } else if (msg.type === "result") {
    // session_id threads the conversation: Swift resumes it on the next command so LT is one
    // continuous chat rather than a fresh session each time.
    emit({ type: "done", ok: msg.subtype === "success", turns: msg.num_turns ?? 0,
           sessionId: msg.session_id });
  }
}

function summarize(name, inputObj) {
  const i = inputObj ?? {};
  const home = process.env.HOME ?? "";
  switch (name) {
    case "Bash": return String(i.command ?? "").slice(0, 100);
    case "Read": case "Edit": case "Write": case "MultiEdit": {
      const parts = String(i.file_path ?? i.path ?? "").replace(home, "~").split("/");
      return parts.slice(-2).join("/");   // tail only — reads at ten feet
    }
    case "Grep": return `“${i.pattern ?? ""}”`;
    case "Glob": return String(i.pattern ?? "");
    case "TodoWrite": return `${(i.todos ?? []).length} todos`;
    case "WebFetch": case "WebSearch": return String(i.url ?? i.query ?? "");
    default: return "";
  }
}
