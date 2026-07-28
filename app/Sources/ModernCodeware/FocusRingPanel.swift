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

    /// Cocoa bounds spanning every display. AX reports one global coordinate space,
    /// so the overlay has to cover all of it — sizing to `NSScreen.main` puts the
    /// ring on the wrong display entirely when there is more than one.
    static var desktop: CGRect {
        NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
    }

    /// AX measures y downward from the top of the PRIMARY display — the one whose
    /// Cocoa origin is (0,0) — not from the top of whichever screen is active.
    static var primaryMaxY: CGFloat {
        NSScreen.screens.first { $0.frame.origin == .zero }?.frame.maxY
            ?? desktop.maxY
    }

    func show() {
        if panel == nil { build() }
        panel?.orderFrontRegardless()   // not makeKey — that would activate us
    }

    func hide() { panel?.orderOut(nil) }

    func update(target: FreeMode.Target?, appName: String, targetCount: Int,
                trusted: Bool, voice: VoiceOverlayState?) {
        let desktop = Self.desktop
        panel?.setFrame(desktop, display: false)
        host.rootView = AnyView(
            FreeModeOverlay(target: target, appName: appName,
                            targetCount: targetCount, trusted: trusted,
                            desktop: desktop, primaryMaxY: Self.primaryMaxY,
                            voice: voice)
        )
    }

    private func build() {
        let p = NSPanel(contentRect: Self.desktop,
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
    let desktop: CGRect
    let primaryMaxY: CGFloat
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
                        hint("l.joystick", "scroll")
                        hint("a.circle.fill", "click")
                        hint("b.circle.fill", "esc")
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

    /// AX → panel-local coordinates.
    ///
    /// Two conversions, and missing either looks like a random offset rather than a
    /// systematic one:
    ///   1. AX measures y downward from the top of the primary display; Cocoa
    ///      measures up from the bottom.
    ///   2. The panel spans all displays, so its own origin may be negative — this
    ///      machine's second display starts at x = -1728 — and the result has to be
    ///      expressed relative to that origin.
    private func flipped(_ rect: CGRect) -> CGRect {
        // SwiftUI inside the panel also grows downward, so the AX y needs only the
        // offset between the panel's top edge and the primary display's top edge —
        // no flip. The x shift handles displays at negative coordinates.
        let panelTopInAX = primaryMaxY - desktop.maxY
        return CGRect(x: rect.origin.x - desktop.minX,
                      y: rect.origin.y - panelTopInAX,
                      width: rect.width, height: rect.height)
    }
}
