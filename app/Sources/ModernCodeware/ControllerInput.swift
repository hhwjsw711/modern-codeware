import GameController
import CoreHaptics

/// Semantic intents, not raw buttons — views never see GameController.
enum PadIntent {
    case left, right, up, down, select, back, sectionPrev, sectionNext
    /// Menu (☰), right of Share, pressed / released. The window-and-app modifier: held, the
    /// D-pad tiles and hides, Ⓐ opens a new tab, Ⓨ sends Return, Ⓧ quits the app. Moved here off
    /// LT so the trigger is purely push-to-talk, and this button no longer just re-opens our app —
    /// the View button left of Share already toggles that.
    case menuModDown, menuModUp
    /// LB pressed / released. Tap cycles a section as it always did; HELD it is the app-specific
    /// modifier, so LB + a face button runs whatever that action means in the app in front. Same
    /// tap-versus-hold shape Share already uses for media, which is what makes it safe to overload.
    case appModDown, appModUp
    /// Ⓨ TAPPED. Free mode only: push the clipboard into whatever holds keyboard focus.
    case paste
    /// Ⓨ HELD. Opens the settings radial, anywhere — the one binding that works the same in free
    /// mode and on our own screens, because a setting is not about what is in front of you.
    case radial
    /// Ⓐ released. A click is a press AND a release; binding both is what turns the existing
    /// button into a drag without spending another one.
    case selectEnd
    /// View (⧉), left of the Xbox button. Toggles between our app and the last one.
    case freeMode
    /// Ⓧ. Delete what is focused — armed by a first press, done by a second.
    case remove
    /// R3, the right stick pressed in. Marks a screenshot corner — the stick that aims is the
    /// stick that commits, so no other button has to be learned for it.
    case markCorner
    /// L3, the left stick pressed in. Right click.
    case rightClick
    /// Share pressed / released. The one free button on the pad, so it is the media modifier:
    /// held, the D-pad becomes volume and track control and Ⓨ mutes; a bare tap is play/pause.
    case mediaModDown, mediaModUp

    /// Name → intent, for the MCW_PAD_TEST self-test hook. Lives here next to the cases so a
    /// new intent cannot be added without this noticing.
    init?(testName: String) {
        switch testName.lowercased() {
        case "left": self = .left
        case "right": self = .right
        case "up": self = .up
        case "down": self = .down
        case "select", "a": self = .select
        case "back", "b": self = .back
        case "menudown": self = .menuModDown
        case "menuup": self = .menuModUp
        case "appdown": self = .appModDown
        case "appup": self = .appModUp
        case "sectionprev", "lb": self = .sectionPrev
        case "sectionnext", "rb": self = .sectionNext
        case "paste", "y": self = .paste
        case "radial", "yhold": self = .radial
        case "selectend", "aup": self = .selectEnd
        case "freemode", "view": self = .freeMode
        case "remove", "x": self = .remove
        case "markcorner", "r3": self = .markCorner
        case "rightclick", "l3": self = .rightClick
        case "sharedown": self = .mediaModDown
        case "shareup": self = .mediaModUp
        default: return nil
        }
    }
}

/// Analog triggers, tracked continuously. Verified `isAnalog == true` on both,
/// so pressure can drive the indicator 1:1 while engagement stays a clean
/// threshold — fluid feedback without making "am I recording?" ambiguous.
enum PadTrigger { case talk, dictate }

/// Verified on hardware: `shouldMonitorBackgroundEvents` keeps input flowing
/// while another app is frontmost, which is what free mode depends on.
///
/// Deliberately non-isolated. GameController delivers on the main thread and
/// the observers are registered with `queue: .main`, so callbacks assert that
/// invariant rather than hopping actors — hopping would add a frame of latency
/// to every button press.
final class ControllerInput {
    private let emit: (PadIntent) -> Void
    private let connection: (Bool) -> Void
    private let trigger: (PadTrigger, Float, Bool) -> Void
    private let stick: (Float) -> Void
    private let rightStick: (Float, Float) -> Void

    /// Engage threshold. A single value in both directions would chatter around
    /// the boundary, so release sits lower than engage.
    private let engageAt: Float = 0.5
    private let releaseAt: Float = 0.35
    private var engaged: Set<String> = []
    private var hapticEngines: [String: CHHapticEngine] = [:]
    /// The physical profile, RETAINED.
    ///
    /// Share has no GCExtendedGamepad property, so it can only be reached through this profile —
    /// and binding to `controller.physicalInputProfile.buttons[...]` inline meant the handler was
    /// attached to whatever that expression returned, with nothing keeping it alive. Media control
    /// worked for a day and then stopped with the binding still in the source, which is what a
    /// dropped reference looks like from the outside. Holding it makes the lifetime explicit.
    private var profile: GCPhysicalInputProfile?

