# Findings

Empirical results only. Everything here was measured on Noah's machine
(macOS 26.5, Apple Silicon, Swift 6.2.3) on 2026-07-27, not inferred from docs.

Tools that produced these live in [probes/](probes/).

---

## Controller — `probes/padprobe.swift`

Xbox Wireless Controller (Series X|S), tested wired over USB-C and over Bluetooth.
Both work identically.

| Property | Value |
|---|---|
| Profiles | `GCExtendedGamepad`, `GCXboxGamepad` |
| Buttons | 26 (incl. `Button Share`, `Button Home`, `Button Options`) |
| Analog triggers | yes, both |
| Haptic localities | `All, Default, Handles, Left Handle, Right Handle, Left Trigger, Right Trigger, Triggers` |
| Motion / gyro | none |
| Light | none |
| Battery | **not reported** — `0% state=-1` (`.unknown`) even on battery power |

**Background input works.** With `GCController.shouldMonitorBackgroundEvents = true`,
input continues to arrive with `appActive=NO` while another app is frontmost.
Verified over Bluetooth across ~9,800 poll cycles (~8 min) with no dropout.
This is what makes free mode possible.

**Per-handle and per-trigger haptics** are independently addressable, which enables
directional buzz (left = Slack, right = agent) and tactile PTT confirmation on the
triggers.

**Battery is a settled negative.** `GCDeviceBattery` doesn't work for Xbox pads on
macOS. Don't engineer around it — keep a cable at the couch; optionally track
session hours and nag after ~20.

### 8BitDo Ultimate Adapter 2 — rejected

Presents as an Xbox 360 controller (`vid=1118 pid=654` = `0x045E`/`0x028E`), claimed
by Apple's `com.apple.gamecontroller.driver.XboxGamepad` with `UsbExclusiveOwner`.

**It swallows input entirely.** Zero input events at *both* the `GameController` and
raw IOKit HID layers, while haptic output still worked (motors fired). Permission was
not the issue — `IOHIDManagerOpen` returned `SUCCESS`. Almost certainly an
init/handshake mismatch between its 360 emulation and Apple's driver.

It also hides capability even in principle: 25 buttons instead of 26 (no Share), no
trigger haptics, `vendorName` masked to generic `"Controller"`, no battery object.

**Verdict: drop it.** `GCExtendedGamepad` already normalizes across Xbox/DualSense/
Switch Pro in software, so it was never needed for that.

### Host-switching caveat

Xbox controllers remember exactly **one** Bluetooth host. If the pad is shared with
a console or PC, switching back to the Mac requires the pair-button sequence every
time. Either dedicate a pad to the TV or accept the friction.

---

## Accessibility trees — `probes/axprobe.swift`

Measures what fraction of actionable elements carry a label you could say aloud.

| App | Labeled | Nodes | Walk time |
|---|---|---|---|
| Slack | **92%** | 1,285 | 0.26s |
| Google Chrome | **92%** | 2,573 | 0.41s |
| Claude desktop | **90%** | 1,301 | 0.18s |
| Ghostty | 79% | 301 | 0.10s |

All far above the 70% "rich tree" threshold. **Prediction that Slack would be patchy
(40–70%) because Electron trees are full of unnamed `AXGroup`s was wrong.**

Consequences:

- **OCR is a backstop, not load-bearing.** Only needed for genuinely non-textual
  content — charts, images, canvas.
- **No caching layer.** Sub-half-second walks mean the targeting index can be rebuilt
  per utterance. Skip cache-plus-invalidation entirely.

The Claude desktop app additionally exposes session names *and* live status
(`Idle`, `#12543 · Draft`) as AX labels. Interesting, but **not used** — see
DECISIONS.md on why AX was rejected as a data source for our own content.

---

## Wispr Flow

Verified against the installed app (v1.6.182) plus official docs.

**A public API exists** (`platform-api.wisprflow.ai`) but is unusable here:

- Access is approval-gated per organization via enterprise@wisprflow.ai — no
  self-serve, contract-only pricing
- **No tier includes API access — not even Enterprise.** Enterprise buys SSO/SAML,
  SCIM, SOC 2, HIPAA, admin console. (A blog post claiming the $12 Pro tier unlocks
  API access is contradicted by the official pricing page — ignore it.)
- Interim results arrive **roughly every 30 seconds**; the real transcript only
  after commit. Built for batch transcription, not live dictation.

**The URL scheme is what works** — undocumented but present in the shipping binary
and corroborated by an MIT-licensed Raycast extension:

| Route | Effect |
|---|---|
| `wispr-flow://start-hands-free` | start dictation |
| `wispr-flow://stop-hands-free` | stop and insert |
| `wispr-flow://switch-mic` | switch input device |
| `wispr-flow://open` | focus the hub |

**Confirmed working** via `open -b com.electron.wispr-flow "wispr-flow://start-hands-free"`.

Insertion is **clipboard + simulated paste into the focused field** (not AX
insertion). Blocked in secure/password fields by design.

**No SQLite polling needed.** Flow's documented gaps — no completion signal, and a
history DB that may be empty under enterprise retention policies — only bite if you
observe Flow from outside. Since it pastes into *our own* text field, that field's
change event *is* the completion signal.

**ToS:** no blanket ban on automating the client. The restrictive clause is scoped to
access/search/account-creation (scraping, bulk accounts). Ambiguous rather than
prohibitive; fine for personal use. Each user needs their own paid seat.

**Couch dictation quality: verified good** at real distance with AirPods.

---

## Claude Agent SDK — `probes/sdk-probe`

`@anthropic-ai/claude-agent-sdk`, Node 22, no `ANTHROPIC_API_KEY`, no
`CLAUDE_CODE_OAUTH_TOKEN`.

**Session APIs are first-class** — `listSessions`, `getSessionInfo`,
`getSessionMessages`, `getSubagentMessages`, `forkSession`, `renameSession`,
`tagSession`, `deleteSession`. No filename parsing needed.

`listSessions()` **works with no auth at all** and returns `SDKSessionInfo`
(`sessionId`, `summary`, `lastModified`) — `summary` gives human titles like
"TV coding with Xbox controller". That's the Console screen's data model directly.

**Sessions are shared; credentials are not.**

- The desktop app's own live session appeared in `listSessions()` output → the
  desktop app writes to the same `~/.claude/projects/<project>/<id>.jsonl` store.
  Earlier research claiming each surface keeps separate session history was **wrong**
  (that doc line is about each surface's own *list UI*, not storage).
- But the installed CLI reported `Not logged in · Please run /login` while the
  desktop app was working fine → **separate credential stores**.

`system/init` confirms the SDK inherits full local config — tools, MCP servers, slash
commands, `model: claude-opus-4-8`, `permissionMode: default`.

`pathToClaudeCodeExecutable` exists as an option, so the SDK can be pointed at the
user's own binary if the bundled one ever diverges.

### Open

`canUseTool` shape not yet captured — blocked on `claude login`. Re-run
`probes/sdk-probe/probe.mjs` after logging in. The probe denies every tool by
design, so nothing executes.

**Product implication:** users who live in the desktop app will commonly have a
logged-out CLI, exactly as happened here. First-run detection needs to be prominent
with a specific message, or it looks like the app is broken.
