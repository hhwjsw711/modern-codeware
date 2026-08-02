# Control map

Two principles do the work:

**Frequency determines placement.** Dedicated button for 100×/session, radial for
1×/session. Model and reasoning level are settings you change rarely — they don't
earn buttons.

**System buttons are global and never change meaning; face buttons are contextual and
always labeled on screen.** That's how consoles stay learnable, and it's the same
determinism the rest of the design follows — you never guess what Ⓐ does, because
the screen says.

---

## Global — identical on every screen

| Input | Action |
|---|---|
| **View ⧉** | Toggle between our app and the last one — the free-mode hop. This is "home". |
| **Menu ☰** (hold) | Window-and-app modifier — see the chords below. No longer a home button; View is. |
| **☰ + D-pad ←→** | Tile the frontmost app to the left / right half |
| **☰ + D-pad ↑** | Fill the screen (not native fullscreen) |
| **☰ + D-pad ↓** | Hide the frontmost app |
| **☰ + RT** | Magnify at the cursor, 1×–8×. Pull to zoom in (pressure sets the rate), release RT to hold, release ☰ to spring back. Needs Accessibility ▸ Zoom ▸ keyboard shortcuts |
| **☰ + Ⓧ** | Quit the frontmost app |
| **☰ + Ⓐ** | Open the target in a new tab (free mode) |
| **☰ + Ⓨ** | Return / Send (free mode) |
| **LT** (hold) | Command speech → router. Auto-mutes active call while held. (Windows moved to ☰.) |
| **RT** (hold) | Dictate → focused field. Auto-mutes active call while held. |
| **RT + Ⓐ** | Toggle *rewrite in my voice* for THIS dictation only. Off by default, every time. Ⓐ again turns it back off |
| **LB** (tap) | Previous section at home; **the app switcher** in free mode |
| **LB** (hold) | App-specific modifier — holding it shows this app's actions on screen |
| **LB + Ⓐ/Ⓨ/Ⓧ/D-pad** | Whatever that means in the app in front. Slack: jump-to, reply-nearest, all-unreads, prev/next unread. Chrome: address bar, back, link-under-cursor to a new tab, new/close tab, prev/next tab, find. Linear: palette, new issue |
| **Left stick** | Scroll the reading surface — hero message, or the voice transcript when it is up |
| **L3** | Right-click at the cursor — or start/stop a recording when a region is armed |
| **RB** (tap) | **Play / pause** in free mode; next section at home |
| **RB** (hold) | Media modifier. Share is unreachable on this Mac — see below |
| **RB + Ⓐ** | Play / pause as a chord too — reachable at home, where a bare tap changes section |
| **RB + D-pad ↑↓** | Volume up / down |
| **RB + D-pad ←→** | Previous / next track |
| **RB + Ⓨ** | Mute |
| **Ⓐ held (cursor)** | Left button stays down — sweep to select text, release to finish |
| **Right stick** | Move the cursor by hand — accelerates the longer you hold one direction. Ⓐ clicks it, and the ring adopts what is nearest |
| **R3** | Region capture: once to fix a corner, again to take it. A band shows the region while you compose it, and a thumbnail in the corner shows the result. |
| **R3 then L3** | Record that region instead. L3 again stops, copies the clip, and previews it. |
| **D-pad** (our app) | ↑↓ change shelf, ←→ move within it |
| **D-pad** (free mode) | **The arrow keys.** Apps are built for them; the ring's spatial guess only approximated it |
| **LB + RB** | **Panic** — stop TTS, agent generation, and dictation at once |

### The Share button is unreachable

It worked — **164 real presses** in the log — and then stopped dead at 12:37 PM on Jul 30.
Confirmed at the OS level, not in this app: with Modern Codeware **killed entirely**, a bare
process watching every profile element saw Ⓐ, Ⓑ, Menu, View and the triggers arrive across a
two-minute window of deliberate pressing, and Share produce **nothing**. No screenshots appear,
so it is not the macOS capture binding, and nothing in `com.apple.GameController` explains it.

The symptom was misleading: with Share not registering, `mediaMode` never turned on, so the
D-pad fell through to its normal free-mode job of sending arrow keys — which in YouTube seeks
5s and changes the *page's* volume. It looked like the media keys were being handled per-app.
They were never sent.

Media therefore lives on **RB held**, mirroring LB. A button the OS silently keeps is not one to
build on.

## Face buttons — default context

| Input | Action |
|---|---|
| **Ⓐ** | Confirm / select. In free mode: click at the pointer — or Return while an app's palette is open |
| **Ⓑ** | Back, dismiss, and stop TTS |
| **Ⓧ** | **Stop the agent.** Dedicated, unambiguous, always the same. |
| **Ⓨ** | Tap: paste into the app in front. **Hold: the settings radial** |

**Two different stops, never merged.** Ⓑ is audio, Ⓧ is the agent. Sharing one
button feels clever for a week and then bites every time an agent runs away while
you're trying to silence the narrator.

## When a decision card is up

