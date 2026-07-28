# Decisions

What was decided, why, and — importantly — what was reversed. The reversals carry
most of the information; each one marks a place where an assumption was wrong.

---

## D1. Supervision console, not a Mac remote control

**Decided.** A generic gamepad→cursor layer for the whole Mac is worse than standing
up and grabbing a keyboard. Every project that tries it fails there. The product is
scoped to supervising agents, where the interaction is already choice-shaped.

## D2. Host Claude Code sessions; don't screen-read the desktop app

**Decided — after a reversal.**

For a while the plan was to drive the Claude desktop app via AX and read its rendered
text. The AX probe showed 90% targetability, which made it look attractive.

**That was wrong, and Noah called it.** The probe proved AX is *capable* of reading
the text; that doesn't make it *suitable*. Reading rendered strings out of another
app's accessibility tree to reconstruct your own data model is screen-scraping: it
breaks on their UI updates, flattens structure, makes role attribution a guess, is
subject to list virtualization, and puts you permanently downstream of someone else's
layout decisions.

Two supporting errors:

- **Markdown rendering was overpriced.** Treated as a quarter of work; it's a
  library — swift-markdown or MarkdownUI, plus Splash or Highlightr. Days.
- **The auth objection was overstated.** There's a real difference between embedding
  claude.ai OAuth in a distributed product (restricted) and invoking the user's own
  installed, already-logged-in `claude` (the user running their own tool, like
  shelling out to `gh`).

**Resulting split, which is also conceptually cleaner:**

| Domain | Mechanism |
|---|---|
| Our content — chats, sessions, tool calls | Agent SDK, structured events, our renderer |
| Other apps — Slack, Chrome, Meet, windows | AX |

One data path for what we own, one for what we don't. No mixing.

What it costs: no artifact rendering, and sessions started in the desktop app's UI
won't appear in its list from our side (though the *store* is shared — see FINDINGS).

## D3. Claude only

**Decided.** Codex has no documented structured output mode and no approval callback
surface. Supporting it would mean a second, worse integration path. Dropped rather
than degraded — consistent with D9.

## D4. Bring-your-own-subscription; no credentials in the app

**Decided.** The user has already run `claude login`; Claude Code holds those
credentials. Our app never sees, stores, or requests one. No "Connect your Claude
account" screen, because there's nothing to connect.

**The app detects and instructs, never authenticates.** On first run, check that
`claude` is present and logged in; if not, tell the user to run `claude login`
themselves. That's the line between "uses your local install" and "offers claude.ai
login," and the latter is what Anthropic restricts.

This extends to everything: Flow seat, Slack workspace, `gh`. Zero marginal cost per
user, no keys anywhere.

## D5. Direct connections for notifications, not the agent

**Decided — after a reversal.**

Originally: route Slack through the agent's MCP connector for v1, to avoid OAuth
friction. **Wrong, for a reason stronger than friction:** an agent turn is something
you *initiate*; a notification is something that *arrives*. Request/response cannot
produce push. No amount of MCP fixes that.

| Source | Mechanism |
|---|---|
| Slack DMs | Socket Mode — no public URL needed |
| GitHub | poll `GET /notifications`, respect `X-Poll-Interval` |
| Agent events | SDK event stream |

PR *lists* also come from `gh` directly rather than an agent turn — already
authenticated, returns JSON, instant. Use the agent for "explain this PR," not for
fetching rows.

## D6. Approvals via `canUseTool`

**Decided.** Hosting the session means the SDK's permission callback is a real
blocking gate, not a button click in someone else's UI. Reframed from the original
plan: the job is **unblocking**, not diff review. "Claude wants to run `npm test` —
Ⓐ to allow," one line, spoken. Use matchers to auto-allow reads and only escalate
writes and Bash.

## D7. Wispr Flow via URL scheme, no API

**Decided.** The Flow API exists but is approval-gated *and* emits interim results
only every ~30s — unusable for live dictation regardless of access. No tier,
including Enterprise, includes API access.

`wispr-flow://start-hands-free` / `stop-hands-free` is the trigger. Undocumented but
present in the shipping binary and used by a public Raycast extension.

Because Flow pastes into *our own* focused field, we get interception for free and
never need to poll its SQLite history — which sidesteps both of its documented gaps.

## D8. Two triggers: the button is the routing decision

**Decided.**

- **LT = command** → app focuses a hidden buffer, Flow fills it, on-device router
  classifies, intent executes
- **RT = dictate** → Flow pastes into whatever is actually focused

Originally justified by latency (short commands needing <300ms). That argument
dissolved once the agent took over navigation — utterances became full sentences,
which *are* dictation. The real justification is **determinism**: no classifier ever
has to guess what you meant, because the trigger already said.

## D9. No fallbacks

**Noah's principle, adopted.** A *runtime* fallback — silently swapping engines when
one fails — makes the same action behave differently on different days and prevents
muscle memory. A *config* choice is not a fallback.

Applied: one STT engine (Flow), not Flow-with-SpeechTranscriber-behind-it. The "did
it hear me" problem is solved with an audio level meter instead of a second
recognizer.

Abstraction seams are still fine where a second implementation genuinely exists
today — agent adapter, notification sources. The discipline is that an interface must
be **the narrowest thing the one real implementation needs**, not a superset designed
for imagined backends.

## D10. Dictation never auto-submits

**Decided.** RT releases → text appears → Ⓐ sends, Ⓑ discards. One extra press, and
it's the difference between a tool you trust and one you fight, because you *will*
misspeak and a wrong prompt costs a full agent turn.

Commands (LT) *do* execute immediately — cheap and reversible navigation. The
asymmetry is principled, not arbitrary.

## D11. On-device router

**Decided.** Apple Foundation Models framework with `@Generable` guided generation.
On-device, free, no key, consistent with D4 — reaching for Haiku here would be the
first crack in the no-keys principle.

Its real job isn't parsing commands (a fuzzy matcher handles "go to slack") but
deciding **local action vs. pass to the agent**. Must be fed a compact snapshot of
current state each utterance, or it hallucinates targets.

## D12. Render a couch view, not a faithful chat

**Decided.** Prose in large type, code/tables/images collapsed to one-line markers,
last few exchanges only. When you actually need to see something, **magnify** —
ScreenCaptureKit can capture a specific window by ID even when fully occluded, so the
app stays fullscreen.

Not a degraded copy of the desktop chat; a different artifact for a different
distance, like a car dashboard.

---

## Reversal log

Kept deliberately — each is a place where a confident claim turned out wrong.

| Claim | Reality |
|---|---|
| Xbox controller mic jack could carry audio | Dead over Bluetooth entirely. AirPods. |
| `SFSpeechRecognizer` is the local STT answer | 1-minute cap + daily throttling. `SpeechTranscriber` (macOS 26+) is correct. |
| Flow needs synthetic keystrokes to trigger | Real `wispr-flow://` URL scheme exists. |
| `GameController` is focus-gated; IOKit needed | Disproven — `appActive=YES` and still no input. Cause was the adapter. `shouldMonitorBackgroundEvents` works. |
| Slack's AX tree will be patchy (40–70%) | 92%. |
| Desktop app and CLI keep separate session history | Same store — the desktop session appeared in `listSessions()`. Credentials *are* separate, though. |
| AX is a good data source for our own content | Screen-scraping. Host the SDK instead. (Noah's call.) |
| Markdown rendering is a large cost | It's a library. |
| Xbox Home button is unreliable on macOS | Exposed as `Button Home`. Still worth verifying it isn't system-intercepted. |
