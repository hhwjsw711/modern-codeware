# modern-codeware

A native macOS app for supervising coding agents from a couch, using a TV, an Xbox
controller, and voice.

**Status:** design settled, input layer verified on hardware, not yet built.
Last updated 2026-07-27.

---

## The thesis

Agentic coding split into two activities:

- **Authoring** — high-bandwidth, needs a keyboard and a desk. Not this.
- **Supervising** — approve/deny, read a summary, redirect, merge. Low bandwidth,
  mostly *choices*. This.

A controller is an excellent choice-making device and a terrible typing device.
Voice fills the typing hole. That's why the pairing works.

The product is therefore an **agent supervision console**, not a remote control for
a Mac. Its killer property is parallelism: at a desk you babysit one agent; on a
couch you can supervise four and just be the reviewer.

## The rule that makes or breaks it

> Compound intents go to the agent. Atomic motions never do.

"Summarize my thread with Alex and Dimi and tell me if I need to reply" is one
utterance replacing two minutes of clicking — a huge win. "Scroll down" through an
agent turn is a 5-second round trip replacing a 100ms flick — catastrophic.

Scroll, focus, switch window, select, magnify, page — all local, all instant,
all buttons. Violate this and the whole thing feels like molasses.

## Design principles

1. **Bring-your-own-subscription.** No API keys anywhere. The user's own Claude
   Code login, their own Wispr Flow seat, their own Slack, their own `gh`. Zero
   credentials touch this codebase; zero marginal cost per user.
2. **No fallbacks.** Runtime fallbacks (silently swapping engines on failure) make
   behavior unpredictable and prevent muscle memory. Config choices are fine;
   silent degradation is not.
3. **No on-screen keyboard.** Its existence removes the pressure to make voice
   good. Escape hatches are phone handoff and spell mode, not a virtual keyboard.
4. **Structured data → build UI. Rich documents → don't rebuild.** Chat, Slack
   threads, PR lists are cheap to render at 10ft. Diffs, charts, and web pages get
   magnified from whatever already rendered them.
5. **The button is the routing decision.** Never make a classifier guess whether an
   utterance was a command or dictation — the trigger already said.

## Architecture

```
┌─────────────────────────────────────────────────────────┐
│  SwiftUI app (fullscreen on TV)                         │
│                                                          │
│  Console │ Chat │ Slack │ PRs │ Free mode               │
│                                                          │
│  ├── GameController  input (background-enabled)          │
│  ├── Wispr Flow      dictation via wispr-flow:// scheme  │
│  ├── AVSpeechSynth   TTS                                 │
│  ├── Foundation Models  on-device command router         │
│  ├── ScreenCaptureKit   region magnification             │
│  └── AX (AXUIElement)   free mode only — never own data  │
└──────────────────┬──────────────────────────────────────┘
                   │ local socket
┌──────────────────▼──────────────────────────────────────┐
│  Node sidecar — @anthropic-ai/claude-agent-sdk           │
│  hosts sessions, canUseTool approvals, structured events │
└─────────────────────────────────────────────────────────┘
```

**Claude only.** Codex dropped — no structured output surface, no approval callback.

Data sources: Slack via Socket Mode (no public URL needed), GitHub via polling
`GET /notifications` (respect `X-Poll-Interval`), agent events from the SDK stream.

## Two kinds of speech

| | Voice | Buttons |
|---|---|---|
| Used for | intent — "go to slack and summarize my DMs with Dimi" | transport — play, pause, skip, stop, louder |
| Latency budget | ~1s fine | must be instant |
| Engine | Wispr Flow | n/a |

Transport is physical, so there's no need for a low-latency local recognizer.

## The response contract

The agent always answers in two layers:

1. A ≤2-sentence spoken headline (auto-TTS'd on arrival)
2. Full detail below, read only on request

Plus: **always offer numbered options** when input is needed, max 4, mapped to
A/B/X/Y. Never ask an open-ended question — that forces a dictation turn where a
button press would do.

Implemented as a `controller-mode` skill triggered by a tiny `[tv]` marker the app
appends to each dictated message. Keep the injected marker small; the behavior spec
lives in the skill, loaded once.

## Docs

- [DECISIONS.md](DECISIONS.md) — architecture decisions and why, including reversals
- [FINDINGS.md](FINDINGS.md) — empirical results from hardware and API probes
- [CONTROLS.md](CONTROLS.md) — the control map
- [probes/](probes/) — the diagnostic tools, preserved

## Next steps

1. **Blocked:** `claude login` (CLI is logged out), then re-run `probes/sdk-probe`
   to capture the `canUseTool` permission-request shape. Last unknown.
2. Build the input layer against `GameController` with
   `shouldMonitorBackgroundEvents = true`.
3. Node sidecar + local socket protocol; normalize SDK events.
4. Console screen from `listSessions()`.
5. Chat view + TTS + magnification.
6. Slack Socket Mode, GitHub polling.
7. Free mode + window director last.
