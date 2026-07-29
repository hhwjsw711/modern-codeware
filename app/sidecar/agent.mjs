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

const args = [
  "-p", input.prompt,
  "--output-format", "stream-json",
  "--verbose",
  "--permission-mode", "bypassPermissions",
  "--settings", settings,
];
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
