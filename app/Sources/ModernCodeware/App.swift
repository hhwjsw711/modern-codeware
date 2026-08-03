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
                .onAppear { model.voice = voice; wirePad(); voice.requestMicAccess()
                    // The overlay panel is always up: it is the one global surface for the
                    // ring, the voice overlays, and the agent run, so they float over whatever
                    // is in front rather than living in the app window. Transparent when there
                    // is nothing to show, and it ignores the mouse, so it never gets in the way.
                    ring.show(); pushRing()
                    // At launch, NOT at first dispatch. NWListener publishes its port
                    // asynchronously, so starting it inside dispatchAgent meant the first run
                    // read port 0, the sidecar omitted the entire UI section, and the agent
                    // quietly reached for osascript instead — measured: a run that "worked"
                    // without ever calling the API. Starting here means the port is live long
                    // before anything can be spoken.
                    model.wireSpeech()
                    model.uiControl.start()
                    model.startStallWatchdog()
                    voice.onTranscript = { text, wasCommand in
                        MainActor.assumeIsolated {
                            model.handleTranscript(text, wasCommand: wasCommand)
                        }
                    }
                    Task { await voice.prepare() }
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
                    // Self-test hook: MCW_STICK_TEST=1.0x0.0x1.5 holds the right stick at
                    // that deflection for that many seconds, so the acceleration ramp can be
                    // measured without a thumb. The gesture summary in the log is the result.
                    if let spec = ProcessInfo.processInfo.environment["MCW_STICK_TEST"] {
                        let n = spec.split(separator: "x").compactMap { Double($0) }
                        if n.count == 3 {
                            let ticks = Int(n[2] * 60)
                            for i in 0...ticks {
                                DispatchQueue.main.asyncAfter(
                                    deadline: .now() + 3.0 + Double(i) / 60) {
                                    // The last tick releases, which is what ends the gesture and
                                    // prints the summary.
                                    let done = i == ticks
                                    model.rightStick(done ? 0 : Float(n[0]),
                                                     done ? 0 : Float(n[1]))
                                }
                            }
                        }
                    }
                    // Self-test hook: MCW_STYLE_TEST=<sentence> arms the rewrite and pushes the
                    // sentence through the REAL dictation path. The toggle itself needs RT held and
                    // an analog trigger cannot be synthesised, so this is the only way to exercise
                    // the app's own call — bundle resource lookup, JSON, and the failure branch —
                    // rather than just the sidecar from a shell.
                    if let text = ProcessInfo.processInfo.environment["MCW_STYLE_TEST"] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                            model.armStyleForTest()
                            model.handleTranscript(text, wasCommand: false)
                        }
                    }
                    // Self-test hook: MCW_SNAPSHOT=<dir> renders every overlay surface to a PNG and
                    // exits. The only way anyone without Screen Recording can SEE this UI.
                    if let dir = ProcessInfo.processInfo.environment["MCW_SNAPSHOT"] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            OverlaySnapshots.write(to: dir)
                            // Quits itself. A snapshot run is not a session — leaving it up would
                            // put a second console on the pad alongside the real one.
                            NSApp.terminate(nil)
                        }
                    }
                    // Self-test hook: MCW_MD_TEST logs the parsed block structure of a sample.
                    if ProcessInfo.processInfo.environment["MCW_MD_TEST"] != nil {
                        MarkdownDocument.selfTest()
                    }
                    // Self-test hook: MCW_SPOKEN_TEST logs what a markdown sample reduces to as
                    // speech, without spending a request on saying it.
                    if ProcessInfo.processInfo.environment["MCW_SPOKEN_TEST"] != nil {
                        SpokenText.selfTest()
                    }
                    // Self-test hook: MCW_SYNTAX_TEST names the colour of every token in a sample.
                    // The one feature whose output a log cannot otherwise show — it is entirely
                    // about hue, and "it rendered" says nothing about whether the right words got
                    // the right one.
                    // A value of "1" runs the canned samples; anything longer is treated as real
                    // markdown to parse and colour, so an actual agent answer can be checked.
                    if let spec = ProcessInfo.processInfo.environment["MCW_SYNTAX_TEST"] {
                        if spec.count > 1 { SyntaxHighlight.report(markdown: spec) }
                        else { SyntaxHighlight.selfTest() }
                    }
                    // Self-test hook: MCW_SPEAK_TEST=<markdown> pushes text through the REAL speech
                    // path — render, synthesise, play — so the pipeline can be heard and its
                    // latency measured without an agent run or a controller.
                    if let text = ProcessInfo.processInfo.environment["MCW_SPEAK_TEST"] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            model.speech.feed(text)
                            model.speech.flush()
                        }
                    }
                    // Self-test hook: MCW_SECTION=chat opens straight to a section, so one can be
                    // exercised without the pad — RB is unreliable for this because free mode
                    // claims the bumpers whenever another app happens to be frontmost, which it
                    // was during the first attempt to test this.
                    if let name = ProcessInfo.processInfo.environment["MCW_SECTION"],
                       let target = Section(rawValue: name) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            model.select(target)
                        }
                    }
                    // Self-test hook: MCW_PAD_TEST=sectionNext,up,back fires synthetic pad
                    // intents through the REAL routing path, 700ms apart, logging what each one
                    // did. Exists because controller routing has now broken four separate times
                    // — Ⓑ on the agent card, D-pad on the DM list, LB/RB in free mode, and the
                    // bumpers dying while the agent thought — and none of it was checkable from
                    // a terminal. Env-gated, inert in normal use.
                    if let spec = ProcessInfo.processInfo.environment["MCW_PAD_TEST"] {
                        let names = spec.split(separator: ",").map {
                            $0.trimmingCharacters(in: .whitespaces)
                        }
                        // A running clock rather than n * 0.7, so `wait:` can stretch the gap
                        // between two presses. A recording needs real duration to be worth
                        // checking, and 700ms of movie proves almost nothing.
                        var t = 4.0
                        for name in names {
                            defer { t += 0.7 }
                            if name.hasPrefix("wait:") {
                                t += Double(name.dropFirst(5)) ?? 1
                                continue
                            }
                            // `at:800x400` moves the pointer instead of firing an intent.
                            // Composing a region takes the cursor in two places, and the stick is
                            // the one input a script cannot supply. Separated by `x` rather than a
                            // comma because the spec itself is comma-separated.
                            if name.hasPrefix("at:") {
                                let xy = name.dropFirst(3).split(separator: "x").compactMap {
                                    Double($0)
                                }
                                guard xy.count == 2 else {
                                    Diag.log("pad-test: bad point '\(name)'"); continue
                                }
                                DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                                    model.free.placeCursor(CGPoint(x: xy[0], y: xy[1]))
                                    Diag.log("pad-test: cursor at \(xy[0]),\(xy[1])")
                                }
                                continue
                            }
                            guard let intent = PadIntent(testName: name) else {
                                Diag.log("pad-test: unknown intent '\(name)'"); continue
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                                let before = String(describing: model.section)
                                let claimed = model.padIntent(intent)
                                // The SAME fallback the real handler uses. This was a second copy
                                // covering only the D-pad and bumpers, so a synthetic Ⓨ did nothing
                                // and made a working radial look broken.
                                if !claimed { model.padFallback(intent) }
                                Diag.log("pad-test: \(name) claimed=\(claimed) "
                                         + "section \(before)->\(String(describing: model.section))")
                            }
                        }
                    }
                    // Self-test hook: MCW_TRANSCRIPT_TEST=<utterance> feeds one command through
                    // the REAL routing path (handleTranscript), so the nav-vs-agent decision and
                    // dispatch can be verified without a controller. Delayed so sessions have
                    // loaded and a working directory resolves. Env-gated, inert in normal use.
                    // SEVERAL utterances, separated by `;;`, each with its own optional `wait:N|`.
                    // One was not enough to test the follow-up queue, whose entire subject is what
                    // a SECOND sentence does while the first is still running — a harness that can
                    // only say one thing cannot reach that at all.
                    if let spec = ProcessInfo.processInfo.environment["MCW_TRANSCRIPT_TEST"] {
                        for part in spec.components(separatedBy: ";;") {
                            var text = part
                            // An optional `wait:N|` prefix, same convention as the pad test's token.
                            // Needed to test anything the pad sets up first: at a fixed 3s this
                            // fired before a synthetic capture existed, so the case worth checking —
                            // a question that arrives after a screenshot — was unreachable.
                            var delay = 3.0
                            if text.hasPrefix("wait:"), let bar = text.firstIndex(of: "|") {
                                let start = text.index(text.startIndex, offsetBy: 5)
                                delay = Double(text[start..<bar]) ?? 3
                                text = String(text[text.index(after: bar)...])
                            }
                            let utterance = text
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                                model.handleTranscript(utterance, wasCommand: true)
                            }
                        }
                    }
                    // Self-test hook: MCW_TILE_TEST=bottom tiles the frontmost window and logs the
                    // resulting frame. The LT chord that normally drives tiling cannot be synthesised
                    // — it needs an analog trigger held — so this is the only way to check the tile
                    // geometry (the y-flip between AX and NSWindow space especially) without a
                    // controller in hand. Env-gated, inert in normal use.
                    if let name = ProcessInfo.processInfo.environment["MCW_TILE_TEST"] {
                        let tile: FreeMode.Tile = switch name {
                            case "left": .left; case "right": .right; default: .full
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                            // Force our own app frontmost so the tile routes through the own-window
                            // (NSWindow, y-up) branch deterministically — trying to hold another
                            // app in front races whatever the machine is actually doing.
                            NSApp.activate(ignoringOtherApps: true)
                            model.free.tileFocusedWindow(tile)
                        }
                    }
                    // Self-test hook: MCW_NOTIFY_TEST=done|attention fires the run-ended cue
                    // through the real path (AgentRun.onNotify → the controller), so the wiring
                    // and the two feels can be checked without waiting on a real agent run.
                    if let which = ProcessInfo.processInfo.environment["MCW_NOTIFY_TEST"] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
                            model.agentRun.onNotify?(which == "done" ? .done : .attention)
                            Diag.log("notify-test: fired \(which)")
                        }
                    }
                    // Self-test hook: MCW_HIDE_TEST=1 hides our own app after making it frontmost,
                    // then logs whether it actually went hidden. Deterministic on self for the same
                    // reason the tile test is — holding another app in front races the machine.
                    if let mode = ProcessInfo.processInfo.environment["MCW_HIDE_TEST"] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                            // "self" activates our app first (deterministic self-hide); anything
                            // else hides whatever the shell has left frontmost — the real path
                            // LT+↓ takes on another app.
                            if mode == "self" { NSApp.activate(ignoringOtherApps: true) }
                            model.free.hideFrontmostApp()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                Diag.log("hide-test: NSApp.isHidden=\(NSApp.isHidden)")
                            }
                        }
                    } }
        }
        .windowStyle(.hiddenTitleBar)
    }

    /// Everything the overlay renders, flattened. The panel holds a pushed snapshot
    /// instead of observing the model, so each of these has to trigger a push — and
    /// `level` moves at the 30Hz pump, which is what animates the meter.
    private var ringKey: String {
        // Split into three sub-expressions on purpose. As one literal this exceeded the type
        // checker's budget — the same failure the comment above records, hit again by adding
        // two elements. Keep them grouped rather than appending to whichever is shortest.
        let ring: [String] = [
            String(model.free.focus), String(model.free.targets.count),
            String(model.free.trusted), String(model.free.dismissed),
            String(model.free.scrolling), String(model.free.cursorMode),
            String(model.free.switcher.count), String(model.free.switcherIndex),
            String(model.free.switcherShowsAll),
            String(model.appCardVisible), model.appFlash, String(model.paletteOpen),
            String(model.radialOpen), String(model.radialIndex),
            model.settings.model, model.settings.effort, String(model.settings.speak),
            String(model.settings.speed), String(model.settings.swear),
            // The history list, INCLUDING the entry count: favouriting a row while the favourites
            // view is showing changes what is on screen without moving the index, and a digest
            // that missed it would leave the removed row drawn until something else happened.
            String(model.dictations.open), String(model.dictations.index),
            String(model.dictations.showsFavourites), String(model.dictations.visible.count),
            model.queuedPrompt ?? "",
            // The band follows the pointer, so its position has to drive a push.
            String(describing: model.free.captureCorner), String(Int(model.free.cursor.x)),
            String(Int(model.free.cursor.y)),
            String(model.free.active),
            // The thumbnail appears and leaves on its own timer, not on a press.
            String(describing: model.free.shot?.id),
            String(describing: model.free.recording?.started),
        ]
        let voiceKey: [String] = [
            String(describing: model.section),
            String(describing: model.voiceMode), String(describing: voice.asrState),
            voice.liveText, String(voice.level), String(model.triggerPressure),
            String(model.styleArmed), String(model.restyling), String(model.styleFailed),
        ]
        // Agent state gates the card, and its scroll offset moves the text inside it.
        let agent: [String] = [
            String(model.agentRun.running), String(model.agentRun.finished),
            String(Int(model.readingScroll)), String(Int(model.readingExtent)),
        ]
        return (ring + voiceKey + agent).joined(separator: "|")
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
                    // Always fed: the panel is the single home for the voice card, on every
                    // screen and over every app.
                    voice: VoiceOverlayState(mode: model.voiceMode,
                                             pressure: model.triggerPressure,
                                             waveform: voice.waveform,
                                             transcript: voice.liveText,
                                             transcribing: voice.asrState == .transcribing,
                                             routing: model.routing,
                                             confirmTitle: model.confirmTitle,
                                             dismissTitle: model.dismissTitle,
                                             styleArmed: model.styleArmed,
                                             restyling: model.restyling,
                                             styleFailed: model.styleFailed),
                    agentRun: model.agentRun,
                    switcher: model.free.switcher,
                    switcherIndex: model.free.switcherIndex,
                    switcherShowsAll: model.free.switcherShowsAll,
                    switcherPerRow: model.free.switcherPerRow,
                    appActions: model.appCardVisible
                        ? AppActions.summary(for: model.free.frontmostBundleID) : [],
                    appFlash: model.appFlash,
                    paletteOpen: model.paletteOpen,
                    radial: model.radialOpen
                        ? model.radialSectors.map { ($0.label, $0.value, $0.symbol) } : [],
                    radialIndex: model.radialIndex,
                    dictationsOpen: model.dictations.open,
                    dictations: model.dictations.visible.map { ($0.text, $0.favourite) },
                    dictationsIndex: model.dictations.index,
                    dictationsFavourites: model.dictations.showsFavourites,
                    queuedPrompt: model.queuedPrompt ?? "",
                    captureCorner: model.free.captureCorner,
                    cursorPoint: model.free.cursor,
                    shot: model.free.shot,
                    recording: model.free.recording,
                    scrolling: model.free.scrolling,
                    cursorMode: model.free.cursorMode,
                    agentScroll: model.readingScroll,
                    onAgentExtent: { model.reportReadingExtent($0) })
    }

    private func wirePad() {
        guard pad == nil else { return }
        pad = ControllerInput(
            // ControllerInput is non-isolated by design; GameController always
            // delivers on the main thread, so assert that rather than hop.
            onIntent: { intent in
                MainActor.assumeIsolated {
                if model.padIntent(intent) { return }
                model.padFallback(intent)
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
        // The controller is the thing that can reach you when you are not looking, so a finished
        // run rumbles it. Wired here because this is the one place holding both the run and the
        // pad; AgentRun stays unaware a controller exists at all.
        model.agentRun.onNotify = { [pad] notice in pad?.notify(notice) }
    }
}
