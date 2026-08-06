# modern-codeware

<img width="900" height="1200" alt="image" src="https://github.com/user-attachments/assets/f1d49e6f-3f07-46ca-bc40-3a9a7f8ae49d" />

A native macOS app for supervising coding agents from a couch, using a TV, an Xbox
controller, and voice.

**Status:** Agents page running with real session data, controller input, and
voice capture end to end. Chat, Slack, GitHub and free mode not built.
Last updated 2026-07-28.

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

1. **Bring-your-own-subscription.** The user's own Claude Code login, their own
   Slack, their own `gh`. One documented exception: a fal API key for speech-to-text,
   read from outside the repo (see DECISIONS D4/D7). The agent path — the part with
   real ToS weight — still uses the user's own login with no key.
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
│  ├── fal Nemotron    speech-to-text (hosted, ~1.3s)      │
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
| Engine | fal Nemotron ASR | n/a |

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

## What is built

`app/` is a SwiftUI executable assembled into a real `.app` by `build.sh` — a bundle
is required, not optional, since a bare binary cannot become the active app and TCC
permissions key off bundle identity.

- **Agents page** with real sessions grouped into per-repo shelves, previewing the
  last thing each agent actually said. Data comes from a Node sidecar calling
  `listSessions()`, which needs no auth.
- **Controller input** via `GameController` with background events, semantic intents,
  and per-trigger haptics.
- **Voice** — analog-trigger PTT, live waveform, utterance capture to disk,
  transcription through fal.
- **Liquid Glass** on the navigation layer only, with reduced-motion and
  reduced-transparency handling.

## Next steps

1. **Blocked:** `claude login` (CLI is logged out), then re-run `probes/sdk-probe`
   to capture the `canUseTool` permission-request shape. This is what turns
   `RECENT`/`IDLE` into real `RUNNING`/`NEEDS YOU` state.
2. Sign with a stable Apple Development cert — ad-hoc signing revokes mic and
   Accessibility permission on every rebuild.
3. The on-device command router (Foundation Models), so LT does something.
4. Node sidecar as a persistent process with a socket protocol, not one-shot.
5. Chat view + TTS + magnification.
6. Slack Socket Mode, GitHub polling.
7. Free mode + window director last.

## Setup

```bash
# fal key for text-to-speech (Eleven v3), kept outside the repo
mkdir -p ~/.config/modern-codeware
printf '%s' 'YOUR_FAL_KEY' > ~/.config/modern-codeware/fal-key
chmod 600 ~/.config/modern-codeware/fal-key

cd app && ./build.sh && open ModernCodeware.app
```

## Seeing the UI without Screen Recording

```bash
MCW_SNAPSHOT=/tmp/shots app/ModernCodeware.app/Contents/MacOS/ModernCodeware
```

Renders every overlay surface to a PNG and quits. `ImageRenderer` rasterises our own view hierarchy
rather than capturing the display, so it needs no TCC grant — which is the point: an agent working on
this repo can look at its own work instead of asking whether it looks right.

Still frames only. Transitions, springs and anything else about MOTION are invisible here and still
need a real recording.
