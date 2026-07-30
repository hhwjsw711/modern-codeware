import AppKit
import Foundation

/// Ephemeral magnification: hold ☰, pull RT to zoom in, let RT go to park there, let ☰ go to
/// spring back.
///
/// Driven by macOS's own Accessibility Zoom rather than a lens we draw. Zoom is a display-level
/// effect, so global coordinates do not change underneath it — every AX frame stays valid, synthetic
/// clicks still land on the element they name, and the focus ring magnifies along with the screen
/// for free. A lens of our own would break all three and show a captured still instead of live
/// content. This is also why it is worth depending on a system setting: nothing we could build is
/// this correct.
///
/// The gesture it synthesises is modifier+scroll, which is the system's CONTINUOUS zoom. The
/// keyboard shortcut steps in fixed jumps, and a stepping zoom cannot ramp — the ramp is the whole
/// reason this is on an analog trigger.
@MainActor
final class Zoom {
    private static let domain = "com.apple.universalaccess" as CFString

    /// Whether the system gesture this depends on is turned on.
    ///
    /// Read live rather than cached at launch: it is a checkbox in System Settings that can change
    /// while we run, and answering from a stale snapshot is how a control comes to do nothing for
    /// reasons nobody can see.
    static var ready: Bool {
        CFPreferencesAppSynchronize(domain)
        guard let v = CFPreferencesCopyAppValue("closeViewScrollWheelToggle" as CFString, domain)
        else { return false }
        return (v as? Bool) ?? ((v as? NSNumber)?.intValue == 1)
    }

    /// The modifier the user picked for scroll-zoom. Read rather than assumed, so this works for
    /// someone who set it to Option; Control is the system's own default when unset.
    private static var modifier: CGEventFlags {
        let raw = (CFPreferencesCopyAppValue("closeViewScrollWheelModifiersInt" as CFString,
                                             domain) as? NSNumber)?.intValue
        switch raw {
        case 524_288:   return .maskAlternate
        case 1_048_576: return .maskCommand
        case 131_072:   return .maskShift
        default:        return .maskControl
        }
    }

    /// How far in we have driven it, in scroll pixels. Tracked because springing back means undoing
    /// exactly what we did — there is no API to read the live zoom factor, so our own ledger is the
    /// only honest way to return to 1.0.
    private var applied = 0
    /// Ceiling. Without one, a held trigger zooms until a single character fills the television.
    private static let ceiling = 720
    private static let perFrame = 14

    private var ramp: Timer?
    private var speed: Double = 0
    private var warned = false

    var active: Bool { applied > 0 || ramp != nil }

    /// Called on every analog sample of RT while ☰ is held. Above the deadzone it ramps; below it
    /// parks, which is what makes "let go of the trigger to hold this zoom" fall out for free.
    func drive(pressure: Float) {
        guard Self.ready else {
            if !warned {
                warned = true
                Diag.log("zoom: system scroll-zoom is OFF — enable System Settings ▸ "
                         + "Accessibility ▸ Zoom ▸ 'Use scroll gesture with modifier keys to zoom'")
            }
            return
        }
        if pressure > 0.15 {
            speed = Double(pressure)
            guard ramp == nil else { return }
            ramp = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.step() }
            }
        } else {
            park()
        }
    }

    private func step() {
        guard applied < Self.ceiling else { park(); return }
        // Pressure sets the RATE, not the target: a light pull creeps in for a careful look, a full
        // pull crosses the range quickly. That is the difference between a magnifier and a toggle.
        let delta = max(2, Int(Double(Self.perFrame) * speed))
        applied += delta
        post(delta)
    }

    /// Stop ramping but keep the magnification.
    private func park() {
        guard ramp != nil else { return }
        ramp?.invalidate()
        ramp = nil
        Diag.log("zoom: parked at \(applied)px of \(Self.ceiling)")
    }

    /// Back to 1.0, unwound over about a third of a second rather than snapped, so the screen
    /// travels back to where it was instead of teleporting.
    func reset() {
        park()
        guard applied > 0 else { return }
        Diag.log("zoom: releasing \(applied)px")
        // The unwind timer is held in a property rather than captured: passing the Timer into its
        // own main-actor closure is a data race by Swift 6's reckoning, and a stored handle is
        // clearer anyway — it also means a second reset cannot start a competing unwind.
        unwindRemaining = applied
        unwindChunk = max(1, applied / 20)
        applied = 0
        unwind?.invalidate()
        unwind = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.unwindStep() }
        }
    }

    private var unwind: Timer?
    private var unwindRemaining = 0
    private var unwindChunk = 1

    private func unwindStep() {
        guard unwindRemaining > 0 else {
            unwind?.invalidate()
            unwind = nil
            return
        }
        let d = min(unwindChunk, unwindRemaining)
        unwindRemaining -= d
        post(-d)
    }

    private func post(_ delta: Int) {
        guard let e = CGEvent(scrollWheelEvent2Source: CGEventSource(stateID: .combinedSessionState),
                              units: .pixel, wheelCount: 1,
                              wheel1: Int32(delta), wheel2: 0, wheel3: 0) else { return }
        // Set explicitly, like every other synthetic event here: the combined session source
        // inherits whatever is physically held, and an extra modifier turns a zoom into a scroll.
        e.flags = Self.modifier
        e.post(tap: .cghidEventTap)
    }
}
