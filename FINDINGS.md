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

## Speech-to-text

Four engines tried. All measurements on this machine against real captured
utterances in `~/modern-codeware/samples/` (gitignored — it is voice audio).

### What shipped: fal `nvidia/nemotron-asr-multilingual/asr`

| `acceleration` | latency | output on a 14.7s clip |
|---|---|---|
| `none` | 2422ms | "Hello, what is going on? Talking I'm just talking and stuff about GitHub" |
| `regular` | **1333ms** | "Hello, what is going on talking just talking and stuff about GitHub GitHub" |
| `full` | 1322ms | "Hello, I'm just speaking and I'm waiting for it to say something…" |

**Latency is network + queue, not audio length.** A 14.7s clip and a 9.6s clip both
measured ~1.3s. So there is no point shortening utterances to go faster, and `full`
buys nothing over `regular`.

No live partials from the sync endpoint. The model supports streaming; fal's Swift
client does not yet ("Streaming is not supported in Swift yet"), so partials would
mean driving the websocket directly.

Upload at 16kHz mono 16-bit: a 14.7s clip goes 1.4MB → 474KB, and the model
resamples to that anyway.

### Microphone levels — what a voice actually measures here

Measured over 1024-frame windows (the real tap buffer) on four captured utterances:

| Clip | Duration | Peak | Speech median |
|---|---|---|---|
| 204436 | 0.20s | -55.7 dBFS | — (stray press, no speech) |
| 204503 | 1.90s | -25.8 dBFS | -51 dBFS |
| 204509 | 4.70s | **-3.7 dBFS** | -40 dBFS |
| 204525 | 0.90s | -19.6 dBFS | -43 dBFS |

Two numbers matter for any level meter built on this:

- **Speech sits at -40 to -51 dBFS median**, far lower than intuition suggests. A
  meter mapping `(db + 50) / 50` sends that to 0.20 *down to 0.00* — which is how
  the audiogram came to sit at its 3pt minimum and read as broken rather than
  merely insensitive.
- **Peak varies 22 dB between takes** (-25.8 to -3.7) purely with how far away you
  are sitting. No fixed window absorbs that, so the display normalises against a
  decaying peak, floored so silence is never amplified into visible noise.

The fix moved the median bar from 3–10pt to 19–21pt of a 23pt range on the same
clips, while the 0.2s stray press stays flat.

**Worth generalising:** a display fed by a physical measurement needs the range of
that measurement checked, not assumed. The window here was picked from a guess about
what dBFS speech "should" be and was wrong by ~15 dB.

### Wispr Flow — abandoned

A public API **does** exist (`platform-api.wisprflow.ai`) but is unusable here:
approval-gated per organisation, contract-only pricing, and **interim results only
every ~30 seconds** — built for batch transcription, not live dictation. **No tier
includes API access, including Enterprise.** (A blog post claiming the $12 Pro tier
unlocks it is contradicted by the official pricing page.)

The undocumented URL scheme works, confirmed in the shipping binary (v1.6.182) and
corroborated by an MIT-licensed Raycast extension:
`wispr-flow://start-hands-free`, `stop-hands-free`, `switch-mic`, `open`.

Insertion is **clipboard + simulated paste into the focused field**, not AX insertion
— which is why reading the text back needed a hidden `NSTextField`. That subsystem is
what native transcription deleted rather than solved.

ToS has no blanket ban on automating the client; the restrictive clause is scoped to
access/search/account-creation. Each user needs their own paid seat.

### Apple Speech (macOS 26) — cannot be taught vocabulary

Both modules present and installed. `SpeechTranscriber` has **9 installed English
locales**; `DictationTranscriber` has **1** — a straight tell that they are different
assets, and that dictation is the legacy-class model.

Third-party measurement on LibriSpeech test-clean: `SpeechAnalyzer` **2.12%** vs
Whisper Small 3.74%, legacy `SFSpeechRecognizer` 9.02%. Treat with suspicion — the
author sells an app on this API, Whisper ran quantized, and nothing above Small was
tested. Other benchmarks disagree sharply (Argmax measured 14.0% on earnings22).
The divergence tracks audio type: Apple looks strongest on clean read speech.

**The disqualifying finding:** `AnalysisContext.contextualStrings` is a **silent
no-op on `SpeechTranscriber`.** Per an Apple engineer on the developer forums, only
`DictationTranscriber` honours it. It compiles, runs, and does nothing — the exact
failure mode worth fearing. `SFCustomLanguageModelData` likewise exists only on
`DictationTranscriber` (`SpeechTranscriber` has no `contentHints:` parameter).

