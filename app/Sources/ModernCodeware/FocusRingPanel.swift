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
                trusted: Bool, voice: VoiceOverlayState?,
                agentRun: AgentRun?, switcher: [FreeMode.SwitcherEntry],
                switcherIndex: Int, switcherShowsAll: Bool, switcherPerRow: Int,
                appActions: [(String, String)], appFlash: String, paletteOpen: Bool,
                radial: [(String, String, String)], radialIndex: Int,
                dictationsOpen: Bool, dictations: [(String, Bool)],
                dictationsIndex: Int, dictationsFavourites: Bool, queuedPrompt: String,
                captureCorner: CGPoint?, cursorPoint: CGPoint, shot: FreeMode.Shot?,
                recording: FreeMode.Recording?,
                scrolling: Bool, cursorMode: Bool,
                agentScroll: CGFloat, onAgentExtent: ((CGFloat) -> Void)?) {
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
        state.switcher = switcher
        state.switcherIndex = switcherIndex
        state.switcherShowsAll = switcherShowsAll
        state.switcherPerRow = switcherPerRow
        state.appActions = appActions
        state.appFlash = appFlash
        state.paletteOpen = paletteOpen
        state.radial = radial
        state.radialIndex = radialIndex
        state.dictationsOpen = dictationsOpen
        state.dictations = dictations
        state.dictationsIndex = dictationsIndex
        state.dictationsFavourites = dictationsFavourites
        state.queuedPrompt = queuedPrompt
        state.captureCorner = captureCorner
        state.cursorPoint = cursorPoint
        state.shot = shot
        state.recordingRect = recording?.rect
        state.recordingSince = recording?.started
        state.scrolling = scrolling
        state.cursorMode = cursorMode
        state.agentScroll = agentScroll
        state.onAgentExtent = onAgentExtent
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
    /// A live reference, not a snapshot: AgentRun is @Observable, so the card re-renders as
    /// events stream without pushing every one through OverlayState.
    var agentRun: AgentRun?
    var switcher: [FreeMode.SwitcherEntry] = []
    var switcherIndex = 0
    var switcherShowsAll = false
    var switcherPerRow = 8
    /// LB held: this app's chords, and the last result. On screen because a per-app chord that is
    /// not shown is one you re-learn every week — CONTROLS is explicit that contextual buttons must
    /// be labelled.
    var appActions: [(String, String)] = []
    var appFlash = ""
    /// The Ⓨ radial: its sectors and which one is highlighted.
    var radial: [(String, String, String)] = []   // label, value, sf symbol
    var radialIndex = 0
    /// Whether the list is up, kept SEPARATE from whether it has rows. Deriving one from the
    /// other meant an empty history drew nothing at all, so ☰ + Ⓑ looked like a dead chord on the
    /// one day it mattered most — the first time you press it.
    var dictationsOpen = false
    var dictations: [(String, Bool)] = []         // text, favourited
    var dictationsIndex = 0
    var dictationsFavourites = false
    /// A follow-up spoken mid-run and waiting its turn. Empty when there is none.
    var queuedPrompt = ""
    var paletteOpen = false
    /// A region capture in progress: the first corner, and where the pointer is now. Both are
    /// needed to draw the band, and a band is the whole difference between a usable region select
    /// and pressing a button twice on faith.
    var captureCorner: CGPoint?
    var cursorPoint: CGPoint = .zero
    /// The last capture, while it is still worth showing.
    var shot: FreeMode.Shot?
    /// A recording in flight: the region, and when it started. Both are needed — the outline says
    /// WHAT is being recorded, the clock says it still is.
    var recordingRect: CGRect?
    var recordingSince: Date?
    var scrolling = false
    var cursorMode = false
    /// Left-stick offset for the agent card, and a callback so the card can report how tall
    /// its text is. The panel is a pushed snapshot, so it cannot reach the model directly —
    /// without the callback the model could not clamp the scroll to the real extent.
    var agentScroll: CGFloat = 0
    var onAgentExtent: ((CGFloat) -> Void)?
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
    var styleArmed = false
    var restyling = false
    var styleFailed = false

    /// Mirrors `VoiceOverlay.visible` so the panel can decide which surface owns the
    /// overlay without reserving an empty card-sized frame.
    var isVisible: Bool {
        mode != .idle || transcribing || restyling || !transcript.isEmpty
    }
}

private struct FreeModeOverlay: View {
    let state: OverlayState

    /// Where the radial's highlight actually is, in degrees, unbounded. Held in the view rather
    /// than derived from the index because it has to be able to sit BETWEEN two sectors — that is
    /// what an interruptible spring means (apple-design §3): a press mid-travel retargets from the
    /// live angle instead of restarting from the last committed one.
    @State private var wheelAngle: Double = 0

