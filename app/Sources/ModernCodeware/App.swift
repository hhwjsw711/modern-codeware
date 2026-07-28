import SwiftUI

@main
struct ModernCodewareApp: App {
    @State private var model = AppModel()
    @State private var pad: ControllerInput?

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .onAppear { wirePad() }
        }
        .windowStyle(.hiddenTitleBar)
    }

    private func wirePad() {
        guard pad == nil else { return }
        pad = ControllerInput(
            // ControllerInput is non-isolated by design; GameController always
            // delivers on the main thread, so assert that rather than hop.
            onIntent: { intent in
                MainActor.assumeIsolated {
                switch intent {
                case .left:  model.move(-1)
                case .right: model.move(1)
                case .sectionPrev: model.cycleSection(-1)
                case .sectionNext: model.cycleSection(1)
                case .menu:  model.section = .home
                default: break
                }
                }
            },
            onConnection: { c in MainActor.assumeIsolated { model.padConnected = c } }
        )
    }
}
