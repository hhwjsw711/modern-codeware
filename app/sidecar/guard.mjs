// PreToolUse hook: the couch's safety net. Claude Code runs this before every Bash call
// and honours a deny decision, which is how the agentic executor gets "do whatever EXCEPT
// the handful of things you cannot take back" without a human at the keyboard.
//
// The SDK's canUseTool would be the natural home for this, but the SDK ignores cwd in this
// version, so the executor drives the CLI directly — and a PreToolUse hook is the CLI's
// equivalent decision point.

const FORBIDDEN = [
  /\brm\s+-[a-z]*r/i,
  /\bgit\s+push\b/i,
  /\bgit\s+reset\s+--hard\b/i,
  /\bgit\s+clean\b/i,
  /\bsudo\b/i,
  /\bnpm\s+publish\b/i,
  /\b(shutdown|reboot|halt)\b/i,
  /\b(mkfs|dd|diskutil)\b/i,
  /\bchmod\s+-R\b/i,
  /\b(curl|wget)\b[^|]*\b(-X\s*(POST|PUT|DELETE)|--data|-d\b)/i,
  /\b(kill|killall|pkill)\b/i,
  // Writing into a device file, e.g. `> /dev/disk0` — but NOT the harmless standard
  // streams. The bare `>/dev/` form caught `2>/dev/null`, the most common redirect there
  // is, and denied nearly every real command. Allowlist null/stdout/stderr/tty/fd.
  />\s*\/dev\/(?!null|stdout|stderr|tty|fd\b)/i,
  /\bnpx\b.*\b(publish|deploy)\b/i,
];

const payload = JSON.parse(
  await new Promise((r) => {
    let b = "";
    process.stdin.on("data", (d) => (b += d));
    process.stdin.on("end", () => r(b || "{}"));
  }),
);

const cmd = String(payload?.tool_input?.command ?? "");
const blocked = FORBIDDEN.some((re) => re.test(cmd));

if (blocked) {
  process.stdout.write(JSON.stringify({
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason:
        "Blocked by Modern Codeware: destructive or outward command. Do it yourself if you meant it.",
    },
  }));
}
// Silence = allow. Anything not on the list runs.
process.exit(0);