    private var active: Bool { state.active }
    private var agentRun: AgentRun? { state.agentRun }
    private var target: FreeMode.Target? { state.target }
    private var appName: String { state.appName }
    private var targetCount: Int { state.targetCount }
    private var trusted: Bool { state.trusted }
    private var desktop: CGRect { state.desktop }
    private var primaryMaxY: CGFloat { state.primaryMaxY }
    private var voice: VoiceOverlayState? { state.voice }
    private var switcher: [FreeMode.SwitcherEntry] { state.switcher }
    private var switcherIndex: Int { state.switcherIndex }
    private var showsAll: Bool { state.switcherShowsAll }
    private var switcherSelection: FreeMode.SwitcherEntry? {
        switcher.indices.contains(switcherIndex) ? switcher[switcherIndex] : nil
    }
    private var scrolling: Bool { state.scrolling }
    private var cursorMode: Bool { state.cursorMode }
    private var agentScroll: CGFloat { state.agentScroll }
    private var captureCorner: CGPoint? { state.captureCorner }
    private var cursorPoint: CGPoint { state.cursorPoint }
    private var shot: FreeMode.Shot? { state.shot }
    private var recordingRect: CGRect? { state.recordingRect }
    private var recordingSince: Date? { state.recordingSince }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            // NO RING. It was a focus indicator for a focus the D-pad no longer moves — once the
            // D-pad became the arrow keys, the box marked whatever the accessibility walk happened
            // to adopt, which is not something anyone chose and not what Ⓐ acts on any more. Worse,
            // it drew over an app's OWN selection: in Slack's jump-to it outlined one channel while
            // Slack highlighted another. The tree itself stays for the agent's /targets and
            // click-by-index; it is simply not drawn for the human.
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
            if !state.radial.isEmpty {
                ZStack { radialWheel.transition(.card) }
                    .frame(width: activeScreen.width, height: activeScreen.height)
                    .offset(x: activeScreen.minX, y: activeScreen.minY)
            }
            if state.dictationsOpen {
                ZStack { dictationList.transition(.card) }
                    .frame(width: activeScreen.width, height: activeScreen.height)
                    .offset(x: activeScreen.minX, y: activeScreen.minY)
            }
            appActionCard
            captureBand
            recordBand
            shotPreview
            agentOverlay
        }
        .ignoresSafeArea()
        .animation(.cardArrival, value: switcher.count)
        .animation(.cardArrival, value: shot?.id)
        .animation(.cardArrival, value: recordingSince)
        // A `.transition` does nothing on its own — it only describes HOW a change should be drawn,
        // and something has to declare that the change is animated at all. Both of these carried a
        // transition and neither was listed here, so they snapped in and out while every other
        // surface faded and scaled. Adding a surface means adding its line to this list, which is
        // the sharp edge of driving animation from an explicit value set.
        .animation(.cardArrival, value: state.radial.count)
        .animation(.cardArrival, value: state.dictationsOpen)
        // Third surface missing from this list, found the same way as the other two. Whatever
        // animation the legend appeared to have was incidental — a neighbouring value happening to
        // change on the same frame — which is also why it looked different every time.
        .animation(.cardArrival, value: state.appActions.count)
        // Same arrival/exit as the app switcher: the thinking chip and the answer card scale
        // and fade in and out on these transitions rather than snapping.
        .animation(.cardArrival, value: state.queuedPrompt)
        .animation(.cardArrival, value: agentRun?.running)
        .animation(.cardArrival, value: agentRun?.finished)
    }

    /// This app's chords, along the bottom.
    ///
    /// A row rather than the tall card it started as, and pinned to the bottom bar rather than
    /// floating mid-screen: it is a legend, and a legend belongs at an edge where it covers nothing
    /// you are reading. Same black-pill treatment as the permission notice and the voice card, so
    /// the console keeps one visual language for "the app is telling you something".
    ///
    /// Delayed, not instant — see `appCardVisible`. A chord you know never summons it.
    @ViewBuilder private var appActionCard: some View {
        if !state.appActions.isEmpty {
            let stage = activeScreen
            ZStack(alignment: .bottom) {
                Color.clear
                appActionRow
                    .transition(.card)
                    // Lifted INSIDE the stage box. The padding used to sit outside the frame, where
                    // it made the container taller instead of moving the row — which is why the
                    // legend ended up flush against the screen edge despite asking for 54 points.
                    .padding(.bottom, 96)
            }
            .frame(width: stage.width, height: stage.height)
            .offset(x: stage.minX, y: stage.minY)
        }
    }

    /// The pill itself, separated from its placement.
    ///
    /// The split is the fix, not tidiness. `.transition` was applied partway along the chain and
    /// then wrapped in a stage-sized frame and an offset, so the view SwiftUI actually inserted was
    /// the whole screen-sized box — and scaling THAT about its centre drags a bottom-aligned row
    /// diagonally up and in, which read as the legend sliding in from the left. Exactly the trap the
    /// app switcher documents. The transition now belongs to the pill, inside the box, so it scales
    /// about its own centre and stays put.
    private var appActionRow: some View {
        HStack(spacing: 16) {
            Text(appName.uppercased())
                .optical(11, .bold).tracking(1.1).foregroundStyle(.tertiary)
            ForEach(Array(state.appActions.enumerated()), id: \.offset) { _, entry in
                HStack(spacing: 6) {
                    Image(systemName: entry.0).optical(14)
                    Text(entry.1).optical(13, .medium).foregroundStyle(.secondary)
                }
            }
            if !state.appFlash.isEmpty {
                Text(state.appFlash)
                    .optical(13, .semibold)
                    .foregroundStyle(state.appFlash.hasPrefix("no ")
                                     || state.appFlash == "nothing bound" ? .orange : .white)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 11)
        .background(.black.opacity(0.85), in: .capsule)
        .overlay { Capsule().stroke(.white.opacity(0.12), lineWidth: 1) }
        .foregroundStyle(.white)
        .fixedSize()
    }

    /// The Ⓨ radial — one dial, not four cards in a ring.
    ///
    /// Arranged in a circle because that is what makes it a radial: direction IS the selection, so
    /// the D-pad points AT a sector rather than stepping a cursor toward it. A vertical list would
    /// work identically for a beginner and never get faster.
    ///
    /// IT IS ONE SURFACE. The first version was four detached rounded rects floating on a scrim,
    /// each with its own hardcoded black fill and its own white hairline — which is why it read as
    /// drawn rather than built: it used none of the material language the rest of the console
    /// already speaks, and four separate objects in a ring is a menu pretending to be a dial. A
    /// single plate of the same glass as every other surface here, with the sectors carved into it,
    /// is both more Apple and more honest about what the thing is.
    ///
    /// Each sector shows its CURRENT VALUE, so the wheel answers "what is the model set to" without
    /// changing anything. Ⓐ cycles in place and the wheel stays up, because two steps is common —
    /// reaching opus from haiku is press, press.
    @ViewBuilder private var radialWheel: some View {
        let sectors = state.radial
        if !sectors.isEmpty {
            let outer: CGFloat = 172
            let inner: CGFloat = 78
            let step = 360.0 / Double(sectors.count)
            let mid = (outer + inner) / 2
            // NO SCRIM. It had one on the "dim to focus" reasoning, which applies to a modal task
            // and this is not one — you flick a setting and it is gone, and darkening someone's
            // whole screen for two seconds to do that is a bigger interruption than the thing being
            // interrupted. The app switcher never dimmed anything either, so the dial was the odd
            // surface out. The plate's own shadow and rim are what separate it from what is behind.
            ZStack {
                ZStack {
                    // The plate. Same glass, bright top rim and deep shadow as the voice card and
                    // the answer card, through the same modifier — a corner radius of half the side
                    // is a circle, so this needs no separate circular material.
                    Color.clear
                        .frame(width: outer * 2, height: outer * 2)
                        .thickChrome(corner: outer, dim: 0.22)

                    // Hairlines between sectors, across the ring only so the hub stays open.
                    // Rotated inside a plate-sized box rather than offset and then rotated:
                    // rotation is about a view's own centre, and the box is what puts that centre
                    // on the axis of the dial.
                    ForEach(0 ..< sectors.count, id: \.self) { i in
                        Rectangle()
                            .fill(.white.opacity(0.10))
                            .frame(width: 1, height: outer - inner)
                            .offset(y: -mid)
                            .frame(width: outer * 2, height: outer * 2)
                            .rotationEffect(.degrees(Double(i) * step + step / 2))
                    }

                    // ONE highlight that MOVES, rather than four that recolour. The selection is a
                    // single object travelling around the dial, which is what makes it readable at
                    // ten feet: you see where it went, instead of noticing after the fact that a
                    // different card is now filled in.
                    RadialSector(half: step / 2, inner: inner)
                        .fill(Color.accentColor.opacity(0.30))
                        .overlay {
                            RadialSector(half: step / 2, inner: inner)
                                .stroke(Color.accentColor, lineWidth: 1.5)
                        }
                        .frame(width: outer * 2, height: outer * 2)
                        .rotationEffect(.degrees(wheelAngle))

                    ForEach(Array(sectors.enumerated()), id: \.offset) { i, sector in
                        let angle = Angle.degrees(Double(i) * step - 90)
                        VStack(spacing: 5) {
                            Image(systemName: sector.2)
                                .optical(21)
                                .symbolRenderingMode(.hierarchical)
                            Text(sector.1)
                                .optical(17, .semibold)
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                        // Vibrancy over a translucent surface (§12): hierarchical styles rather
                        // than hardcoded white opacities, so contrast follows the material instead
                        // of being guessed against it.
                        .foregroundStyle(i == state.radialIndex
                                         ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .frame(width: 104)
                        .offset(x: cos(angle.radians) * mid, y: sin(angle.radians) * mid)
                    }

                    // The hub names what is selected, so each sector carries only an icon and a
                    // value. Repeating the label on all four made a ring of three-line type blocks,
                    // which is a lot to read for a wheel you are meant to stop reading.
                    VStack(spacing: 3) {
                        Text(sectors[min(state.radialIndex, sectors.count - 1)].0.uppercased())
                            .optical(12, .bold).tracking(1.3)
                        Text("Ⓐ cycle · Ⓑ close")
                            .optical(11).foregroundStyle(.secondary)
                    }
                    .frame(width: inner * 1.7)
                    .multilineTextAlignment(.center)
                }
                // Selection travels on the console's standard critically-damped spring, and it
                // animates from wherever the highlight currently IS — a press mid-flight retargets
                // rather than restarting, which is the difference between a dial and a slideshow.
                .animation(.focusMove, value: wheelAngle)
                .onChange(of: state.radialIndex, initial: true) { _, i in
                    wheelAngle = Self.shortestTurn(from: wheelAngle, to: Double(i) * step)
                }
            }
        }
    }

    /// What you have said before, newest at the top.
    ///
    /// A LIST, not a dial. The radial is a handful of fixed things whose positions you learn; this
    /// is an unbounded pile you actually have to read, and reading is what a vertical list is for.
    /// Same glass and same type scale, so they are obviously the same console.
    ///
    /// Windowed rather than scrolled: eight rows around the selection, recomputed as it moves. A
    /// scroll view would need a proxy to keep the selection visible, and at ten feet the useful
    /// number of rows is however many are legible, which is about this many.
    @ViewBuilder private var dictationList: some View {
        let rows = state.dictations
        let window = 8
        // The selection stays roughly centred until the ends, where the list stops moving and the
        // cursor travels instead — what every list on a TV does, and the reason the last row does
        // not end up alone in the middle of the screen.
        let start = max(0, min(state.dictationsIndex - window / 2, rows.count - window))
        let shown = Array(rows.enumerated())[start ..< min(rows.count, start + window)]
        // No scrim here either, for the reason spelled out on the radial: these float over your
        // work, they do not take it over.
        ZStack {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: state.dictationsFavourites ? "star.fill" : "clock")
                        .optical(12)
                    Text(state.dictationsFavourites ? "FAVOURITES" : "RECENT")
                        .optical(12, .bold).tracking(1.3)
                    Spacer(minLength: 16)
                    Text("Ⓐ paste · Ⓨ favourite · Ⓧ "
                         + (state.dictationsFavourites ? "recent" : "favourites") + " · Ⓑ close")
                        .optical(11).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.bottom, 12)

                // Say so, rather than drawing an empty card. Nothing here is the NORMAL state on
                // the first press and after every prune, and a chord that opens a blank rectangle
                // is indistinguishable from one that is broken.
                if rows.isEmpty {
                    Text(state.dictationsFavourites
                         ? "Nothing favourited yet — press Ⓨ on a row in Recent."
                         : "Nothing dictated yet. Hold RT, speak, then Ⓐ to keep it.")
                        .optical(14).foregroundStyle(.secondary)
                        .padding(.horizontal, 12).padding(.vertical, 14)
                }

                ForEach(shown, id: \.offset) { i, row in
                    let selected = i == state.dictationsIndex
                    HStack(spacing: 10) {
                        // The star holds its slot whether lit or not, so every row's text starts at
                        // the same x. A column that shifts as you scroll is the kind of small
                        // wrongness that reads as unfinished.
                        Image(systemName: row.1 ? "star.fill" : "star")
                            .optical(12)
                            .foregroundStyle(row.1 ? AnyShapeStyle(.yellow)
                                                   : AnyShapeStyle(.quaternary))
                        Text(row.0)
                            .optical(15, selected ? .semibold : .regular)
                            .lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(selected ? Color.accentColor.opacity(0.28) : .clear,
                                in: .rect(cornerRadius: 9))
                }

                if rows.count > shown.count {
                    Text("\(rows.count) in all")
                        .optical(11).foregroundStyle(.tertiary)
                        .padding(.top, 10).padding(.horizontal, 12)
                }
            }
            .padding(20)
            .frame(width: 640, alignment: .leading)
            .thickChrome(corner: 22, dim: 0.22)
        }
    }

    /// Absolute angle for sector `i`, chosen within half a turn of where the highlight already is.
    ///
    /// Wrapping is the whole reason this exists: last sector back to first is 90° the short way and
    /// 270° the long way, and a dial that unwinds almost all the way round to move one notch looks
    /// broken. Accumulating an unbounded angle instead of storing 0–360 is what lets the spring
    /// simply travel there.
    private static func shortestTurn(from current: Double, to target: Double) -> Double {
        var delta = (target - current).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        return current + delta
    }

    // MARK: Region capture


    /// The rubber band, drawn while a region capture is half-made.
    ///
    /// Pressing R3 twice with no feedback was pressing a button on faith — you could not see what
    /// would be captured, which is most of what a region selector is for. This is the same idea as
    /// the system's own ⌘⇧4: a live rectangle from the fixed corner to wherever the pointer is,
    /// with its size shown, so the shot is composed before it is taken rather than after.
    @ViewBuilder private var captureBand: some View {
        if let corner = captureCorner {
            let a = toPanel(CGRect(x: corner.x, y: corner.y, width: 0, height: 0))
            let b = toPanel(CGRect(x: cursorPoint.x, y: cursorPoint.y, width: 0, height: 0))
            let r = CGRect(x: min(a.minX, b.minX), y: min(a.minY, b.minY),
                           width: abs(b.minX - a.minX), height: abs(b.minY - a.minY))
            Rectangle()
                .stroke(.white, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                .background(Rectangle().fill(.white.opacity(0.10)))
                .frame(width: max(r.width, 1), height: max(r.height, 1))
                .position(x: r.midX, y: r.midY)
            // Dimensions, pinned just outside the band so it never sits on top of what is being
            // framed.
            Text("\(Int(abs(cursorPoint.x - corner.x))) × \(Int(abs(cursorPoint.y - corner.y)))")
                .optical(13, .semibold).monospacedDigit()
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.8), in: .capsule)
                .foregroundStyle(.white)
                .fixedSize()
                .position(x: r.midX, y: max(r.minY - 16, 12))
        }
    }

    /// The region being recorded, for as long as it is.
    ///
    /// Kept on screen for the same reason the compose band exists: once the band is gone the
    /// rectangle is invisible, and a recording of an area whose edges you cannot see is a
    /// recording you have to guess at. Red and labelled because "this is still running" is the
    /// part that costs something if it is missed.
    @ViewBuilder private var recordBand: some View {
        if let rect = recordingRect, let since = recordingSince {
            let r = toPanel(rect)
            Rectangle()
                .stroke(.red.opacity(0.9), style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                .frame(width: max(r.width, 1), height: max(r.height, 1))
                .position(x: r.midX, y: r.midY)
            // TimelineView rather than a pushed clock: the panel holds a snapshot, and nothing
            // else about a running recording changes, so without its own tick the counter would
            // freeze at 0:00 for the whole take.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = Int(context.date.timeIntervalSince(since).rounded())
                HStack(spacing: 6) {
                    Circle().fill(.red).frame(width: 9, height: 9)
                    Text("REC \(elapsed / 60):\(String(format: "%02d", elapsed % 60))")
                        .optical(13, .semibold).monospacedDigit().foregroundStyle(.white)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.black.opacity(0.8), in: .capsule)
                .fixedSize()
            }
            .position(x: r.midX, y: max(r.minY - 16, 12))
        }
    }

    /// What was just captured, in the corner of the screen it came from.
    ///
    /// The band shows what WILL be taken; this shows what WAS. Without it the second R3 press
    /// produced no visible change at all — the band vanished and that was the whole response, so
    /// a working capture and a failed one looked identical and the only way to tell was to go
    /// and paste somewhere. Deliberately the same shape as the system's screenshot thumbnail,
    /// because that is the behaviour already learned.
    @ViewBuilder private var shotPreview: some View {
        if let shot {
            ZStack(alignment: .bottomTrailing) {
                Color.clear
                ShotCard(shot: shot).padding(32).transition(.shot)
            }
            .frame(width: activeScreen.width, height: activeScreen.height)
            .offset(x: activeScreen.minX, y: activeScreen.minY)
        }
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
                        VStack(spacing: 8) {
                            HStack(spacing: 9) {
                                ClaudeMark(size: 15)
                                Text("thinking…").optical(14, .medium)
                                ProgressView().controlSize(.small).tint(Color.claude)
                            }
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(.black.opacity(0.85), in: .capsule)
                            .fixedSize()
                            // A parked follow-up is state you cannot otherwise see, and invisible
                            // state is how you end up saying the same thing twice. Under the
                            // thinking chip rather than beside it: it is the NEXT thing, and the
                            // reading order should say so.
                            if !state.queuedPrompt.isEmpty {
                                HStack(spacing: 7) {
                                    Image(systemName: "text.line.first.and.arrowtriangle.forward")
                                        .optical(12)
                                    Text("next: \(state.queuedPrompt)")
                                        .optical(13).lineLimit(1).truncationMode(.tail)
                                }
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .frame(maxWidth: 460)
                                .background(.black.opacity(0.85), in: .capsule)
                                .transition(.card)
                            }
                        }
                        .foregroundStyle(.white)
                        .transition(.card)
                    } else if run.finished {
                        // The answer and the thing Noah says about it are one visual
                        // exchange. Keeping the voice card in this stack puts the live
                        // waveform directly below Claude instead of letting two independent
                        // top-anchored overlays draw on top of each other.
                        VStack(spacing: 10) {
                            // An instruction that succeeded gets an acknowledgement, not a
                            // card: you watched it happen, so restating it is one more thing
                            // to dismiss. A question — or any failure — still shows the full
                            // reply, because there the text is the whole point.
                            if run.wantsAnswer || !run.ok {
                                AgentRunView(run: run, scroll: agentScroll,
                                             onExtent: { state.onAgentExtent?($0) })
                            } else {
                                doneChip
                            }
                            if let voice, voice.isVisible {
                                voiceOverlay(voice)
                            }
                        }
                        .transition(.card)
                    }
                }
                .padding(.top, 70)
            }
            .frame(width: stage.width, height: stage.height, alignment: .top)
            .offset(x: stage.minX, y: stage.minY)
        }
    }

    /// The instruction acknowledgement: the thinking chip becomes this, then leaves on its own.
    /// Same shape and position as the chip it replaces, so it reads as that chip settling
    /// rather than as a new thing arriving to be dealt with.
    private var doneChip: some View {
        HStack(spacing: 9) {
            ClaudeMark(size: 15)
            Text("done").optical(14, .medium)
            Image(systemName: "checkmark").optical(12, .semibold).foregroundStyle(.green)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.black.opacity(0.85), in: .capsule)
        .foregroundStyle(.white)
        .fixedSize()
    }

    // MARK: Focus ring — removed
    //
    // There is no ring any more. It marked the accessibility target Ⓐ would press, and both halves
    // of that stopped being true: the D-pad became the arrow keys, so nothing moves the target, and
    // Ⓐ became a click at the pointer, so nothing presses it. What was left was a box around
    // whatever the walk happened to adopt — chosen by nobody, acted on by nothing, and drawn OVER
    // the app's own selection (in Slack's jump-to it outlined one channel while Slack highlighted
    // another). `target` survives because the HUD uses it to pick which display to draw on, and the
    // agent still needs the tree for /targets and click-by-index.

    // MARK: HUD

    /// Anchored to the display holding the focused element rather than centred in
    /// the panel. The panel spans every display, so centring put the HUD on the seam
    /// between two monitors and it was cut in half.
    @ViewBuilder private var hud: some View {
        let stage = activeScreen
        VStack(spacing: 10) {
            // The FREE MODE pill and the hint row are gone — the ring itself says where focus
            // is, and the pad is learned, so a persistent legend was just clutter over the app.
            // The permission notice stays: it is an actionable error, otherwise invisible
            // (AX returns an empty tree with no warning), and only appears when untrusted.
            if active && !trusted {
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
            }

            // A finished Claude answer owns the voice card in `agentOverlay`, directly
            // beneath the message. Every other screen keeps the global HUD position.
            if let voice, !(agentRun?.finished ?? false) {
                voiceOverlay(voice)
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

    private func voiceOverlay(_ voice: VoiceOverlayState) -> some View {
        VoiceOverlay(mode: voice.mode, pressure: voice.pressure,
                     waveform: voice.waveform, transcript: voice.transcript,
                     transcribing: voice.transcribing, routing: voice.routing,
                     confirmTitle: voice.confirmTitle,
                     dismissTitle: voice.dismissTitle,
                     styleArmed: voice.styleArmed, restyling: voice.restyling,
                     styleFailed: voice.styleFailed,
                     scroll: 0, onExtent: { _ in })
    }

    /// ⌘-Tab for the couch: a row of icons, one highlighted, committed with Ⓐ.
    ///
    /// Deliberately does not activate as the highlight moves. Beyond matching how every
    /// switcher behaves, activating per press did not work at all — macOS ignores
    /// activation requests from an app that is not frontmost, which ours never is out
    /// here.
    /// Icons wrap onto rows and scroll vertically.
    ///
    /// One HStack of every entry ran straight off both edges of the screen once Ⓧ could add 124
    /// installed apps — and an off-screen selection is unreachable, not merely ugly. Rows are
    /// capped by width so the strip stays inside the display, and the whole grid scrolls to keep
    /// the highlight visible rather than silently hiding it.
    private var switcherStrip: some View {
        // From the model, not recomputed here: the D-pad moves by this number, so a second copy
        // of the formula would put the highlight on a different tile than the one the arithmetic
        // targeted.
        let perRow = max(state.switcherPerRow, 1)
        // Index carried alongside the entry: an installed app has pid 0, so identity has to be
        // positional or every dimmed tile would look selected at once.
        let indexed = Array(switcher.enumerated())
        let rows = stride(from: 0, to: indexed.count, by: perRow).map { start in
            Array(indexed[start..<min(start + perRow, indexed.count)])
        }
        return VStack(spacing: 10) {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 10) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 10) {
                                ForEach(row, id: \.offset) { i, entry in
                                    tile(entry, index: i)
                                }
                            }
                        }
                    }
                    // The favourite badge is offset OUTSIDE its tile, so without room here the
                    // scroll view clipped the top of every star in the first row.
                    .padding(.top, 8)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 2)
                }
                .scrollIndicators(.never)
                // Sized to the rows that actually exist, capped at five.
                //
                // `maxHeight: 5 * 74` reserved all five rows unconditionally, so a switcher with
                // four running apps drew a tall empty box with one row of icons at the top. A
                // container should be as big as its contents need and no bigger.
                .frame(height: CGFloat(min(rows.count, 5)) * 74)
                .onChange(of: switcherIndex) { _, i in
                    // No anchor: scroll the MINIMUM needed to reveal the tile.
                    //
                    // `.center` scrolled on every single press, because centring a tile that is
                    // already visible still moves the view — so stepping right along row one
                    // dragged the grid down under the highlight and it became impossible to tell
                    // where the selection was. Minimal scrolling leaves the view alone until the
                    // selection actually leaves it.
                    withAnimation(.focusMove) { proxy.scrollTo(i) }
                }
            }
            // The name of the highlighted app only. Captions under every icon turned the
            // strip into a wall of text at 10 feet.
            Text(switcherSelection?.name ?? "")
                .optical(16, .semibold)
            HStack(spacing: 16) {
                hint("lb.rectangle.roundedbottom", "prev")
                hint("rb.rectangle.roundedbottom", "next")
                hint("a.circle.fill", "switch")
                hint("y.circle.fill", "favourite")
                hint("x.circle.fill", showsAll ? "running only" : "show all")
                hint("b.circle.fill", "cancel")
            }
        }
        .padding(.horizontal, 26).padding(.vertical, 20)
        // The same surface the transcriber uses. Glass is legitimate here under the
        // navigation-layer rule — this is a switcher, not content — and over another
        // app it samples that app, which is what makes it read as floating above it.
        .thickChrome(corner: 26)
        .frame(maxWidth: activeScreen.width * 0.86)
    }

    /// One app icon, with its focus ring, favourite badge and dimming.
    private func tile(_ entry: FreeMode.SwitcherEntry, index: Int) -> some View {
        let on = index == switcherIndex
        return Group {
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
        // Installed-but-not-running reads as available rather than active. Dimmed instead of
        // badged: the distinction is "is this already open", and weight says that without adding
        // another glyph to decode.
        .opacity(entry.installed ? 0.45 : 1)
        .overlay(alignment: .topTrailing) {
            if entry.favourite {
                // A badge, not a glowing glyph. Contrast comes from the backing shape rather
                // than from light bleeding off the symbol, which is what a shadow behind a
                // yellow star amounted to.
                Image(systemName: "star.fill")
                    .optical(9)
                    .foregroundStyle(.black.opacity(0.85))
                    .padding(4)
                    .background(Circle().fill(.yellow))
                    .offset(x: 5, y: -5)
            }
        }
        .id(index)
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

/// One captured region, shown the way the system shows its own screenshot preview.
///
/// A thumbnail rather than a checkmark or a toast, because the useful question after a region
/// capture is not "did it work" but "did I frame the right thing" — and only the picture answers
/// that. Failure gets the same card with the reason in place of the image; the previous silence
/// meant a denied permission and a clean capture looked exactly alike.
/// One wedge of the radial: an annular sector centred on straight up, spanning `half` degrees each
/// side of it, from `inner` out to the edge of the frame.
///
/// Annular rather than a pie slice because the hub carries the label of whatever is selected, and a
/// highlight sweeping across that text would make the one word you are reading flicker. Centred on
/// up so that rotating by a whole number of steps lands it on a sector — the rotation is then just
/// "which one", with no phase offset to keep in sync with the layout.
private struct RadialSector: Shape {
    let half: Double
    let inner: CGFloat

    func path(in rect: CGRect) -> Path {
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        var path = Path()
        path.addArc(center: centre, radius: outer,
                    startAngle: .degrees(-90 - half), endAngle: .degrees(-90 + half),
                    clockwise: false)
        path.addArc(center: centre, radius: inner,
                    startAngle: .degrees(-90 + half), endAngle: .degrees(-90 - half),
                    clockwise: true)
        path.closeSubpath()
        return path
    }
}

private struct ShotCard: View {
    let shot: FreeMode.Shot

    /// Longest side of the thumbnail. Big enough to recognise what was grabbed from the couch,
    /// small enough that it stays a receipt rather than becoming the thing you are looking at.
    private let maxSide: CGFloat = 230

    /// Fitted to the region's own aspect, then floored on the short side. A 1600×30 strip scaled
    /// purely by its long side collapses to a few pixels tall and shows nothing, so the thin
    /// dimension is allowed to lie slightly rather than vanish.
    private var thumb: CGSize {
        let w = max(shot.rect.width, 1), h = max(shot.rect.height, 1)
        let scale = maxSide / max(w, h)
        return CGSize(width: max(w * scale, 26), height: max(h * scale, 26))
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 9) {
            Group {
                if let image = shot.image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.medium)
                        .scaledToFill()
                } else {
                    // The reason, where the picture would have been.
                    ZStack {
                        Color.black.opacity(0.55)
                        Image(systemName: "exclamationmark.triangle")
                            .optical(26).foregroundStyle(.white.opacity(0.8))
                    }
                }
            }
            .frame(width: thumb.width, height: thumb.height)
            .clipShape(.rect(cornerRadius: 10))
            // A hairline edge so a capture of something white is still a distinct object against
            // whatever it is floating over, and a shadow to lift it off that background.
            .overlay {
                RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.45), lineWidth: 1)
            }
            // A clip and a still arrive in the same corner looking the same, so the one that
            // moves says so.
            .overlay {
                if shot.motion {
                    Image(systemName: "play.fill")
                        .optical(17)
                        .foregroundStyle(.white)
                        .padding(11)
                        .background(.black.opacity(0.55), in: .circle)
                }
            }
            .shadow(color: .black.opacity(0.45), radius: 14, y: 6)

            // Size and outcome on one line: the dimensions confirm the framing the band promised,
            // and the note is the slot an offered action would occupy later.
            HStack(spacing: 7) {
                Text("\(Int(shot.rect.width)) × \(Int(shot.rect.height))")
                    .monospacedDigit().foregroundStyle(.white)
                Text("·").foregroundStyle(.white.opacity(0.4))
                Text(shot.note).foregroundStyle(.white.opacity(0.75))
            }
            .optical(13, .medium)
            .lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.black.opacity(0.75), in: .capsule)
        }
    }
}

