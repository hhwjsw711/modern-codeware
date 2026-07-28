import GameController

/// Semantic intents, not raw buttons — views never see GameController.
enum PadIntent { case left, right, up, down, select, back, menu, sectionPrev, sectionNext }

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

    init(onIntent: @escaping (PadIntent) -> Void,
         onConnection: @escaping (Bool) -> Void) {
        emit = onIntent
        connection = onConnection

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
        onPress(pad.buttonMenu,     .menu)
        onPress(pad.leftShoulder,   .sectionPrev)
        onPress(pad.rightShoulder,  .sectionNext)
    }
}
