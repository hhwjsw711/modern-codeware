import GameController
import CoreHaptics

/// Semantic intents, not raw buttons — views never see GameController.
enum PadIntent {
    case left, right, up, down, select, back, menu, sectionPrev, sectionNext
    /// Ⓨ. Free mode only: push the clipboard into whatever holds keyboard focus.
    case paste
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

    /// Engage threshold. A single value in both directions would chatter around
    /// the boundary, so release sits lower than engage.
    private let engageAt: Float = 0.5
    private let releaseAt: Float = 0.35
    private var engaged: Set<String> = []
    private var hapticEngines: [String: CHHapticEngine] = [:]

    init(onIntent: @escaping (PadIntent) -> Void,
         onConnection: @escaping (Bool) -> Void,
         onTrigger: @escaping (PadTrigger, Float, Bool) -> Void,
         onLeftStickY: @escaping (Float) -> Void) {
        emit = onIntent
        connection = onConnection
        trigger = onTrigger
        stick = onLeftStickY

        GCController.shouldMonitorBackgroundEvents = true

        NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, let pad = note.object as? GCController else { return }
            attach(pad)
        }
        NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect, object: nil, queue: .main
        ) { [weak self] _ in self?.connection(false) }

        GCController.controllers().forEach(attach)
        GCController.startWirelessControllerDiscovery {}
    }

    private func attach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        connection(true)

        // Edge-triggered on press only. Named elements, never `pad.buttons` —
        // that collection includes stick-derived pseudo-buttons, so iterating
        // it makes stick deflection register as button presses.
        func onPress(_ button: GCControllerButtonInput?, _ intent: PadIntent) {
            button?.pressedChangedHandler = { [weak self] _, _, pressed in
                if pressed { self?.emit(intent) }
            }
        }
        onPress(pad.dpad.left,      .left)
        onPress(pad.dpad.right,     .right)
        onPress(pad.dpad.up,        .up)
        onPress(pad.dpad.down,      .down)
        onPress(pad.buttonA,        .select)
        onPress(pad.buttonB,        .back)
        onPress(pad.buttonY,        .paste)
        onPress(pad.buttonMenu,     .menu)
        onPress(pad.leftShoulder,   .sectionPrev)
        onPress(pad.rightShoulder,  .sectionNext)

        // Analog triggers drive the indicator continuously; engagement is a
        // hysteretic threshold so it cannot chatter.
        // Left stick scrolls the reading surface. Reported as a raw axis value —
        // the scroller applies it per frame, since a stick held still emits no
        // further events but should keep scrolling.
        pad.leftThumbstick.valueChangedHandler = { [weak self] _, _, y in
            self?.stick(y)
        }

        bindTrigger(pad.leftTrigger,  key: "LT", kind: .talk, controller: controller)
        bindTrigger(pad.rightTrigger, key: "RT", kind: .dictate, controller: controller)
    }

    private func bindTrigger(_ input: GCControllerButtonInput, key: String,
                             kind: PadTrigger, controller: GCController) {
        prepareHaptics(for: key, on: controller)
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

    /// Per-trigger haptics. Verified available: the controller reports
    /// `Left Trigger` and `Right Trigger` as independent localities, so the
    /// detent is felt under the finger that caused it.
    private func prepareHaptics(for key: String, on controller: GCController) {
        guard hapticEngines[key] == nil, let haptics = controller.haptics else { return }
        let locality: GCHapticsLocality = key == "LT" ? .leftTrigger : .rightTrigger
        guard haptics.supportedLocalities.contains(locality),
              let engine = haptics.createEngine(withLocality: locality) else { return }
        try? engine.start()
        hapticEngines[key] = engine
    }

    private func pulse(_ key: String) {
        guard let engine = hapticEngines[key] else { return }
        let event = CHHapticEvent(eventType: .hapticTransient, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.7),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.9),
        ], relativeTime: 0)
        guard let pattern = try? CHHapticPattern(events: [event], parameters: []),
              let player = try? engine.makePlayer(with: pattern) else { return }
        try? player.start(atTime: CHHapticTimeImmediate)
    }
}
