import SwiftUI
import AppKit

@main
struct ModernCodewareApp: App {
    @State private var model = AppModel()
    @State private var pad: ControllerInput?
    @State private var voice = VoiceInput()
    @State private var ring = FocusRingPanel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model, voice: voice)
                .onChange(of: model.free.active) { _, active in
                    if active { ring.show() } else { ring.hide() }
                }
                .onChange(of: model.free.focus) { _, _ in pushRing() }
                .onChange(of: model.free.targets.count) { _, _ in pushRing() }
                .onChange(of: model.free.trusted) { _, _ in pushRing() }
                .onChange(of: model.free.dismissed) { _, _ in pushRing() }
                .onChange(of: model.agentNote) { _, _ in pushRing() }
                .onChange(of: model.voiceMode) { _, _ in pushRing() }
                .onChange(of: voice.liveText) { _, _ in pushRing() }
                .onChange(of: voice.asrState) { _, _ in pushRing() }
                // The panel holds a snapshot rather than observing the model, so
                // anything that animates has to be pushed as it changes. Level moves
                // at the 30Hz pump and carries the waveform with it — without this
                // the free-mode audiogram froze at whatever it held on entry.
                .onChange(of: voice.level) { _, _ in pushRing() }
                .onChange(of: model.triggerPressure) { _, _ in pushRing() }
                .onAppear { model.voice = voice; wirePad(); goFullScreen(); voice.requestMicAccess()
                    voice.onTranscript = { text, wasCommand in
                        MainActor.assumeIsolated {
                            model.handleTranscript(text, wasCommand: wasCommand)
                        }
                    }
                    Task { await voice.prepare(); await model.router.prepare() } }
        }
        .windowStyle(.hiddenTitleBar)
    }

    /// This is a 10-foot app; windowed is the dev case, not the real one.
    /// Native fullscreen keeps ⌃⌘F working to get back out.
    private func goFullScreen() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard let w = NSApp.windows.first(where: { $0.isVisible }),
                  !w.styleMask.contains(.fullScreen) else { return }
            w.collectionBehavior.insert(.fullScreenPrimary)
            w.toggleFullScreen(nil)
        }
    }

    /// The overlay lives in a separate panel, so it has to be handed state
    /// explicitly rather than observing it.
    private func pushRing() {
        guard model.free.active else { return }
        ring.update(target: model.free.focused,
                    appName: model.free.appName,
                    targetCount: model.free.targets.count,
                    trusted: model.free.trusted,
                    voice: VoiceOverlayState(mode: model.voiceMode,
                                             pressure: model.triggerPressure,
                                             waveform: voice.waveform,
                                             transcript: voice.liveText,
                                             transcribing: voice.asrState == .transcribing,
                                             confirmTitle: model.confirmTitle,
                                             dismissTitle: model.dismissTitle),
                    agentNote: model.agentNote)
    }

    private func wirePad() {
        guard pad == nil else { return }
        pad = ControllerInput(
            // ControllerInput is non-isolated by design; GameController always
            // delivers on the main thread, so assert that rather than hop.
            onIntent: { intent in
                MainActor.assumeIsolated {
                if model.padIntent(intent) { return }
                switch intent {
                case .left:  model.moveItem(-1)
                case .right: model.moveItem(1)
                case .up:    model.moveGroup(-1)
                case .down:  model.moveGroup(1)
                case .sectionPrev: model.cycleSection(-1)
                case .sectionNext: model.cycleSection(1)
                case .menu:  model.section = .home
                case .select: model.confirmTranscript()
                case .back:   model.dismissTranscript()
                default: break
                }
                }
            },
            onConnection: { c in MainActor.assumeIsolated { model.padConnected = c } },
            // The model owns the edge detection, so Flow is only told to
            // start/stop on an actual transition — not on every analog sample
            // while the trigger is merely travelling.
            onTrigger: { kind, pressure, engaged in
                MainActor.assumeIsolated {
                    model.trigger(kind, pressure: pressure, engaged: engaged)
                }
            },
            onLeftStickY: { y in
                MainActor.assumeIsolated { model.leftStick(y) }
            }
        )
    }
}