So: 2.12% with zero biasing, or ~9% with full biasing. Given every source names
proper nouns and technical terms as Apple's weak spot, and this app is mostly
`media_metadata`, neither is acceptable.

### Parakeet TDT via FluidAudio — right idea, wrong shape

Excellent on paper: 2.1% WER, measured vocabulary biasing (99.3% precision / 85.2%
recall / F 91.7% on Earnings22), and no 30-second padding tax because FastConformer
uses relative position attention, so encoder cost is linear in utterance length.

**It returned empty strings.** `SlidingWindowAsrManager` needs
**left 2 + chunk 11 + right 2 = 15 seconds** of context before a window can process.
Holds were 1.6–9.7s. Diagnostics confirmed the shape of the failure precisely:

```
startStreaming ok
end: fed 155189 samples (9.70s)   ← audio was arriving
finish ok: ""                      ← succeeded, produced nothing
updates stream ended after 0 partials
```

It is built for long-form streaming. Only that manager supports vocabulary boosting,
so there was no way to keep biasing while switching to the batch manager.

Models are ~500MB, cached in `~/Library/Application Support/FluidAudio/Models`,
outside the app bundle.

### Traps worth remembering

- **`AVAudioEngine.installTap` reportedly never fires with Bluetooth input** — would
  need `AVCaptureSession` instead. Relevant since AirPods are the intended mic.
- **macOS powers down an idle microphone.** First samples can arrive 2–5s after a
  cold trigger press, with Bluetooth SCO adding more. Potentially larger than any
  decode cost. Unverified here; worth measuring.
- **Ad-hoc signing resets TCC on every rebuild.** `codesign --sign -` changes the
  code hash, so macOS revokes mic and Accessibility permission each build. Fix is a
  stable Apple Development cert.

## Claude desktop deep links

The app registers `claude://` and its routes are a real table in
`Contents/Resources/app.asar`, so they can be **read rather than guessed**:

| Route | Purpose |
|---|---|
| `claude://resume?session=<uuid>` | **Open an existing Claude Code session.** Imports the CLI session as a desktop one. |
| `claude://code/new` | New Code session |
| `claude://cowork/new?q=<prompt>` | New cowork session with a prompt |
| `claude://cowork/shared-artifact?uuid=` | Open a shared artifact |

`resume` is the one that matters here. Confirmed from the app's own log at
`~/Library/Logs/Claude/main.log`:

```
Resume deep link: importing CLI session ba0373a3-…
Stripped thinking blocks from …/ba0373a3-….jsonl (100 lines, 17 empty-after-strip dropped)
Imported CLI session ba0373a3-… as Desktop session local_ba0373a3-…
```

The session id is regex-validated before use, so a malformed id is rejected rather than
half-applied.

The scheme handler switches on `url.host`, and the hosts and routes are separate enums:

```js
Zd = { Hotkey:"hotkey", Login:"login", ClaudeAI:"claude.ai", Preview:"preview",
       Cowork:"cowork", Code:"code", DebugHandoff:"debug-handoff" }
Fr = { Code:"code", Design:"design", Resume:"resume", Cowork:"cowork",
       LocalSessions:"local_sessions" }
```

**Why `claude://claude.ai/code/<id>` hung the app.** It matches host `ClaudeAI`, which
splits the pathname and switches on the first segment. `code` is not a case in *that*
switch, so it falls to `default:`, which rewrites the URL onto the app origin and loads a
webapp route that does not exist — a blank window titled "Code". The host has to be
`resume`. Grepping for `claude://` strings returns hosts, routes and web paths jumbled
together and cannot distinguish them; the enums can. Read the dispatcher, not the strings.

**It resolves the transcript from the bare id.** No cwd, no encoded project directory, no
`local_` prefix — the app adds that itself. Re-running on an already-imported session is
idempotent.