// MARK: Snapshots

/// Render each overlay surface to a PNG, offscreen.
///
/// EXISTS BECAUSE I CANNOT SEE THE SCREEN. Screen Recording is granted to neither the shell nor this
/// app, so `screencapture` and our own /screenshot endpoint both refuse — and in one sitting that
/// produced four defects that compiled, logged correctly and looked wrong: a history list that drew
/// nothing when empty, a legend flush against the screen edge, two surfaces dimming the whole
/// display. Every one was found by Noah looking at it.
///
/// `ImageRenderer` rasterises OUR OWN view hierarchy rather than capturing the display, which is why
/// it needs no permission. It renders the whole overlay per scenario, not each surface alone, so a
/// snapshot also catches two surfaces landing on top of each other.
///
/// WHAT IT CANNOT DO, so it is not mistaken for more than it is: it produces STILL FRAMES. The three
/// animation bugs in that same sitting — a transition attached to the wrong view, two surfaces never
/// declared animated — are invisible here and would still need a real screen recording. This checks
/// layout, presence, contrast, truncation and overlap. Not motion.
///
/// Glass is the other caveat: `.glassEffect` samples a backdrop the offscreen renderer does not
/// have, so plates come out as their dark fill, rim and shadow without the blur. Enough to judge
/// spacing and legibility, not the exact material.
@MainActor
enum OverlaySnapshots {
    /// A stand-in desktop. Snapshotting onto transparency would make every contrast judgement a lie
    /// — white text on nothing always looks fine — so the surfaces sit on something busy and
    /// mid-toned, which is the case they actually have to survive.
    private struct Backdrop: View {
        var body: some View {
            ZStack {
                LinearGradient(colors: [Color(white: 0.16), Color(white: 0.38)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(0..<26, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(.white.opacity(i % 4 == 0 ? 0.22 : 0.09))
                            .frame(width: CGFloat(240 + (i * 137) % 700), height: 11)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(60)
            }
        }
    }

    private static func scenarios() -> [(String, (OverlayState) -> Void)] {
        [
            ("radial", { s in
                s.radial = [("Model", "sonnet", "cpu"), ("Effort", "high", "brain"),
                            ("Speak", "on", "speaker.wave.2.fill"), ("Speed", "1.5×", "forward.fill"),
                            ("Offensive", "on", "flame.fill"), ("New session", "start fresh",
                                                                "plus.bubble")]
                s.radialIndex = 3
            }),
            ("history-recent", { s in
                s.dictationsOpen = true
                s.dictations = [
                    ("noah@fal.ai", true),
                    ("Let's ship the curation backfill behind a flag and watch the first batch", false),
                    ("run the tests and tell me what broke", false),
                    ("1725 Folsom Street, San Francisco, CA 94103", true),
                    ("actually use the existing helper instead of a new one", false),
                ]
                s.dictationsIndex = 1
            }),
            ("history-empty", { s in s.dictationsOpen = true }),
            ("history-favourites", { s in
                s.dictationsOpen = true
                s.dictationsFavourites = true
                s.dictations = [("noah@fal.ai", true),
                                ("1725 Folsom Street, San Francisco, CA 94103", true)]
            }),
            ("app-actions-chrome", { s in
                s.active = true
                s.appName = "Google Chrome"
                s.appActions = AppActions.summary(for: "com.google.Chrome")
            }),
            ("app-actions-flash", { s in
                s.active = true
                s.appName = "Slack"
                s.appActions = AppActions.summary(for: "com.tinyspeck.slackmacgap")
                s.appFlash = "no match for reply nearest"
            }),
        ]
    }

    static func write(to directory: String) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let stage = FocusRingPanel.desktop
        for (name, configure) in scenarios() {
            let state = OverlayState()
            state.desktop = stage
            state.primaryMaxY = FocusRingPanel.primaryMaxY
            // A snapshot process is not AX-trusted — it is a fresh launch that quits in a second —
            // so without this every shot carried the "Accessibility permission needed" banner
            // across the top. That is a fact about the harness, not about the surface being
            // photographed, and leaving it in would train me to ignore a warning that matters.
            state.trusted = true
            configure(state)

            let view = ZStack {
                Backdrop()
                FreeModeOverlay(state: state)
            }
            .frame(width: stage.width, height: stage.height)
            .environment(\.colorScheme, .dark)

            let renderer = ImageRenderer(content: view)
            // Below 1 so the file is a readable size rather than a retina wall. Layout is in points
            // either way, so nothing about the composition changes.
            renderer.scale = 0.7
            guard let image = renderer.nsImage,
                  let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else {
                Diag.log("snapshot: FAILED to render \(name)")
                continue
            }
            let path = directory + "/" + name + ".png"
            do {
                try png.write(to: URL(fileURLWithPath: path))
                Diag.log("snapshot: \(name) → \(path) (\(png.count / 1024)KB)")
            } catch {
                Diag.log("snapshot: could not write \(path) — \(error.localizedDescription)")
            }
        }
        Diag.log("snapshot: done, \(scenarios().count) surfaces")
    }
}
