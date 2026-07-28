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

This extends to Slack workspace and `gh`. Zero marginal cost per user for those.

**Amended — one exception now exists.** Speech-to-text runs through fal's hosted
Nemotron ASR with a fal API key (see D7). Every on-device engine we tried either
produced nothing usable or could not be taught the technical vocabulary this app is
mostly about. The exception is narrow and deliberate:

- It is the **only** credential in the project.
- It is fal's own infrastructure, so for this user it is closer to a local resource
  than a third-party dependency.
- It is read from `~/.config/modern-codeware/fal-key`, **outside the repo**, so it
  cannot be committed. Rotating means overwriting that file and nothing else.
- The agent path — the part with real ToS weight — is untouched and still uses the
  user's own `claude` login with no key.

The principle stands for everything else, and any new key needs the same argument.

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

## D7. Speech-to-text: fal Nemotron ASR

**Decided after three reversals.** This took four engines. Recording it in full
because each failure was for a different and non-obvious reason.

**1. Wispr Flow — abandoned.** Its API is approval-gated *and* emits interim results
only every ~30s, so it cannot drive live dictation regardless of access; no tier,
including Enterprise, includes API access. The undocumented
`wispr-flow://start-hands-free` URL scheme did work. But Flow pastes into whatever
field has focus, so reading the text back needed a hidden `NSTextField` plus
clipboard timing — a whole subsystem that native transcription deletes rather than
solves.

**2. Apple `DictationTranscriber` — wrong module.** Tuned to reproduce system
dictation. The tell was in probe output I had already collected: nine installed
English locales for `SpeechTranscriber` against dictation's one.

**3. Apple `SpeechTranscriber` — cannot be taught vocabulary.** Good WER (~2.12%
measured by a third party on LibriSpeech), but `AnalysisContext.contextualStrings`
is a **silent no-op** on this module, confirmed by an Apple engineer on the developer
forums. It compiles, runs, and does nothing. Since the weak spot of every Apple
speech model is proper nouns and technical terms, and this app is mostly
`media_metadata` and `noah/backfill-c-curation`, that is disqualifying. The module
that *does* support biasing is the legacy-class one at ~9% WER — a ~4× regression to
buy the feature. No configuration gives both.

**4. Parakeet TDT via FluidAudio — right idea, wrong shape.** Real measured biasing
(F 91.7%), 2.1% WER, no 30s padding tax. But `SlidingWindowAsrManager` needs
**left 2 + chunk 11 + right 2 = 15 seconds** of context before a window can process.
Push-to-talk holds are 2–8s, so no window ever filled and it returned empty strings
with zero partials. It is built for long-form streaming.

**Now: fal `nvidia/nemotron-asr-multilingual/asr`.** Validated on real captured
utterances before committing — coherent, correctly-cased output where the local paths
returned `""`. `acceleration: regular` chosen on measurement (none 2.4s, regular
1.3s, full 1.3s, so full buys nothing).

**The cost, stated plainly:** the sync endpoint returns one result, so there are **no
live partials**. Text lands ~1.3s after release, and that is network plus queue
overhead rather than audio length — a 14.7s clip and a 9.6s clip measured the same.
The dictate bar shows an explicit `Transcribing…` state rather than an empty
transcript that reads as stalled. The model does support streaming; fal's Swift
client does not yet, so partials would mean hitting the websocket directly.

This also breaks the no-keys principle for the first time — see the amendment in D4.

## D8. Two triggers: the button is the routing decision

**Decided.**

- **LT = command** → transcript goes to the on-device router, which classifies it as
  a local action or passes it to the agent
- **RT = dictate** → transcript fills the focused field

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
| Apple's `contextualStrings` would fix technical vocabulary | Silent no-op on `SpeechTranscriber`. Shipped a commit that did nothing. |
| `DictationTranscriber` was the right module for dictation | It is the legacy-class model; `SpeechTranscriber` is the good one. |
| Push-to-talk does not need streaming partials | Reasoning toward a conclusion I liked. Live text was a stated requirement. |
| A local model could satisfy latency *and* vocabulary | Every one either produced nothing at this utterance length or could not be biased. |
| No API keys anywhere | One now: fal for ASR. Narrow, documented, outside the repo. |
| A 50 dB window from 0 dBFS suits a voice meter | Speech measures -40 to -51 dBFS median here, so it mapped to ≈0 and the meter looked dead. Guessed the range instead of measuring it. |
| Labelling Ⓐ/Ⓑ on screen meant they were wired | `padIntent` swallowed both in free mode. The captions described an action the code could not perform. |