The card **owns** the face buttons and labels them — agent options 1–4 map to
Ⓐ/Ⓑ/Ⓧ/Ⓨ, or Ⓐ=allow / Ⓑ=deny for an approval.

This looks like it collides with Ⓧ-as-stop, but it resolves itself: a card is only on
screen when the agent is *already stopped waiting for you*. Nothing to stop.

## Speaking while it works

Hold LT mid-run and the follow-up **waits** rather than vanishing. It goes in when the current turn
ends, resuming the same session, so it reads as the next thing you said — not a new conversation.
The run card shows **next: …** while it is parked.

It used to be dropped outright. `AgentRun.start` refuses while a run is going, and that refusal was
the end of it, which left two options mid-run: wait, or Ⓧ and start over. About one run in ten ended
up cancelled, almost always because there was new information and no way to give it.

**One slot, not a queue.** Speaking again replaces what is waiting, which is what you mean nine
times out of ten — the second thought supersedes the first. Three parked instructions you cannot see
properly is worse than one you can.

**It waits, it never interrupts.** Cutting a turn off mid-tool-call throws away work already done
and leaves the repo in whatever half-state the kill landed on. Waiting costs the tail of one turn.

**Ⓧ takes the follow-up with it.** Killing the run means abandoning that line of work, and firing
the follow-up into a thread you just gave up on is the opposite of what the press asked for. That is
also why there is no separate binding to clear the slot.

## The Ⓨ radial — **live**

**HOLD Ⓨ** — about a third of a second — and a dial comes up. The **D-pad points at a sector**,
**Ⓐ cycles that sector in place**, Ⓑ closes. Anywhere: free mode and our own screens alike, because
a setting is not about what is in front of you.

Tap Ⓨ still pastes. It was paste OUTRIGHT at first, on the reasoning that stealing a frequent
action for a rare one is a bad trade — which was true, and made the radial unreachable in practice,
since free mode is where this app is used. A tap and a hold cost each other nothing.

Cycling rather than submenus is the whole design: one flick per change, nothing to aim at, and
each sector shows its CURRENT VALUE, so the dial answers "what is the model set to" without
changing anything. Ⓐ leaves it open, because two steps is common — haiku to opus is press, press.

**The D-pad steps** — left/up back, right/down forward. It pointed directly at sectors for exactly
one commit, when there were four of them and up meant the one at the top, which was better. A
D-pad has four directions and the dial now has five, so some direction would have to do nothing or
mean something arbitrary. Pointing comes back the day the dial is four sectors again.

| Sector | Cycles |
|---|---|
| **Model** | haiku → sonnet → opus → fable (CLI aliases, cheap-and-quick first) |
| **Effort** | low → medium → high → xhigh → max (`claude --effort`) |
| **Speak** | read the agent's prose aloud, on/off — Eleven v3 via fal, the voice is Brian |
| **Speed** | playback rate for the spoken answer: 1× → 1.25× → 1.5× → 1.75× → 2×, pitch preserved |
| **Offensive** | let the agent swear, on/off. Register only — aimed at the work, never at you |
| **New session** | starts a fresh thread and jumps to Chat — an action, so it closes the wheel |

All persisted. A setting that resets every launch is one you stop trusting.

Still to add: voice speed, permission mode, re-run last prompt, open in Chrome.

## Text to speech

With **Speak** on, the agent's prose is read aloud as it streams. **Ⓑ stops it** — first press
silences speech, a second dismisses the card, because silencing the room and dismissing what you
were listening to are different intentions.

Spoken in **whole sentences**, not chunks: text arrives token by token, and speaking each chunk
produces stuttering nonsense. It also makes Ⓑ clean, stopping at a boundary rather than mid-word.
**Prose only** — tool lines and code are skipped, since "running Bash" read aloud forty times is
noise and a code block read as words is unintelligible.

---

## Haptics

**Haptics need USB-C — but BATTERY is an uncontrolled variable in that finding.**

The original test compared Bluetooth (silent) against USB-C (all twelve patterns felt) and
concluded the transport was the cause. USB-C also CHARGES the pad, and Xbox controllers cut
rumble when the battery is low. The pad has since reported `battery 0% / state unknown` and
dropped its connection four times in one day, which is what a dying battery looks like. So the
honest position is: **USB-C works, Bluetooth did not, and I cannot yet say which of transport
or charge is responsible.** Retest on Bluetooth with a full charge before trusting the
transport explanation below.

This cost a long debugging session, so it is worth stating exactly. On BLE this pad reports every
locality as supported (`all`, `handles`, both handles, both triggers), creates engines, starts
them, and accepts patterns with **no error returned anywhere** — and moves no motor. Plug in
USB-C and every one of those same patterns is felt. Twelve combinations were tried standalone
(each locality × continuous × transient) to establish it, and four simultaneous engines were then
confirmed to create and play fine.

