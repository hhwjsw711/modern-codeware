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

    func update(target: FreeMode.Target?, appName: String, targetCount: Int,
                trusted: Bool, voice: VoiceOverlayState?) {
        guard let screen = NSScreen.main else { return }
        panel?.setFrame(screen.frame, display: false)
        host.rootView = AnyView(
            FreeModeOverlay(target: target, appName: appName,
                            targetCount: targetCount, trusted: trusted,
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
    let targetCount: Int
    let trusted: Bool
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
                HStack(spacing: 10) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .optical(12, .semibold)
                    Text("FREE MODE · \(appName.uppercased())")
                        .optical(12, .bold).tracking(0.8)
                    if trusted {
                        Text("\(targetCount) targets").optical(12).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.black.opacity(0.78), in: .capsule)
                .foregroundStyle(.white)

                if !trusted {
                    // Explicit, because the failure is otherwise invisible: AX just
                    // returns an empty tree with no error.
                    VStack(spacing: 4) {
                        Text("Accessibility permission needed")
                            .optical(15, .semibold)
                        Text("System Settings › Privacy & Security › Accessibility → enable Modern Codeware")
                            .optical(12).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(.black.opacity(0.85), in: .rect(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).stroke(.orange, lineWidth: 1.5) }
                    .foregroundStyle(.white)
                } else {
                    // Discoverability: there is no menu bar out here and nothing on
                    // screen otherwise says what the pad does.
                    HStack(spacing: 16) {
                        hint("dpad", "move")
                        hint("a.circle.fill", "press")
                        hint("rt.rectangle.roundedtop", "dictate")
                        hint("line.3.horizontal", "home")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.black.opacity(0.72), in: .capsule)
                    .foregroundStyle(.white)
                }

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

    private func hint(_ symbol: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).optical(13)
            Text(label).optical(12).foregroundStyle(.secondary)
        }
    }

    /// AX reports screen coordinates with a top-left origin; AppKit uses bottom-left.
    /// Getting this wrong puts the ring exactly as far off as it is down the screen,
    /// which looks like a random offset rather than a flipped axis.
    private func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.origin.x, y: screenHeight - rect.origin.y - rect.height,
               width: rect.width, height: rect.height)
    }
}
