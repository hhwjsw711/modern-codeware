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
    private let state = OverlayState()
    private lazy var host = NSHostingView(rootView: FreeModeOverlay(state: state))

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

    func update(active: Bool, target: FreeMode.Target?, appName: String, targetCount: Int,
                trusted: Bool, voice: VoiceOverlayState?, agentNote: String?,
                agentAnswer: String?, agentRun: AgentRun?, switcher: [FreeMode.SwitcherEntry],
                switcherIndex: Int, scrolling: Bool, cursorMode: Bool) {
        let desktop = Self.desktop
        panel?.setFrame(desktop, display: false)
        state.desktop = desktop
        state.primaryMaxY = Self.primaryMaxY
        state.active = active
        state.agentRun = agentRun
        state.target = target
        state.appName = appName
        state.targetCount = targetCount
        state.trusted = trusted
        state.voice = voice
        state.agentNote = agentNote
        state.agentAnswer = agentAnswer
        state.switcher = switcher
        state.switcherIndex = switcherIndex
        state.scrolling = scrolling
        state.cursorMode = cursorMode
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

/// Everything the overlay draws, as observable state.
///
/// The panel used to rebuild `host.rootView` on every push. That gave the root a new
/// identity each time, which silently disabled every transition inside it — SwiftUI had
/// nothing stable to animate *from*. Mutating fields on one long-lived object instead is
/// what lets the app picker animate in and the transcript card fade out.
@Observable
@MainActor
final class OverlayState {
    /// Free mode is engaged. Gates the ring and the free-mode HUD chrome; the voice and agent
    /// overlays render regardless, because they are global now — the panel is always up.
    var active = false
    var target: FreeMode.Target?
    var appName = ""
    var targetCount = 0
    var trusted = false
    var voice: VoiceOverlayState?
    var agentNote: String?
    var agentAnswer: String?
    /// A live reference, not a snapshot: AgentRun is @Observable, so the card re-renders as
    /// events stream without pushing every one through OverlayState.
    var agentRun: AgentRun?
    var switcher: [FreeMode.SwitcherEntry] = []
    var switcherIndex = 0
    var scrolling = false
    var cursorMode = false
    var desktop: CGRect = .zero
    var primaryMaxY: CGFloat = 0
}

/// Enough voice state for the overlay to render without reaching into the model.
struct VoiceOverlayState: Equatable {
    var mode: VoiceMode
    var pressure: Float
    var waveform: [Float]
    var transcript: String
    var transcribing: Bool
    var routing: Bool
    var confirmTitle: String
    var dismissTitle: String
}

private struct FreeModeOverlay: View {
    let state: OverlayState

    private var active: Bool { state.active }
    private var agentRun: AgentRun? { state.agentRun }
    private var target: FreeMode.Target? { state.target }
    private var appName: String { state.appName }
    private var targetCount: Int { state.targetCount }
    private var trusted: Bool { state.trusted }
    private var desktop: CGRect { state.desktop }
    private var primaryMaxY: CGFloat { state.primaryMaxY }
    private var voice: VoiceOverlayState? { state.voice }
    private var agentNote: String? { state.agentNote }
    private var agentAnswer: String? { state.agentAnswer }
    private var switcher: [FreeMode.SwitcherEntry] { state.switcher }
    private var switcherIndex: Int { state.switcherIndex }
    private var scrolling: Bool { state.scrolling }
    private var cursorMode: Bool { state.cursorMode }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ring
            hud
            // Centred on the active display rather than stacked under the hint row: it
            // is a modal choice, and modal things belong where the eye already is.
            if !switcher.isEmpty {
                // Centred by a container sized to the display, NOT by .position.
                //
                // .position makes the view it modifies fill its parent and draw its
                // content at a point, so a scale transition anywhere in that chain grows
                // about the *parent's* centre — and the parent here spans both displays.
                // Reordering the modifiers was not enough; the fix is to give the strip a
                // real box to be centred in, whose centre is the screen's centre.
                ZStack { switcherStrip.transition(.card) }
                    .frame(width: activeScreen.width, height: activeScreen.height)
                    .offset(x: activeScreen.minX, y: activeScreen.minY)
            }
            agentOverlay
        }
        .ignoresSafeArea()
        .animation(.cardArrival, value: switcher.count)
        // Same arrival/exit as the app switcher: the thinking chip and the answer card scale
        // and fade in and out on these transitions rather than snapping.
        .animation(.cardArrival, value: agentRun?.running)
        .animation(.cardArrival, value: agentRun?.finished)
    }

    // MARK: Agent

    /// The thinking chip and the answer card, in their OWN top-anchored container rather than
    /// in the HUD stack. In the stack, inserting or removing them reflowed the VStack and the
    /// card visibly slid up/down as it grew — the switcher does not do that because it sits in
    /// its own box and only scales in place. Same box treatment here, pinned to the top.
    @ViewBuilder private var agentOverlay: some View {
        let stage = activeScreen
        if let run = agentRun {
            ZStack(alignment: .top) {
                Color.clear
                Group {
                    if run.running {
                        HStack(spacing: 9) {
                            ClaudeMark(size: 15)
                            Text("thinking…").optical(14, .medium)
                            ProgressView().controlSize(.small).tint(Color.claude)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.black.opacity(0.85), in: .capsule)
                        .overlay { Capsule().stroke(Color.claude.opacity(0.5), lineWidth: 1) }
                        .foregroundStyle(.white)
                        .fixedSize()
                        .transition(.card)
                    } else if run.finished {
                        AgentRunView(run: run).transition(.card)
                    }
                }
                .padding(.top, 70)
            }
            .frame(width: stage.width, height: stage.height, alignment: .top)
            .offset(x: stage.minX, y: stage.minY)
        }
    }

    // MARK: Focus ring

    @ViewBuilder private var ring: some View {
        if let target {
            let r = toPanel(target.frame)
            // Out of the way while you are reading. The ring exists to say what Ⓐ will
            // hit; mid-scroll that is not the question, and a 3pt box over the text is.
            // Hidden outright in cursor mode: the ring would name a target that Ⓐ is
            // no longer going to hit.
            let dim = (scrolling || cursorMode) ? 0.0 : 1.0
            RoundedRectangle(cornerRadius: 7)
                .stroke(.tint, lineWidth: 3)
                .background { RoundedRectangle(cornerRadius: 7).fill(.tint.opacity(0.14)) }
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY)
                .shadow(color: .black.opacity(0.5), radius: 10)
                .opacity(dim)
                .animation(.spring(duration: 0.22, bounce: 0), value: target.id)
                .animation(.easeOut(duration: 0.18), value: dim)

            if !target.label.isEmpty {
                Text(target.label)
                    .optical(13, .semibold)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(.black.opacity(0.8), in: .capsule)
                    .foregroundStyle(.white)
                    .fixedSize()
                    .position(x: r.midX, y: max(14, r.minY - 14))
                    .opacity(dim)
                    .animation(.spring(duration: 0.22, bounce: 0), value: target.id)
                    .animation(.easeOut(duration: 0.18), value: dim)
            }
        }
    }

    // MARK: HUD

    /// Anchored to the display holding the focused element rather than centred in
    /// the panel. The panel spans every display, so centring put the HUD on the seam
    /// between two monitors and it was cut in half.
    @ViewBuilder private var hud: some View {
        let stage = activeScreen
        VStack(spacing: 10) {
            // Free-mode chrome only when free mode is engaged. The panel is always up now, so
            // this must be gated or "FREE MODE" would show over our own app at rest.
            if active {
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
                .fixedSize()

                if !trusted {
                    // Explicit, because the failure is otherwise invisible: AX just
                    // returns an empty tree with no error.
                    VStack(spacing: 4) {
                        Text("Accessibility permission needed").optical(15, .semibold)
                        Text("System Settings › Privacy & Security › Accessibility → enable Modern Codeware")
                            .optical(12).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(.black.opacity(0.85), in: .rect(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).stroke(.orange, lineWidth: 1.5) }
                    .foregroundStyle(.white)
                    .fixedSize()
                } else {
                    // Discoverability: out here there is no menu bar and nothing else
                    // says what the pad does.
                    HStack(spacing: 16) {
                        hint("dpad", "move")
                        // The bumpers hop between open apps out here — no menu bar or
                        // Dock is reachable, so this is the only cue that they do.
                        hint("lb.rectangle.roundedbottom", "app")
                        hint("l.joystick", "scroll")
                        hint("r.joystick", cursorMode ? "cursor ·" : "cursor")
                        // LT was missing entirely, so the one trigger that makes the agent
                        // do anything was undiscoverable and every instruction got spoken
                        // into RT, which only ever places text.
                        hint("lt.rectangle.roundedtop", "ask")
                        hint("a.circle.fill", "click")
                        // Ⓑ clears the ring first and only then reaches the app, so the
                        // caption tracks which of the two it is about to do.
                        hint("b.circle.fill", target == nil ? "esc" : "hide")
                        hint("rt.rectangle.roundedtop", "dictate")
                        hint("y.circle.fill", "paste")
                        hint("rectangle.on.rectangle", "back")
                        hint("line.3.horizontal", "home")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.black.opacity(0.72), in: .capsule)
                    .foregroundStyle(.white)
                    .fixedSize()
                }
            }

            if let agentNote {
                HStack(spacing: 9) {
                    ClaudeMark(size: 15)
                    Text(agentNote).optical(14, .medium)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.black.opacity(0.85), in: .capsule)
                .overlay { Capsule().stroke(Color.claude.opacity(0.55), lineWidth: 1) }
                .foregroundStyle(.white)
                .fixedSize()
            }

            if let agentAnswer {
                HStack(alignment: .top, spacing: 12) {
                    ClaudeMark(size: 21)
                    Text(agentAnswer)
                        .optical(19, .medium)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "b.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black.opacity(0.82), .red)
                        .optical(19)
                }
                .padding(.horizontal, 22).padding(.vertical, 16)
                .frame(width: 660, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background(.black.opacity(0.88), in: .rect(cornerRadius: 22))
                .overlay { RoundedRectangle(cornerRadius: 22).stroke(Color.claude.opacity(0.5), lineWidth: 1) }
                .foregroundStyle(.white)
            }

            if let voice {
                VoiceOverlay(mode: voice.mode, pressure: voice.pressure,
                             waveform: voice.waveform, transcript: voice.transcript,
                             transcribing: voice.transcribing, routing: voice.routing,
                             confirmTitle: voice.confirmTitle,
                             dismissTitle: voice.dismissTitle,
                             scroll: 0, onExtent: { _ in })
            }
        }
        // Top-anchored, NOT centred. `.position` puts a view's CENTRE at the point, so a
        // tall stack — which the agent card makes it — had its centre pinned near the top
        // and its whole upper half ran off the screen. Pin the top instead and let it grow
        // down, the same offset-into-a-stage-sized-box the switcher uses.
        .padding(.top, 70)
        .frame(width: stage.width, height: stage.height, alignment: .top)
        .offset(x: stage.minX, y: stage.minY)
    }

    /// ⌘-Tab for the couch: a row of icons, one highlighted, committed with Ⓐ.
    ///
    /// Deliberately does not activate as the highlight moves. Beyond matching how every
    /// switcher behaves, activating per press did not work at all — macOS ignores
    /// activation requests from an app that is not frontmost, which ours never is out
    /// here.
    private var switcherStrip: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                ForEach(Array(switcher.enumerated()), id: \.element.id) { index, entry in
                    let on = index == switcherIndex
                    Group {
                        if let icon = entry.icon {
                            Image(nsImage: icon).resizable().frame(width: 46, height: 46)
                        } else {
                            Image(systemName: "app.dashed").optical(30)
                        }
                    }
                    .padding(9)
                    .background {
                        RoundedRectangle(cornerRadius: 13)
                            .fill(on ? Color.white.opacity(0.22) : .clear)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 13)
                            .stroke(on ? Color.white.opacity(0.85) : .clear, lineWidth: 2)
                    }
                }
            }
            // The name of the highlighted app only. Captions under every icon turned the
            // strip into a wall of text at 10 feet.
            Text(switcher.indices.contains(switcherIndex) ? switcher[switcherIndex].name : "")
                .optical(16, .semibold)
            HStack(spacing: 16) {
                hint("lb.rectangle.roundedbottom", "prev")
                hint("rb.rectangle.roundedbottom", "next")
                hint("a.circle.fill", "switch")
                hint("b.circle.fill", "cancel")
            }
        }
        .padding(.horizontal, 26).padding(.vertical, 20)
        // The same surface the transcriber uses. Glass is legitimate here under the
        // navigation-layer rule — this is a switcher, not content — and over another
        // app it samples that app, which is what makes it read as floating above it.
        .thickChrome(corner: 26)
        .fixedSize()
    }

    private func hint(_ symbol: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).optical(13)
            Text(label).optical(12).foregroundStyle(.secondary)
        }
    }

    // MARK: Coordinates

    /// Panel-local rect of the display holding the ring; with no target (the global voice
    /// and agent overlays) it falls back to the PRIMARY display — the one at origin (0,0)
    /// with the menu bar, where attention is — rather than `NSScreen.main`, which follows
    /// keyboard focus and on a multi-display setup put the card on the wrong screen, clipped.
    private var activeScreen: CGRect {
        let point = target.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
        let screen = NSScreen.screens.first { candidate in
            guard let point else { return false }
            return axRect(of: candidate).contains(point)
        } ?? NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.main ?? NSScreen.screens[0]
        return toPanel(axRect(of: screen))
    }

    /// A screen's frame expressed in AX space (y measured down from the primary
    /// display's top edge).
    private func axRect(of screen: NSScreen) -> CGRect {
        CGRect(x: screen.frame.minX, y: primaryMaxY - screen.frame.maxY,
               width: screen.frame.width, height: screen.frame.height)
    }

    /// AX → panel-local. Two shifts, and missing either reads as a random offset
    /// rather than a systematic one: the panel's origin can be negative (this
    /// machine's second display starts at x = -1728), and the panel's top edge is
    /// not necessarily the primary display's top edge.
    private func toPanel(_ rect: CGRect) -> CGRect {
        let panelTopInAX = primaryMaxY - desktop.maxY
        return CGRect(x: rect.origin.x - desktop.minX,
                      y: rect.origin.y - panelTopInAX,
                      width: rect.width, height: rect.height)
    }
}
