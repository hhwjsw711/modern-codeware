import AppKit
import SwiftUI

/// A borderless, non-activating panel that draws over other applications.
///
/// `.nonactivatingPanel` is the load-bearing part: an ordinary window steals focus
/// when shown, which changes the frontmost app and therefore the AX target we are
/// trying to point at. The overlay would destroy the thing it is annotating.
///
/// `.screenSaver` level keeps it above normal windows including full-screen ones,
/// and `.canJoinAllSpaces` means switching Spaces does not leave it behind.
@MainActor
final class FocusRingPanel {
    private var panel: NSPanel?
    private let host = NSHostingView(rootView: AnyView(EmptyView()))

    func show() {
        if panel == nil { build() }
        panel?.orderFrontRegardless()   // not makeKey — that would activate us
    }

    func hide() { panel?.orderOut(nil) }

    func update(target: FreeMode.Target?, appName: String, voice: VoiceOverlayState?) {
        guard let screen = NSScreen.main else { return }
        panel?.setFrame(screen.frame, display: false)
        host.rootView = AnyView(
            FreeModeOverlay(target: target, appName: appName,
                            screenHeight: screen.frame.height, voice: voice)
        )
    }

    private func build() {
        let p = NSPanel(contentRect: NSScreen.main?.frame ?? .zero,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .screenSaver
        p.ignoresMouseEvents = true          // purely an annotation, never a target
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = host
        panel = p
    }
}

/// Enough voice state for the overlay to render without reaching into the model.
struct VoiceOverlayState: Equatable {
    var mode: VoiceMode
    var pressure: Float
    var waveform: [Float]
    var transcript: String
    var transcribing: Bool
}

private struct FreeModeOverlay: View {
    let target: FreeMode.Target?
    let appName: String
    let screenHeight: CGFloat
    let voice: VoiceOverlayState?

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear

            if let target {
                let r = flipped(target.frame)
                RoundedRectangle(cornerRadius: 7)
                    .stroke(.tint, lineWidth: 3)
                    .background {
                        RoundedRectangle(cornerRadius: 7).fill(.tint.opacity(0.14))
                    }
                    .frame(width: r.width, height: r.height)
                    .position(x: r.midX, y: r.midY)
                    .shadow(color: .black.opacity(0.5), radius: 10)
                    .animation(.spring(duration: 0.22, bounce: 0), value: target.id)

                if !target.label.isEmpty {
                    Text(target.label)
                        .optical(13, .semibold)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(.black.opacity(0.8), in: .capsule)
                        .foregroundStyle(.white)
                        .position(x: r.midX, y: max(14, r.minY - 14))
                        .animation(.spring(duration: 0.22, bounce: 0), value: target.id)
                }
            }

            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .optical(12, .semibold)
                    Text("FREE MODE · \(appName.uppercased())")
                        .optical(12, .bold).tracking(0.8)
                    Text("☰ home").optical(12).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.black.opacity(0.72), in: .capsule)
                .foregroundStyle(.white)

                if let voice {
                    VoiceOverlay(mode: voice.mode, pressure: voice.pressure,
                                 waveform: voice.waveform, transcript: voice.transcript,
                                 transcribing: voice.transcribing,
                                 scroll: 0, onExtent: { _ in })
                }
            }
            .padding(.top, 22)
        }
        .ignoresSafeArea()
    }

    /// AX reports screen coordinates with a top-left origin; AppKit uses bottom-left.
    /// Getting this wrong puts the ring exactly as far off as it is down the screen,
    /// which looks like a random offset rather than a flipped axis.
    private func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.origin.x, y: screenHeight - rect.origin.y - rect.height,
               width: rect.width, height: rect.height)
    }
}
