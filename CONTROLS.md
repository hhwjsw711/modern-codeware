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
| **☰ + Ⓧ** | Quit the frontmost app |
| **☰ + Ⓐ** | Open the target in a new tab (free mode) |
| **☰ + Ⓨ** | Return / Send (free mode) |
| **LT** (hold) | Command speech → router. Auto-mutes active call while held. (Windows moved to ☰.) |
| **RT** (hold) | Dictate → focused field. Auto-mutes active call while held. |
| **LB / RB** | Previous / next section (TTS + scroll navigation) |
| **Left stick** | Scroll the reading surface — hero message, or the voice transcript when it is up |
| **L3** | Right-click at the cursor — or start/stop a recording when a region is armed |
| **Share (tap)** | Play / pause — works over any app, even mid-run |
| **Share + D-pad ↑↓** | Volume up / down |
| **Share + D-pad ←→** | Previous / next track |
| **Share + ⓨ** | Mute |
| **Ⓐ held (cursor)** | Left button stays down — sweep to select text, release to finish |
| **Right stick** | Move the cursor by hand — accelerates the longer you hold one direction. Ⓐ clicks it, and the ring adopts what is nearest |
| **R3** | Region capture: once to fix a corner, again to take it. A band shows the region while you compose it, and a thumbnail in the corner shows the result. |
| **R3 then L3** | Record that region instead. L3 again stops, copies the clip, and previews it. |
| **D-pad ↑↓** | Move selection between messages |
| **D-pad ←→** | Previous / next agent session |
| **LB + RB** | **Panic** — stop TTS, agent generation, and dictation at once |

## Face buttons — default context

| Input | Action |
|---|---|
| **Ⓐ** | Confirm / send / approve / select |
| **Ⓑ** | Back, dismiss, and stop TTS |
| **Ⓧ** | **Stop the agent.** Dedicated, unambiguous, always the same. |
| **Ⓨ** | Context radial |

**Two different stops, never merged.** Ⓑ is audio, Ⓧ is the agent. Sharing one
button feels clever for a week and then bites every time an agent runs away while
you're trying to silence the narrator.

## When a decision card is up

The card **owns** the face buttons and labels them — agent options 1–4 map to
Ⓐ/Ⓑ/Ⓧ/Ⓨ, or Ⓐ=allow / Ⓑ=deny for an approval.

This looks like it collides with Ⓧ-as-stop, but it resolves itself: a card is only on
screen when the agent is *already stopped waiting for you*. Nothing to stop.

## The Ⓨ radial (Chat screen)

Eight sectors, each **cycles on select** rather than opening a submenu — one flick
per change, no nesting:

Model · Reasoning level · Voice speed · Permission mode · New session ·
Re-run last prompt · Magnify last block · Open in Chrome

---

## Haptics

**Two suspected causes found and fixed; awaiting a thumb to confirm.** Both are recorded
because either alone would explain "it used to buzz and now it doesn't".

1. **Engine contention.** Four `CHHapticEngine`s existed on one controller (LT, RT, and two
   handle motors added for notifications) where two had worked for months. A controller
   appears to support one live engine at a time, so each `createEngine` likely invalidated
   the previous — leaving only the last created alive and every earlier key holding a corpse
   that accepts patterns and drives nothing. Back to exactly two; notifications reuse RT.
2. **Stale engines across a reconnect.** `prepareHaptics` skips a key it already holds, so
   when the pad slept or Bluetooth blipped, `attach` kept engines bound to a dead connection.
   They start and play without error and move no motor — silent until app relaunch, with no
   sign of why. Engines are now torn down and rebuilt on every (re)connect.

| Event | Feedback | State |
|---|---|---|
| PTT engaged | trigger detent on LT/RT | fixed? needs confirming |
| Agent finished, waiting on you | RT trigger, firm double | fixed? needs confirming |
| Agent finished, self-cleared | RT trigger, soft single | fixed? needs confirming |
| Slack DM | left handle | not built — and blocked on the above |

Notifications play on the RT trigger, not a handle motor: reusing a live engine cannot contend
with the detents, and a dead detent costs more than a missed notification. The honest limit is
that a trigger is felt by the finger resting on it — this is a cue for a pad in your hands, not
one across the room. Carrying further is an earcon's job.

Haptics don't compete with TTS for the audio channel, which is why they were chosen. If the
motors turn out to be unreachable on Xbox pads over this API, an **earcon** is the fallback
that serves the same across-the-room purpose.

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
| Ⓨ | paste the clipboard into the other app (free mode) |
| LB / RB | in free mode: open the app switcher and move the highlight |
| View ⧉ | hop out to the last app, or back to ours |
| ☰ + d-pad ←/→ | tile the app in front to the left / right half |
| ☰ + d-pad ↑ | fill the screen (not native fullscreen) |
| ☰ + d-pad ↓ | hide the frontmost app |
| ☰ + Ⓧ | quit the frontmost app |
| Ⓧ | delete: a session on the Agents shelf (armed, second press confirms), backspace in a field |
| ☰ + Ⓐ | open the target in a new tab |
| Share (tap) | play/pause; +D-pad volume & track; +Ⓨ mute |
| Ⓨ (switcher open) | favourite the highlighted app — favourites sort left, and the switcher opens on them |
| Ⓧ (switcher open) | show every installed app, dimmed, not just the running ones |
| LT + speak (Agents) | run the task through Claude Code in the focused session's repo, resuming it |
| Right stick | drive the pointer directly, bypassing AX targeting |

Not yet: the Ⓨ radial, R3 magnify, the panic chord.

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