Two conclusions worth keeping. **The API's success return proves nothing about haptics** — an
earlier version of this table claimed the cue was live on exactly that evidence, and it was not.
Never mark a haptic row working without someone feeling it. And **when haptics look broken, check
the transport before the code**: my first theory was engine contention, and I removed working code
chasing it.

| Event | Feedback | State |
|---|---|---|
| Agent finished, waiting on you | right handle, firm double buzz | live — **USB-C only** |
| Agent finished, self-cleared | right handle, soft single buzz | live — **USB-C only** |
| PTT engaged | trigger detent on LT/RT | live — **USB-C only** |
| Slack DM | left handle (engine ready, unused) | not built |

Notifications use the right handle — the main rumble motor, felt across the grip rather than only
under a finger resting on a trigger. Continuous rather than transient events: both are felt over
USB, so it is a choice about feel, not capability. A rumble motor has mass, and a short sustain
gives it something to spin up against, which reads as a deliberate buzz where a tick reads as a
click. The left handle's engine exists and is unused, waiting for Slack.

## Implemented so far

Global bindings live; face buttons and radials do not.

| Working | |
|---|---|
| D-pad ←→ | move within a repo shelf |
| D-pad ↑↓ | change repo shelf |
| LB / RB | cycle sections |
| LT / RT | push-to-talk, analog-tracked, with trigger haptics |
| Left stick | scroll the reading surface; in free mode, scroll the focused element |
| Ⓐ | confirm a transcript — copies, and in free mode also pastes |
| Ⓑ | discard a transcript; else hide the ring; else Escape to the app |
| Ⓨ | tap: paste the clipboard into the other app; hold: the settings radial |
| LB / RB | in free mode: open the app switcher and move the highlight |
| View ⧉ | hop out to the last app, or back to ours |
| ☰ + d-pad ←/→ | tile the app in front to the left / right half |
| ☰ + d-pad ↑ | fill the screen (not native fullscreen) |
| ☰ + d-pad ↓ | hide the frontmost app |
| ☰ + Ⓧ | quit the frontmost app |
| ☰ + Ⓑ | what you have dictated before — Ⓐ pastes it, Ⓨ favourites, Ⓧ recent/favourites |
| Ⓧ | delete: a session on the Agents shelf (armed, second press confirms), backspace in a field |
| ☰ + Ⓐ | open the target in a new tab |
| Share (tap) | play/pause; +D-pad volume & track; +Ⓨ mute |
| Ⓨ (switcher open) | favourite the highlighted app — favourites sort left, and the switcher opens on them |
| Ⓧ (switcher open) | show every installed app, dimmed, not just the running ones |
| LT + speak (Agents) | run the task through Claude Code in the focused session's repo, resuming it |
| Right stick | drive the pointer directly, bypassing AX targeting |

Not yet: the panic chord — it was documented on LB+RB and never built, and cannot live
there now that both bumpers are held modifiers.

**The app switcher commits on Ⓐ, not on the bumper.** LB/RB open a ⌘-Tab-style strip
and move a highlight; Ⓐ switches, Ⓑ cancels. Beyond matching how switchers behave, the
first version activated an app per press and **silently did nothing** — macOS ignores
`NSRunningApplication.activate()` from an app that is not frontmost, and in free mode ours
never is. Committing on Ⓐ routes through `NSWorkspace.openApplication`, which works from
the background. A UX choice and a correctness fix happened to be the same change.

**Ⓐ does not predict whether the paste will land.** It copies — which cannot fail —
and then attempts ⌘V. The earlier version inspected the target's AX role to decide
between "insert" and "copy", and that guess was wrong exactly where it mattered:
Slack's composer advertises no text role at all. Doing both unconditionally is not a
fallback, it is the opposite of one — one caption, one code path, every press. What
varies is the other app's behaviour, which was never ours to promise.

The paste targets **keyboard focus, not the ring.** Those differ: the ring tracks pad
selection. Click into a field with Ⓐ first and they agree.

**Ⓐ/Ⓑ are layered, and the layer is read off the screen rather than a mode flag.**
A settled transcript owns them wherever it appears, free mode included — that is the
same rule as a decision card, and skipping it was a real bug: free mode swallowed
both and the captions on screen described an action that could not happen.

Captions come from the model rather than being recomputed in the view, so a button
cannot end up named for something other than what it does.

## Notes

- **View ⧉ is the way home** — it toggles between our app and the last one, so it always
  gets you back to Modern Codeware. Menu ☰ used to be home but is now the window-and-app
  modifier; the two buttons flank Share, and having both mean "home" was redundant.
- **The Xbox guide (`Button Home`) is unbound** — it's exposed but may be system-intercepted,
  so nothing load-bearing hangs on it. Share is the only other free button, and it is media.
- **Don't iterate `extendedGamepad.buttons` blindly.** It includes stick-derived
  pseudo-buttons (`Left Thumbstick Up/Down/Left/Right`), so stick deflection
  masquerades as button presses. Read named elements explicitly.
- No on-screen keyboard, ever. Escape hatches: phone handoff (best — and correct for
  passwords anyway) and voice spell mode.
