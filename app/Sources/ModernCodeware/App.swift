import SwiftUI
import AppKit

@main
struct ModernCodewareApp: App {
    @State private var model = AppModel()
    @State private var pad: ControllerInput?
    @State private var voice = VoiceInput()

    var body: some Scene {
        WindowGroup {
            RootView(model: model, voice: voice)
                .onAppear { wirePad(); goFullScreen(); voice.requestMicAccess() }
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

    private func wirePad() {
        guard pad == nil else { return }
        pad = ControllerInput(
            // ControllerInput is non-isolated by design; GameController always
            // delivers on the main thread, so assert that rather than hop.
            onIntent: { intent in
                MainActor.assumeIsolated {
                switch intent {
                case .left:  model.moveItem(-1)
                case .right: model.moveItem(1)
                case .up:    model.moveGroup(-1)
                case .down:  model.moveGroup(1)
                case .sectionPrev: model.cycleSection(-1)
                case .sectionNext: model.cycleSection(1)
                case .menu:  model.section = .home
                default: break
                }
                }
            },
            onConnection: { c in MainActor.assumeIsolated { model.padConnected = c } },
            onTrigger: { kind, pressure, engaged in
                MainActor.assumeIsolated {
                    let wasIdle = model.voiceMode == .idle
                    model.trigger(kind, pressure: pressure, engaged: engaged)
                    // Flow only needs the edges, not every analog sample.
                    if engaged, wasIdle { voice.beginDictation() }
                    if !engaged, model.voiceMode == .idle || {
                        if case .parsed = model.voiceMode { return true } else { return false }
                    }() { voice.endDictation() }
                }
            }
        )
    }
}
