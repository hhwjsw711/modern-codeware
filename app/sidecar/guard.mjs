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
  // Outward POST/PUT/DELETE, i.e. sending data off the machine.
  //
  // The previous form was `\b(-X\s*…|--data|-d\b)` and matched NOTHING — `\b` before a `-`
  // requires a word character immediately before it, and after a space there is none, so
  // every alternative was unreachable. Verified against three real outward POSTs: zero
  // matches. Flags are preceded by whitespace, so that is what this anchors on.
  /\b(?:curl|wget)\b[^|]*\s(?:-X\s*(?:POST|PUT|DELETE)|--data(?:-\w+)?|-d)(?:[\s=]|$)/i,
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

// Our own control API is a POST to loopback, which the outward-curl rule would otherwise
// deny. That rule exists to stop data leaving the machine, and 127.0.0.1 is not leaving.
// Narrow on purpose: the loopback host is required, and it is still denied if the command
// writes or uploads a file, so this cannot be turned into a general curl escape hatch.
const isLoopbackControl = /\bcurl\b/.test(cmd)
  && /\b127\.0\.0\.1:\d+\b/.test(cmd)
  && !/(-o|--output|-T|--upload-file|--data-binary\s*@)/.test(cmd);

const blocked = !isLoopbackControl && FORBIDDEN.some((re) => re.test(cmd));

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
