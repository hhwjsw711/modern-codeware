import AppKit
import Foundation

/// Ephemeral magnification: hold ☰, pull RT to zoom in, let RT go to park there, let ☰ go to
/// spring back.
///
/// Driven by macOS's own Accessibility Zoom rather than a lens we draw. Zoom is a display-level
/// effect, so global coordinates do not change underneath it — every AX frame stays valid, synthetic
/// clicks still land on the element they name, and the focus ring magnifies along with the screen
/// for free. A lens of our own would break all three and show a captured still instead of live
/// content. That is what justifies depending on a system setting.
///
/// KEYBOARD SHORTCUTS, not modifier+scroll, and the reason is measured rather than preferred.
/// Scroll-zoom is the continuous gesture and would have ramped beautifully, but it requires a
/// modifier to be genuinely HELD, and macOS will not allow that synthetically: posting
/// `.flagsChanged` from a `.hidSystemState` source does set the flag, and the system then clears it
/// within a frame or two — measured dropping on 9 of 12 consecutive ticks, and sometimes never
/// registering at all. Twelve retries could not hold Control down. Screen-diff verified: neither
/// line nor pixel scroll moved a single pixel.
///
/// A shortcut needs no held modifier: the flags ride on the keystroke itself, which is the same
/// mechanism that already sends ⌘C and ⌘V reliably here.
///
/// The steps turn out to be fine enough that this is not a compromise. One press is ×1.1 — a 10%
/// change, which is below the threshold where a jump reads as a jump — and delivery was measured at
/// 100% down to 15ms spacing. So the ramp is 22 of those, paced by trigger pressure, and the range
/// is 1× to 8.14×. The first version felt jittery not because the steps were coarse but because I
/// spaced them 150–420ms apart, turning fine increments into a visible staircase. The fix was
/// pacing, not mechanism.
@MainActor
final class Zoom {
    private static let domain = "com.apple.universalaccess" as CFString

    /// Whether the shortcuts this depends on are switched on.
    ///
    /// Read live rather than cached at launch: it is a checkbox in System Settings that can change
    /// while we run, and answering from a stale snapshot is how a control comes to do nothing for
    /// reasons nobody can see.
    static var ready: Bool {
        CFPreferencesAppSynchronize(domain)
        guard let v = CFPreferencesCopyAppValue("closeViewHotkeysEnabled" as CFString, domain)
        else { return false }
        return (v as? Bool) ?? ((v as? NSNumber)?.intValue == 1)
    }

    /// ⌥⌘= and ⌥⌘-, the system's zoom-in and zoom-out shortcuts.
    private static let zoomIn: CGKeyCode = 24    // =
    private static let zoomOut: CGKeyCode = 27   // -
    private static let mods: CGEventFlags = [.maskAlternate, .maskCommand]

    /// Steps taken in, so springing back means undoing exactly that many.
    private var steps = 0

    /// MEASURED: one ⌥⌘= multiplies the zoom factor by exactly 1.1, read back live from
    /// `closeViewDesiredZoomFactor` (ratios landed on 1.3311 = 1.1³ per three presses). So the
    /// ceiling is a power, not a guess: 22 steps is 1.1²² ≈ 8×. The old ceiling of 6 was 1.77×,
    /// which is barely magnified at all — that was the "not zoomed in enough" complaint, and it was
    /// arithmetic rather than taste.
    private static let ceiling = 22

    private var ramp: Timer?
    private var accumulated: TimeInterval = 0
    private var speed: Double = 0
    private var warned = false

    var active: Bool { steps > 0 || ramp != nil }

    /// Called on every analog sample of RT while ☰ is held. Above the deadzone it ramps; below it
    /// parks, which is what makes "let go of the trigger to hold this zoom" fall out for free.
    func drive(pressure: Float) {
        guard Self.ready else {
            if !warned {
                warned = true
                Diag.log("zoom: system zoom shortcuts are OFF — enable System Settings ▸ "
                         + "Accessibility ▸ Zoom ▸ 'Use keyboard shortcuts to zoom'")
            }
            return
        }
        if pressure > 0.15 {
            speed = Double(pressure)
            guard ramp == nil else { return }
            accumulated = 0
            step()   // the first step lands immediately; waiting for the interval feels like lag
            ramp = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        } else {
            park()
        }
    }

    /// Pressure sets the RATE, not the target: a light pull climbs slowly for a careful look, a
    /// full pull gets there fast. Accumulating against an interval rather than dividing a fixed
    /// timer means the rate follows the trigger as it moves, instead of being fixed at whatever
    /// pressure the gesture happened to start with.
    ///
    /// The interval is what made this jittery. Each step is only +10%, which is fine-grained enough
    /// to read as continuous — but spaced 150–420ms apart it read as a staircase instead. Delivery
    /// was measured reliable at every rate tried down to 15ms (100% of 20 presses landed at 40, 25
    /// and 15ms), so the pacing can be far tighter than I first set it: ~90ms on a feather pull
    /// down to one step per frame at full pull, which crosses the whole range in about a third of a
    /// second.
    private func tick() {
        accumulated += 1.0 / 60
        let interval = max(0.015, 0.09 - 0.075 * speed)
        // Possibly several steps per frame: at full pressure the interval is shorter than a frame,
        // and clamping to one-per-tick would silently cap the rate at 60/s.
        var due = Int(accumulated / interval)
        guard due > 0 else { return }
        accumulated -= Double(due) * interval
        while due > 0, steps < Self.ceiling {
            step()
            due -= 1
        }
        if steps >= Self.ceiling { park() }
    }

    private func step() {
        guard steps < Self.ceiling else { return }
        steps += 1
        postKey(Self.zoomIn)
    }

    /// Stop stepping but keep the magnification.
    private func park() {
        guard ramp != nil else { return }
        ramp?.invalidate()
        ramp = nil
        Diag.log("zoom: parked at step \(steps) of \(Self.ceiling)")
    }

    /// Back to 1.0, one step at a time so the screen travels back rather than teleporting.
    func reset() {
        park()
        guard steps > 0 else { return }
        Diag.log("zoom: releasing \(steps) steps")
        unwindRemaining = steps
        steps = 0
        unwind?.invalidate()
        // 20ms a step: the same reasoning as the ramp, so coming back out is as smooth as going in
        // rather than a slow series of visible jumps.
        unwind = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.unwindStep() }
        }
    }

    private var unwind: Timer?
    private var unwindRemaining = 0

    private func unwindStep() {
        guard unwindRemaining > 0 else {
            unwind?.invalidate()
            unwind = nil
            return
        }
        unwindRemaining -= 1
        postKey(Self.zoomOut)
    }

    private func postKey(_ code: CGKeyCode) {
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
            else { continue }
            // Explicit, for the reason every synthetic event here needs it: the combined session
            // source inherits whatever is physically held, and a stray modifier turns ⌥⌘= into
            // something else entirely.
            e.flags = Self.mods
            e.post(tap: .cghidEventTap)
        }
    }
}