**Foregrounding matters, and dictates how you open it.** The app's `open-url` handler
calls `preventDefault()` without `window.show()` or `app.focus()`, so if the app is
running but backgrounded it navigates *invisibly*
([issue #65610](https://github.com/anthropics/claude-code/issues/65610), closed as
not-planned). Going through `NSWorkspace.open` / `open(1)` avoids this because `open`
activates the app itself. Raw Apple Event or `LSOpenCFURLRef` delivery does not.

**Undocumented, so treat it as unstable.** The
[official deep-link article](https://support.claude.com/en/articles/14729294-open-claude-desktop-with-a-link)
lists only `claude.ai/new`, `claude.ai/chat/{id}`, `claude.ai/project/{id}`, `code/new`
and `cowork/new` — no resume route. Enterprise `disableDeepLinkRegistration` blocks it
outright, which is worth remembering on a managed org.

Rejected alternatives, each for a specific reason:

| Candidate | Why not |
|---|---|
| `claude://code/<id>` | Wants a *bridge* session id, not a CLI one, and is feature-gated |
| `claude --resume <id>` | Opens the terminal TUI, not the desktop UI |
| Opening the `.jsonl` | No document type registered for it |
| `claude-cli://open?…` | A different scheme — the CLI's own handler; also a terminal |

`main.log` is also the cheapest oracle for anything involving this app. Its Electron AX
tree returned full contents on one read and nothing on the next two, which is far too
flaky to conclude from — the log is deterministic.

## Slack — user token, measured

App `A0BLAK8F0EP`, created through `apps.manifest.create` because the web UI's
"Create an App" button silently did nothing. The API path is better anyway: it reports
*why* something is rejected, where the modal only greys out its Next button.

**`user_events` alongside Socket Mode is valid** — `apps.manifest.validate` returned
`ok: true, errors: []`. This was the one point the research could not confirm from docs,
and it is what makes push for your own DMs possible rather than polling.

**The manifest error was a self-contradiction, not a policy block.** `features.bot_user`
declared a bot user while granting zero bot scopes. A bot would have been useless here
regardless: the bot-scoped `message.im` only fires for DMs with the bot itself.

Verified with the user token (`xoxp-`):

| Call | Result |
|---|---|
| `auth.test` | ok — `user: noah`, `team: fal` |
| `users.conversations?types=im` | ok — `D…` ids |
| `conversations.history` | ok — read a 755-char message |
| `users.info` | ok — resolved a real name |

**Push for your own DMs works — measured, not inferred.** With the `xapp-` token:

```
apps.connections.open -> ok
socket: connected
socket: hello - approx connections: 1
EVENT #1: envelope=events_api event=message channel_type=im channel=D091J9ELR51 has_text=true
```

That event is a DM Noah sent himself, arriving over the socket. It is the thing no
official doc states: `message.im` subscribed as a **user** event delivers the authorizing
user's real conversations, not only DMs with the app's bot. The `hello` frame proves
nothing about this — only a real message does.

Two details for the client:

- **Every envelope must be acked** (`{"envelope_id": …}` back over the socket) or Slack
  redelivers it. A client that forgets appears to work and then duplicates messages.
- The event arrives as `type: "message"` with `channel_type: "im"`, not as a distinct
  `message.im` type. Match on the pair, not on the name.

**`types` is only trustworthy for a single `im`.** Measured: `types=im,mpim` returns
`C…` channel ids rather than the union, and so does the URL-encoded `types=im%2Cmpim`.
Even `types=mpim` alone came back with `C…` prefixes. Only `types=im` returns actual DM
conversations. So query one type at a time and treat group DMs as unverified — a filter
that silently returns the wrong *kind* of object is worse than one that errors, because
the call still says `ok: true`.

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

## The 900-target cap was hiding the visible UI, not excess UI (2026-07-30)

Chrome, Messages and Finder all walked to exactly 901 targets and truncated. The cap was by
COUNT and the walk is depth-first, so in an app with a large off-screen tree — Chrome's scrolled-out
DOM is thousands of nodes — the 900 slots filled with elements no display showed, before the walk
reached the toolbar and page controls actually on screen. Free mode was not seeing "too much"; it
was spending its budget on the wrong things and going blind to the right ones.

Culling to the visible desktop fixed both the blindness and the walk time. An element whose frame no
display contains is one the pointer cannot reach, so it earns no slot; and because a container clips
its children, an off-screen container's whole subtree is pruned rather than walked leaf-by-leaf —
which is where the time went. Measured, culled vs capped: Chrome 155 vs 901 (walk 238ms), Messages
64 vs 901, Finder 455 vs 901, none capping. Slack, which never capped, held at 227 (was ~230) with
its walk halved to ~93ms as off-screen channel rows dropped out. Every returned target verified
inside the desktop union — zero off-screen leaks — and menu-bar items at y=15 survive.

Focus is added after the cull and unconditionally, so a field scrolled a hair off the top edge is
still targetable; frameless containers still descend, since their children carry the frames.