    /// Held-direction repeat, keyboard style: fire once, pause, then stream.
    ///
    /// The pause is what makes a single nudge possible — without it, any press long
    /// enough to register would move two or three items. Applies to the D-pad in every
    /// mode, since "hold to keep moving" is the same expectation whether the ring is on
    /// a shelf or on another app's button.
    private var repeatTimers: [String: Timer] = [:]
    private let repeatDelay: TimeInterval = 0.34
    private let repeatInterval: TimeInterval = 0.085
    /// How long Ⓨ must be down to mean "hold" rather than "tap". Deliberately shorter than the
    /// 0.5s system long-press: a thumb already resting on a face button starts from contact, where
    /// a finger reaching for a screen does not, and 0.5s here feels like the pad missed the press.
    /// It matches `repeatDelay` because both answer the same question — how long before a press
    /// stops being a press — and two different answers on one pad would feel arbitrary.
    private static let holdDelay: TimeInterval = 0.34
    private var yHoldFired = false

    init(onIntent: @escaping (PadIntent) -> Void,
         onConnection: @escaping (Bool) -> Void,
         onTrigger: @escaping (PadTrigger, Float, Bool) -> Void,
         onLeftStickY: @escaping (Float) -> Void,
         onRightStick: @escaping (Float, Float) -> Void) {
        emit = onIntent
        connection = onConnection
        trigger = onTrigger
        stick = onLeftStickY
        rightStick = onRightStick

        GCController.shouldMonitorBackgroundEvents = true

        NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, let pad = note.object as? GCController else { return }
            attach(pad)
        }
        NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect, object: nil, queue: .main
        ) { [weak self] note in
            // LOGGED, because its absence cost a whole debugging session. Reconnects were
            // logged and disconnects were not, so a pad that dropped left no trace — and every
            // binding then looks broken at once: the switcher does not open, Share does nothing,
            // the triggers do not buzz. Three symptoms, one invisible cause. A dead pad should be
            // the first line you find, not something inferred from silence.
            let name = (note.object as? GCController)?.vendorName ?? "controller"
            let battery = (note.object as? GCController)?.battery
            let level = battery.map { "\(Int($0.batteryLevel * 100))%" } ?? "unknown"
            Diag.log("pad: DISCONNECTED — \(name), battery \(level). "
                     + "Every binding is dead until it comes back.")
            self?.connection(false)
        }

        // Say whether a pad was there at launch. Silence at startup previously meant either "no
        // controller" or "everything fine and nobody pressed anything", which are opposite
        // problems that looked identical in the log.
        let found = GCController.controllers()
        Diag.log("pad: \(found.count) controller(s) at launch"
                 + (found.isEmpty ? " — every binding is dead until one connects" : ""))
        found.forEach(attach)
        GCController.startWirelessControllerDiscovery {}
    }

    /// Timers rather than polling the button: `pressedChangedHandler` fires on edges
    /// only, so a held direction produces no further events to hang a repeat off.
    private func beginRepeat(_ key: String, _ intent: PadIntent) {
        endRepeat(key)
        // Non-isolated to match the rest of this type: GameController delivers on the
        // main thread and these timers are scheduled on its run loop, so hopping actors
        // would only add latency to every direction press.
        repeatTimers[key] = Timer.scheduledTimer(withTimeInterval: repeatDelay,
                                                 repeats: false) { [weak self] _ in
            guard let self else { return }
            self.repeatTimers[key] = Timer.scheduledTimer(
                withTimeInterval: self.repeatInterval, repeats: true
            ) { [weak self] _ in
                self?.emit(intent)
            }
        }
    }

    private func endRepeat(_ key: String) {
        repeatTimers[key]?.invalidate()
        repeatTimers[key] = nil
    }

    private func attach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        connection(true)

        // Drop every engine from a previous connection before rebuilding.
        //
        // prepareHaptics skips a key it already holds, so on a RECONNECT — the pad sleeps, or
        // Bluetooth drops for a moment — the old engines stayed in this dictionary while being
        // bound to a connection that no longer exists. They then accept patterns and start()
        // without error and drive nothing, so haptics went permanently silent until the app was
        // relaunched, with no sign of why. An engine belongs to the connection that made it.
        if !hapticEngines.isEmpty {
            Diag.log("haptic: controller (re)connected — rebuilding \(hapticEngines.count) engine(s)")
            hapticEngines.values.forEach { $0.stop(completionHandler: nil) }
            hapticEngines.removeAll()
        }

        // Env-gated: dump every button the framework actually exposes by name, so a new binding
        // is designed against what is addressable rather than what a raw element count implies.
        // The count says 26 buttons exist; it does not say which have a GCExtendedGamepad property
        // or a physicalInputProfile key we can hang a handler on — and only those are bindable.
        if ProcessInfo.processInfo.environment["MCW_PAD_PROBE"] != nil {
            let profile = controller.physicalInputProfile
            let all = profile.buttons.keys.sorted().joined(separator: ", ")
            Diag.log("pad-probe: \(profile.buttons.count) button keys — \(all)")
            Diag.log("pad-probe: buttonHome=\(pad.buttonHome != nil) "
                     + "buttonOptions=\(pad.buttonOptions != nil)")
            // Which haptic localities exist decides where a notification rumble can be felt. The
            // trigger detents already use leftTrigger/rightTrigger; whether the handles (the main
            // rumble motors) are addressable is the question a notification cue depends on.
            if let h = controller.haptics {
                let names: [(String, GCHapticsLocality)] = [
                    ("leftHandle", .leftHandle), ("rightHandle", .rightHandle),
                    ("leftTrigger", .leftTrigger), ("rightTrigger", .rightTrigger),
                    ("handles", .handles), ("all", .all),
                ]
                let ok = names.filter { h.supportedLocalities.contains($0.1) }.map(\.0)
                Diag.log("pad-probe: haptic localities — \(ok.joined(separator: ", "))")
            } else {
                Diag.log("pad-probe: controller reports no haptics")
            }
        }

        // Edge-triggered on press only. Named elements, never `pad.buttons` —
        // that collection includes stick-derived pseudo-buttons, so iterating
        // it makes stick deflection register as button presses.
        func onPress(_ button: GCControllerButtonInput?, _ intent: PadIntent) {
            button?.pressedChangedHandler = { [weak self] _, _, pressed in
                if pressed { self?.emit(intent) }
            }
        }
        /// Held directions repeat. Same handler shape, plus a timer that starts after a
        /// delay so one nudge stays one step.
        func onHold(_ button: GCControllerButtonInput?, _ intent: PadIntent, _ key: String) {
            button?.pressedChangedHandler = { [weak self] _, _, pressed in
                guard let self else { return }
                if pressed {
                    self.emit(intent)
                    self.beginRepeat(key, intent)
                } else {
                    self.endRepeat(key)
                }
            }
        }
        onHold(pad.dpad.left,       .left,  "dpad.left")
        onHold(pad.dpad.right,      .right, "dpad.right")
        onHold(pad.dpad.up,         .up,    "dpad.up")
        onHold(pad.dpad.down,       .down,  "dpad.down")
        // Ⓐ is the only button whose release matters: held, it drags.
        pad.buttonA.pressedChangedHandler = { [weak self] _, _, pressed in
            self?.emit(pressed ? .select : .selectEnd)
        }
        onPress(pad.buttonB,        .back)
        // Ⓨ IS TAP-VERSUS-HOLD, because it has two jobs and one of them is far more frequent.
        //
        // A bare press used to be paste outright, which is why the radial never appeared: free mode
        // is where this app lives, and paste claimed the button before openRadial was ever reached.
        // Giving the radial its own button was the alternative and there is not a spare one left,
        // so Ⓨ splits the way LB and RB already do here — a tap is the common action, a hold is the
        // rarer one. It is also just a long-press opening a menu, which needs no explaining.
        //
        // PASTE FIRES ON RELEASE, not press. On press we cannot yet know which of the two was
        // meant, and guessing paste then retracting it would put a stray clipboard into somebody's
        // message. The cost is a release-length delay on a tap, which is imperceptible.
        pad.buttonY.pressedChangedHandler = { [weak self] _, _, pressed in
            guard let self else { return }
            if pressed {
                self.yHoldFired = false
                // Reusing the repeat-timer table rather than another stored property: it is already
                // invalidated on detach, so a pad that disconnects mid-hold cannot leave one armed.
                self.repeatTimers["y.hold"] = Timer.scheduledTimer(
                    withTimeInterval: Self.holdDelay, repeats: false
                ) { [weak self] _ in
                    guard let self else { return }
                    self.yHoldFired = true
                    self.emit(.radial)
                }
            } else {
                self.endRepeat("y.hold")
                if !self.yHoldFired { self.emit(.paste) }
            }
        }
        onPress(pad.buttonX,        .remove)
        onPress(pad.rightThumbstickButton, .markCorner)
        onPress(pad.leftThumbstickButton,  .rightClick)
        // Menu (☰), right of Share — a held modifier now, not a one-shot. Its old job (bring our
        // app forward) is gone: the View button left of Share already toggles that, so this was a
        // second button doing the same thing.
        pad.buttonMenu.pressedChangedHandler = { [weak self] _, _, pressed in
            self?.emit(pressed ? .menuModDown : .menuModUp)
        }
        // `buttonOptions` is the View button. Verified present on this pad — the probe
        // reported Button Share, Button Home and Button Options as distinct elements.
        onPress(pad.buttonOptions,  .freeMode)
        // LB is the app-actions modifier when held, and still a section step when tapped. RB alone
        // now owns the app switcher, which freed LB for this — the switcher never needed both
        // bumpers, since the D-pad already moves its highlight.
        pad.leftShoulder.pressedChangedHandler = { [weak self] _, _, pressed in
            self?.emit(pressed ? .appModDown : .appModUp)
        }
        // RB IS THE MEDIA MODIFIER NOW, because Share is unreachable.
        //
        // Share was the right button on paper — the one thing on the pad with no other job — and it
        // worked for 164 real presses. Then it stopped, and it stops at the OS: with this app killed
        // entirely, a bare process saw Ⓐ, Ⓑ, Menu, View and the triggers arrive while Share produced
        // NOTHING across a two-minute window of deliberate pressing. Nothing readable in
        // com.apple.GameController explains it, and no screenshots appear, so it is not the capture
        // binding either. A button the OS silently keeps is not a button we can build on.
        //
        // RB mirrors LB exactly: tap is the section step it always was, hold is a modifier. That
        // symmetry is the reason to pick it over another chord — LB holds app actions, RB holds
        // media, and there is nothing new to remember.
        pad.rightShoulder.pressedChangedHandler = { [weak self] _, _, pressed in
            // Logged unconditionally. The physical press is the ONE link a synthetic intent cannot
            // exercise — MCW_PAD_TEST injects the intent and skips the binding entirely — so
            // without this line a report of "still broken" cannot be told apart from "the build
            // never ran" or "the pad was asleep". One press should now be unambiguous.
            Diag.log("pad: RB \(pressed ? "down" : "up")")
            self?.emit(pressed ? .mediaModDown : .mediaModUp)
        }
        // Share is the only unbound button on the pad (probe: 26 buttons, Share and the
        // system-intercepted guide the sole free ones), so it is where media control goes. It is
        // reached through the physicalInputProfile rather than a GCExtendedGamepad property
        // because the profile is where it is exposed — the key string is the one the probe printed.
        profile = controller.physicalInputProfile
        if let share = profile?.buttons["Button Share"] {
            share.pressedChangedHandler = { [weak self] _, _, pressed in
                Diag.log("pad: Share \(pressed ? "down" : "up")")
                self?.emit(pressed ? .mediaModDown : .mediaModUp)
            }
            Diag.log("pad: Share bound")
        } else {
            Diag.log("pad: no Share button on this controller — media control unavailable")
        }

        // Analog triggers drive the indicator continuously; engagement is a
        // hysteretic threshold so it cannot chatter.
        // Left stick scrolls the reading surface. Reported as a raw axis value —
        // the scroller applies it per frame, since a stick held still emits no
        // further events but should keep scrolling.
        pad.leftThumbstick.valueChangedHandler = { [weak self] _, _, y in
            self?.stick(y)
        }
        // Right stick drives the pointer directly — the escape hatch for anything the
        // AX tree cannot see or labels uselessly. Both axes, raw, applied per frame by
        // the driver for the same reason as the left stick: a stick held still emits no
        // further events but should keep moving.
        pad.rightThumbstick.valueChangedHandler = { [weak self] _, x, y in
            self?.rightStick(x, y)
        }

        bindTrigger(pad.leftTrigger,  key: "LT", kind: .talk, controller: controller)
        bindTrigger(pad.rightTrigger, key: "RT", kind: .dictate, controller: controller)
        // The handle engines carry notifications: the main rumble motors, felt across the whole
        // grip rather than only under a finger resting on a trigger.
        //
        // I once removed these, suspecting that four engines on one controller made each
        // createEngine invalidate the last. That was wrong — the real cause was the transport.
        // Haptics are silent on this pad over Bluetooth LE and work over USB-C, verified by
        // playing every locality standalone. Four engines create, start, and play fine.
        prepareHaptics(for: "rightHandle", locality: .rightHandle, on: controller)
        prepareHaptics(for: "leftHandle",  locality: .leftHandle,  on: controller)
    }

    private func bindTrigger(_ input: GCControllerButtonInput, key: String,
                             kind: PadTrigger, controller: GCController) {
        prepareHaptics(for: key, locality: key == "LT" ? .leftTrigger : .rightTrigger,
                       on: controller)
        input.valueChangedHandler = { [weak self] _, value, _ in
            guard let self else { return }
            let wasEngaged = engaged.contains(key)
            var isEngaged = wasEngaged
            if !wasEngaged, value >= engageAt { isEngaged = true }
            if wasEngaged, value <= releaseAt { isEngaged = false }

            if isEngaged != wasEngaged {
                if isEngaged { engaged.insert(key) } else { engaged.remove(key) }
                // §13 harmony: the detent fires on the same frame as the state
                // change, not after a round trip through Flow.
                pulse(key)
            }
            trigger(kind, value, isEngaged)
        }
    }

    /// One haptic engine per locality, verified available (see FINDINGS / the pad probe): the
    /// controller reports left/right trigger AND left/right handle as independent localities. The
    /// triggers carry the PTT detent, felt under the finger that caused it; the handles carry
    /// notifications, felt whether or not you are touching a trigger.
    private func prepareHaptics(for key: String, locality: GCHapticsLocality,
                                on controller: GCController) {
        guard hapticEngines[key] == nil, let haptics = controller.haptics,
              haptics.supportedLocalities.contains(locality),
              let engine = haptics.createEngine(withLocality: locality) else { return }
        // Keep it alive rather than let it idle-shut-down between uses, and bring it back if the
        // media server resets. The notification engine can sit unused for minutes, which is
        // exactly when a stopped engine turns the next play into a silent no-op.
        engine.isAutoShutdownEnabled = false
        engine.resetHandler = { [weak engine] in try? engine?.start() }
        engine.stoppedHandler = { reason in
            Diag.log("haptic: \(key) engine stopped — reason \(reason.rawValue)")
        }
        try? engine.start()
        hapticEngines[key] = engine
    }

    private func transient(_ time: TimeInterval, _ intensity: Float,
                           _ sharpness: Float) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticTransient, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
        ], relativeTime: time)
    }

    private func play(_ events: [CHHapticEvent], on key: String) {
        guard let engine = hapticEngines[key] else { return }
        // Start before every play. start() on a running engine is a cheap no-op; on one that has
        // stopped — idle, app backgrounded, media reset — it is the difference between a buzz and
        // silence. This is why the earlier "engine ready" log lied: the object was there, the
        // engine was not running.
        do {
            try engine.start()
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            Diag.log("haptic: play on \(key) failed — \(error.localizedDescription)")
        }
    }

    /// The PTT detent: one sharp tick under the trigger.
    private func pulse(_ key: String) {
        play([transient(0, 0.7, 0.9)], on: key)
    }

    /// A run-ended notification on the right handle, so you feel it across the room without
    /// watching the screen. Two distinct feels, matching what the run wants: `.done` is a single
    /// soft bump (finished, nothing needed), `.attention` a firm double (an answer to read, or a
    /// failure) — the same split the screen makes between the card that auto-dismisses and the one
    /// that waits. Right handle because that is where "the agent" lives in the haptic vocabulary;
    /// the left is reserved for messages.
    /// A run-ended notification on the right handle — the main rumble motor, felt across the grip
    /// whether or not a finger is on a trigger.
    ///
    /// `.done` is a single soft bump, `.attention` a firm double: the same split the screen makes
    /// between the card that clears itself and the one that waits. Continuous rather than transient
    /// — both were felt over USB, so this is a choice about feel, not capability: a rumble motor is
    /// an eccentric mass, and a short sustain gives it something to spin up against, which reads as
    /// a deliberate buzz where a tick reads as a click.
    ///
    /// Silent over Bluetooth; needs USB-C. That is the pad, not this code — see CONTROLS.
    func notify(_ notice: AgentNotice) {
        Diag.log("haptic: notify \(notice)"
                 + (hapticEngines["rightHandle"] == nil ? " — no engine (controller connected?)" : ""))
        switch notice {
        case .done:
            play([continuous(0, 0.55, 0.4, 0.12)], on: "rightHandle")
        case .attention:
            play([continuous(0, 1.0, 0.6, 0.16),
                  continuous(0.28, 1.0, 0.6, 0.16)], on: "rightHandle")
        }
    }

    /// A sustained buzz. Transients suit a Taptic Engine's sharp tap; a rumble motor has mass, so a
    /// short duration gives it something to spin up against.
    private func continuous(_ time: TimeInterval, _ intensity: Float,
                            _ sharpness: Float, _ duration: TimeInterval) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticContinuous, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
        ], relativeTime: time, duration: duration)
    }
}
