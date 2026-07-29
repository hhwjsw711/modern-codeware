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
                // One digest rather than ten .onChange modifiers: the chain of them
                // exceeded the type checker's budget for a single expression.
                .onChange(of: ringKey) { _, _ in pushRing() }
                .onAppear { model.voice = voice; wirePad(); goFullScreen(); voice.requestMicAccess()
                    // The overlay panel is always up: it is the one global surface for the
                    // ring, the voice overlays, and the agent run, so they float over whatever
                    // is in front rather than living in the app window. Transparent when there
                    // is nothing to show, and it ignores the mouse, so it never gets in the way.
                    ring.show(); pushRing()
                    voice.onTranscript = { text, wasCommand in
                        MainActor.assumeIsolated {
                            model.handleTranscript(text, wasCommand: wasCommand)
                        }
                    }
                    Task { await voice.prepare(); await model.router.prepare() }
                    // Self-test hook: MCW_AGENT_TEST=<cwd>[|<prompt>] triggers one agent run
                    // on launch, so the streaming path and its couch view can be verified
                    // without a controller or a voice. Env-gated, so it is inert in normal use.
                    if let spec = ProcessInfo.processInfo.environment["MCW_AGENT_TEST"] {
                        let parts = spec.split(separator: "|", maxSplits: 1).map(String.init)
                        let cwd = parts.first ?? ""
                        let prompt = parts.count > 1 ? parts[1]
                            : "Append one line to README.md saying 'agent was here', then say done."
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            model.agentRun.start(prompt: prompt, cwd: cwd, sessionId: nil)
                        }
                    }
                    // Self-test hook: MCW_TRANSCRIPT_TEST=<utterance> feeds one command through
                    // the REAL routing path (handleTranscript), so the nav-vs-agent decision and
                    // dispatch can be verified without a controller. Delayed so sessions have
                    // loaded and a working directory resolves. Env-gated, inert in normal use.
                    if let text = ProcessInfo.processInfo.environment["MCW_TRANSCRIPT_TEST"] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                            model.handleTranscript(text, wasCommand: true)
                        }
                    } }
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

    /// Everything the overlay renders, flattened. The panel holds a pushed snapshot
    /// instead of observing the model, so each of these has to trigger a push — and
    /// `level` moves at the 30Hz pump, which is what animates the meter.
    private var ringKey: String {
        [String(model.free.focus), String(model.free.targets.count),
         String(model.free.trusted), String(model.free.dismissed),
         String(describing: model.voiceMode), String(describing: voice.asrState),
         voice.liveText, String(voice.level), String(model.triggerPressure),
         model.agentNote ?? "", model.agentAnswer ?? "",
         String(model.free.switcher.count), String(model.free.switcherIndex),
         String(model.free.scrolling), String(model.free.cursorMode),
         // Free-mode engagement and agent-run state gate the panel's chrome and card, so a
         // change in either has to trigger a push.
         String(model.free.active), String(model.agentRun.running), String(model.agentRun.finished)]
            .joined(separator: "|")
    }

    /// The overlay lives in a separate panel, so it has to be handed state
    /// explicitly rather than observing it.
    private func pushRing() {
        // No free-mode guard any more: the panel is always up, so it must be fed even when
        // free mode is off — that is exactly when the voice overlay and agent run need to
        // show over our own app. `active` tells the overlay which parts to draw.
        ring.update(active: model.free.active,
                    target: model.free.focused,
                    appName: model.free.appName,
                    targetCount: model.free.targets.count,
                    trusted: model.free.trusted,
                    voice: VoiceOverlayState(mode: model.voiceMode,
                                             pressure: model.triggerPressure,
                                             waveform: voice.waveform,
                                             transcript: voice.liveText,
                                             transcribing: voice.asrState == .transcribing,
                                             routing: model.routing,
                                             confirmTitle: model.confirmTitle,
                                             dismissTitle: model.dismissTitle),
                    agentNote: model.agentNote,
                    agentAnswer: model.agentAnswer,
                    agentRun: model.agentRun,
                    switcher: model.free.switcher,
                    switcherIndex: model.free.switcherIndex,
                    scrolling: model.free.scrolling,
                    cursorMode: model.free.cursorMode)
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
                case .menu:  model.section = .agents
                // No transcript to confirm — padIntent already claimed Ⓐ if there
                // were one — so on a shelf it means "open what's focused": a
                // session in Claude, or a PR in the browser.
                case .select: model.openSelection()
                case .paste:  model.openDMInSlack()
                case .freeMode: model.toggleFreeMode()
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
            },
            onRightStick: { x, y in
                MainActor.assumeIsolated { model.rightStick(x, y) }
            }
        )
    }
}
