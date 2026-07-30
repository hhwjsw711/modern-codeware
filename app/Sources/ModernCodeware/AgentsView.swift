import SwiftUI
import AppKit

// ─────────────────────────────────────────────────────────────────
//  Glass belongs to the NAVIGATION layer only (WWDC25). Top bar and
//  footer get .glassEffect(); the hero and cards are content and use
//  ordinary fills. Applying glass to content is the one hard rule.
// ─────────────────────────────────────────────────────────────────

/// TV overscan margin. Applied per-child, not to the root stack: the shelves
/// need to be full-bleed so a focused card's shadow can spill into the margin
/// instead of being clipped by the container edge.
let safeMargin: CGFloat = 48
/// The hero's reading area is a FIXED height. Sizing it to content meant every
/// change of focus resized the hero and shifted every shelf beneath it — layout
/// shift on every press is worse than some empty space on a short message.
///
/// Kept small deliberately. The hero is a glance surface, not a reader: it costs
/// vertical space that shelves want, and anything longer is one stick-push away.
private let heroReadingHeight: CGFloat = 62
private let heroGap: CGFloat = 20

struct RootView: View {
    let model: AppModel
    let voice: VoiceInput

    var body: some View {
        // Backdrop sits OUTSIDE the safe-area padding so the wash reaches the
        // screen edges; content stays inside the TV overscan margin.
        ZStack {
            AmbientBackdrop()
            VStack(spacing: 0) {
                TopBar(model: model, voice: voice).padding(.horizontal, safeMargin)
                AgentsPage(model: model, voice: voice)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 40)

            // Footer floats above the content so shelves scroll UNDER it and
            // blur behind the glass, rather than hard-cutting short of it.
            VStack {
                Spacer()
                FooterBar(model: model).padding(.horizontal, safeMargin)
            }
            .padding(.bottom, 40)

            // Voice cards and agent runs live in the always-up FocusRingPanel, never here:
            // that panel spans every display and floats over every app, so one copy there
            // covers this window too. Rendering a second one inline showed two "Listening"
            // cards side by side whenever this window was visible.
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .background(WindowConfigurator())
        .task { await model.load() }
        // Concurrent with the session load, so the GitHub badge and shelves are
        // ready the moment you tab over rather than fetching on first open.
        .task { await model.loadPRs() }
        .task { await model.slack.start() }
    }
}

/// Behind-window vibrancy, and nothing that carries meaning.
///
/// `.behindWindow` blending samples what is actually behind the window, which
/// only works if the NSWindow is non-opaque — see WindowConfigurator. An opaque
/// fill here is what made the app look solid: the glass bars were refracting a
/// local gradient rather than the desktop.
///
/// The tints are gone. There were two — green-or-orange keyed on whether the focused
/// session was recent, plus a blue one — and over the vibrancy they composited to an
/// olive wash that read as the app's colour rather than as status. Status belongs on the
/// card it describes, where it sits next to the thing it is about; a whole-screen tint is
/// both too vague to decode and too loud to ignore.
private struct AmbientBackdrop: View {
    var body: some View {
        ZStack {
            VisualEffect(material: .underWindowBackground)
            // Neutral depth only: darker toward the bottom so the footer glass has
            // something to separate from. No hue, so it cannot be mistaken for state.
            LinearGradient(colors: [.white.opacity(0.03), .clear, .black.opacity(0.12)],
                           startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }
}

private struct VisualEffect: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        v.isEmphasized = true
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

/// Makes the hosting window transparent so behind-window vibrancy has something
/// to sample. Without this the visual effect view renders as flat grey.
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.isOpaque = false
            w.backgroundColor = .clear
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
        }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

// MARK: - Navigation layer (glass)

private struct TopBar: View {
    let model: AppModel
    let voice: VoiceInput
    @Namespace private var selection

    var body: some View {
        // One ViewThatFits over the whole bar, so tabs and the controller badge
        // collapse in lockstep. Two separate ones let the tabs go icon-only while
        // the badge kept its caption.
        ViewThatFits(in: .horizontal) {
            bar(showLabels: true)
            bar(showLabels: false)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .chromeSurface(corner: 20)
        .animation(.focusMove, value: model.section)
    }

    private func bar(showLabels: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "lb.rectangle.roundedbottom")
                .optical(20).foregroundStyle(.tertiary)

            HStack(spacing: 4) {
                ForEach(Section.allCases) { s in
                    SectionTab(section: s,
                               active: s == model.section,
                               showLabel: showLabels,
                               badge: model.badge(for: s),
                               namespace: selection)
                }
            }

            Image(systemName: "rb.rectangle.roundedbottom")
                .optical(20).foregroundStyle(.tertiary)

            Spacer(minLength: 8)

            status
            controllerBadge(showLabel: showLabels)
        }
    }

    /// Transcription state only. The model and reasoning level used to live here,
    /// but they are per-session settings — they belong in the session's own menu,
    /// not in global chrome where they imply an app-wide mode.
    @ViewBuilder private var status: some View {
        switch voice.asrState {
        case .transcribing:
            // Not shown here: the overlay already says so, and duplicating it puts
            // the same information in two places.
            EmptyView()
        case .failed(let why):
            Label(why, systemImage: "exclamationmark.triangle")
                .optical(12, .semibold).foregroundStyle(.orange)
                .lineLimit(1).frame(maxWidth: 300)
        case .idle:
            if let note = voice.engineNote {
                Label(note, systemImage: "exclamationmark.triangle")
                    .optical(12, .semibold).foregroundStyle(.orange)
                    .lineLimit(1).frame(maxWidth: 300)
            }
        }
    }

    @ViewBuilder private func controllerBadge(showLabel: Bool) -> some View {
        if model.padConnected {
            HStack(spacing: 8) {
                // Sized to match the brand marks beside it. Inside a `Label` the
                // glyph inherits the caption's 12pt and came out visibly smaller
                // than the 17pt Slack and GitHub icons.
                Image(systemName: "logo.xbox")
                    .font(.system(size: 17))
                    .foregroundStyle(.green)
                if showLabel {
                    Text("CONTROLLER")
                        .optical(12, .bold).tracking(0.8)
                        .foregroundStyle(.green)
                        .lineLimit(1).fixedSize()
                }
            }
            .accessibilityLabel("Controller connected")
        }
    }
}

private struct SectionTab: View {
    let section: Section
    let active: Bool
    let showLabel: Bool
    let badge: Int?
    let namespace: Namespace.ID

    var body: some View {
        HStack(spacing: 8) {
            SectionIcon(section: section)
                .frame(width: 17, height: 17)
            if showLabel {
                Text(section.label)
                    .optical(16, active ? .semibold : .regular)
                    .lineLimit(1)
                    .fixedSize()
            }
            if let b = badge {
                Text("\(b)")
                    .optical(12, .bold)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(section == .slack ? AnyShapeStyle(.orange)
                                                 : AnyShapeStyle(.quaternary),
                                in: .capsule)
                    .foregroundStyle(section == .slack ? AnyShapeStyle(.black)
                                                      : AnyShapeStyle(.secondary))
                    .fixedSize()
            }
        }
        .foregroundStyle(active ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background {
            // A neutral capsule that slides between tabs, the way a macOS
            // segmented control reads. No underline — that is a web pattern —
            // and no accent colour, so colour stays reserved for things you can
            // act on. matchedGeometryEffect makes the move continuous and
            // interruptible rather than a cut.
            if active {
                Capsule()
                    .fill(.white.opacity(0.14))
                    .overlay { Capsule().stroke(.white.opacity(0.10), lineWidth: 1) }
                    .matchedGeometryEffect(id: "selectedTab", in: namespace)
            }
        }
        .contentShape(.capsule)
    }
}

/// A clipped container scrolled by an externally supplied offset.
///
/// SwiftUI's `ScrollView` has no path a game controller can drive, so the reading
/// surface is a plain clip plus an offset the left stick moves. It reports its
/// scrollable extent back so the stick can be clamped to real content rather than
/// scrolling into empty space.
struct StickScroll<Content: View>: View {
    let offset: CGFloat
    /// Fixed height, or a ceiling the container grows to.
    ///
    /// The hero is fixed: it sits above the shelves, so resizing it per session
    /// shifts everything below. The voice overlay floats over content and shifts
    /// nothing, so it sizes to its message and only caps for very long ones.
    let height: CGFloat
    let sizesToContent: Bool
    let extent: (CGFloat) -> Void
    @ViewBuilder let content: Content

    @State private var contentHeight: CGFloat = 0

    private var box: CGFloat {
        sizesToContent ? min(max(contentHeight, 1), height) : height
    }
    private var canScrollUp: Bool { offset > 1 }
    private var canScrollDown: Bool { contentHeight - box - offset > 1 }

    var body: some View {
        content
            // Without this the parent's height proposal reaches Text and it
            // ellipsizes to fit instead of laying out tall and being clipped.
            .fixedSize(horizontal: false, vertical: true)
            .background {
                GeometryReader { inner in
                    Color.clear.onChange(of: inner.size.height, initial: true) { _, h in
                        contentHeight = h
                        extent(max(0, h - box))
                    }
                }
            }
            .offset(y: -offset)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: box, alignment: .topLeading)
            .clipped()
            // Soft edges only where content is actually cut off — a fade at an
            // edge with nothing beyond it reads as a rendering artefact.
            .mask(
                LinearGradient(stops: [
                    .init(color: canScrollUp ? .clear : .black, location: 0),
                    .init(color: .black, location: canScrollUp ? 0.075 : 0),
                    .init(color: .black, location: canScrollDown ? 0.925 : 1),
                    .init(color: canScrollDown ? .clear : .black, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            )
    }
}

/// Renders the supplied brand mark when present, else the system symbol.
/// Deliberately not silent: `build.sh` prints which assets are missing, so a
/// blank brand is a build-time fact you can see rather than a runtime surprise.
struct SectionIcon: View {
    let section: Section

    private var assetURL: URL? {
        guard let name = section.brandAsset,
              let base = Bundle.main.resourceURL?.appending(path: "icons/\(name)"),
              FileManager.default.fileExists(atPath: base.path) else { return nil }
        return base
    }

    var body: some View {
        if let url = assetURL, let img = NSImage(contentsOf: url) {
            Image(nsImage: img)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: section.symbol)
                .optical(15, .semibold)
        }
    }
}

private struct FooterBar: View {
    let model: AppModel
    var body: some View {
        // Same failure the top bar had: an overflowing HStack compresses Text
        // rather than dropping content, so every caption broke into a vertical
        // column of letters. Labels first, glyphs only when they will not fit.
        ViewThatFits(in: .horizontal) {
            row(showLabels: true)
            row(showLabels: false)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .chromeSurface(corner: 18)
        .padding(.top, 20)
    }

    private func row(showLabels: Bool) -> some View {
        HStack(spacing: showLabels ? 24 : 18) {
            // Only bindings that actually work. Ⓧ and Ⓨ come back when there is
            // an agent to stop and a menu to open.
            Hint("a.circle.fill", tint: .green, model.footerConfirmTitle,
                 showLabel: showLabels)
            if model.showsDismissHint {
                Hint("b.circle.fill", tint: .red, model.dismissTitle, showLabel: showLabels)
            }
            Spacer(minLength: 12)
            Hint("lt.rectangle.roundedtop", "Talk",    showLabel: showLabels)
            Hint("rt.rectangle.roundedtop", "Dictate", showLabel: showLabels)
            Hint("l.joystick",              "Scroll",  showLabel: showLabels)
            Hint("line.3.horizontal",       "Home",    showLabel: showLabels)
        }
    }
}

/// Button hints use Apple's own controller glyphs rather than hand-drawn
/// circles — `a.circle.fill`, `lt.rectangle.roundedtop`, and friends all ship
/// in SF Symbols, so they carry correct optical weight and align on the text
/// baseline for free. Palette rendering knocks the letter out of the coloured
/// disc instead of stacking a Text on a Circle.
private struct Hint: View {
    private let symbol: String
    private let tint: Color?
    private let label: String
    private let showLabel: Bool

    init(_ symbol: String, tint: Color? = nil, _ label: String, showLabel: Bool = true) {
        self.symbol = symbol; self.tint = tint; self.label = label
        self.showLabel = showLabel
    }

    var body: some View {
        HStack(spacing: 7) {
            Group {
                if let tint {
                    Image(systemName: symbol)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black.opacity(0.82), tint)
                } else {
                    Image(systemName: symbol)
                        .foregroundStyle(.secondary)
                }
            }
            .optical(21, .regular)
            if showLabel {
                Text(label)
                    .optical(14, .medium)
                    .foregroundStyle(.secondary)
                    // Never wrap: a caption broken across lines is worse than a
                    // caption that is absent.
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .accessibilityLabel(label)
    }
}

// MARK: - Content layer (no glass)

private struct AgentsPage: View {
    let model: AppModel
    let voice: VoiceInput

    var body: some View {
        // Explicit gap: the hero and the first shelf header were colliding.
        VStack(spacing: 22) {
            if model.section == .chat {
                ChatPage(model: model)
            } else if model.section == .github {
                GitHubPage(model: model)
            } else if model.section == .slack {
                SlackPage(model: model)
            } else if model.section == .linear {
                LinearPage(model: model)
            } else if let err = model.loadError, model.sessions.isEmpty {
                ContentUnavailableView("No sessions",
                    systemImage: "square.stack.3d.up.slash", description: Text(err))
                    .frame(maxHeight: .infinity)
            } else if model.sessions.isEmpty {
                ProgressView("Reading sessions…").frame(maxHeight: .infinity)
            } else {
                ZStack(alignment: .top) {
                    Shelves(model: model)
                    // No voice card here. The overlay panel is always up and draws it at the
                    // top of the screen, so an inline copy meant two "Listening" cards
                    // whenever this window was visible — which is most of the time. One
                    // surface, one place, everywhere.
                    Hero(session: model.current, group: model.focusedGroup,
                         scroll: model.readingScroll,
                         onExtent: { model.readingExtent = $0 },
                         heroText: model.preview(for: model.current))
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                            model.heroHeight = $0
                        }
                        .padding(.horizontal, safeMargin)
                }
            }
        }
        .frame(maxHeight: .infinity)
        .padding(.top, 18)
    }
}

/// GitHub section: your open PRs, one shelf per repo. Same spatial model as the
/// agent shelves — up/down changes repo, left/right moves within it, Ⓐ opens the
/// PR in the browser — so nothing new has to be learned to read it.
private struct GitHubPage: View {
    let model: AppModel

    var body: some View {
        if let err = model.prError, model.prGroups.isEmpty {
            ContentUnavailableView("No open PRs",
                systemImage: "arrow.triangle.pull", description: Text(err))
                .frame(maxHeight: .infinity)
        } else if model.prGroups.isEmpty {
            ProgressView("Loading pull requests…").frame(maxHeight: .infinity)
        } else {
            PRShelves(model: model)
        }
    }
}

/// One shelf per repo. Up/down changes repo, left/right moves within it —
/// the same spatial model every TV interface uses, and it means ↑↓ finally
/// do something on this screen.
private struct Shelves: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: AppModel

    var body: some View {
        ScrollViewReader { outer in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(model.groups.enumerated()), id: \.element.id) { gi, group in
                        Shelf(group: group,
                              cardPreview: { model.cardPreview(for: $0) },
                              armedForDelete: model.armedForDelete,
                              groupIndex: gi,
                              activeGroup: model.groupIndex,
                              activeItem: model.itemIndex)
                            .id(group.id)
                    }
                }
                // Bottom inset so the last shelf clears the footer bar.
                .padding(.top, 4)
            }
            // Content starts below the hero and ends clear of the footer, but the
            // scroll itself spans the full height — so both clip edges land
            // behind an opaque element rather than in open space.
            .contentMargins(.top, model.heroHeight + heroGap, for: .scrollContent)
            .contentMargins(.bottom, 132, for: .scrollContent)
            .scrollIndicators(.never)
            // NOT scrollClipDisabled: on the vertical axis that lets shelf
            // content draw over the hero above.
            //
            // Top-only fade. A bottom fade is what previously ate the focused
            // card's shadow, so the gradient stays fully opaque from 8% down —
            // the bottom edge is already hidden off-screen behind the footer.
            .mask(
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.35), location: 0.035),
                    .init(color: .black, location: 0.08),
                    .init(color: .black, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            )
            .onChange(of: model.groupIndex) { _, gi in
                guard model.groups.indices.contains(gi) else { return }
                withAnimation(reduceMotion ? nil : .focusMove) {
                    outer.scrollTo(model.groups[gi].id, anchor: .center)
                }
            }
        }
    }
}

private struct Shelf: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let group: ProjectGroup
    let cardPreview: (Session) -> AttributedString
    let armedForDelete: String?
    let groupIndex: Int
    let activeGroup: Int
    let activeItem: Int

    private var isActive: Bool { groupIndex == activeGroup }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .optical(13, .semibold)
                Text(group.project)
                    .optical(17, .semibold)
                Text("\(group.sessions.count)")
                    .optical(13, .medium)
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(isActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .padding(.leading, safeMargin + 12)

            ScrollViewReader { inner in
                ScrollView(.horizontal) {
                    HStack(spacing: 14) {
                        ForEach(Array(group.sessions.enumerated()), id: \.element.id) { i, s in
                            SessionCard(session: s, focused: isActive && i == activeItem,
                                        armed: armedForDelete == s.sessionId,
                                        cardText: cardPreview(s))
                                .id(s.id)
                        }
                    }
                    // Room for the focused card's scale and its shadow.
                    // Leading inset includes the safe margin, so the first card's
                    // shadow has real space to fall into instead of meeting the
                    // container edge.
                    .padding(.horizontal, safeMargin)
                    .padding(.top, 14)
                    .padding(.bottom, 20)
                }
                .scrollIndicators(.never)
                .scrollClipDisabled()
                // Cards dissolve at the shelf edges rather than being sliced,
                // which also signals there is more to scroll. Vertical extent is
                // untouched so the focused card's shadow still escapes.
                .onChange(of: activeItem) { _, i in
                    guard isActive, group.sessions.indices.contains(i) else { return }
                    withAnimation(reduceMotion ? nil : .focusMove) {
                        inner.scrollTo(group.sessions[i].id, anchor: .center)
                    }
                }
            }
        }
        // Opacity, but NOT animated. The compositing group is cheap when static;
        // animating it was the stutter. brightness/saturation avoided the group but
        // crushed already-dark cards to black.
        .opacity(isActive ? 1 : 0.62)
    }
}

private struct Hero: View {
    let session: Session?
    let group: ProjectGroup?
    let scroll: CGFloat
    let onExtent: (CGFloat) -> Void
    /// Parsed once at load, not per shelf change. Parsing 4000 characters of
    /// markdown on the main thread during a scroll animation was the jank.
    let heroText: AttributedString

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let s = session {
                // One meta row rather than three stacked lines. Activity moved up
                // here from its own line, and the LAST SAID label is gone — the
                // accent bar already marks what that text is.
                HStack(spacing: 10) {
                    StatePill(recent: s.isRecent)
                    Label(s.project, systemImage: "folder")
                        .optical(13).foregroundStyle(.secondary)
                    if let g = group, g.sessions.count > 1 {
                        Text("· \(g.sessions.count)").optical(13).foregroundStyle(.tertiary)
                    }
                    Text("·").optical(13).foregroundStyle(.tertiary)
                    Text(s.activity).optical(13).foregroundStyle(.tertiary)
                    Spacer()
                    Text(s.relative).optical(13).foregroundStyle(.tertiary)
                }
                Text(s.title)
                    .optical(22, .semibold)
                    .lineLimit(1).minimumScaleFactor(0.7)
                if !s.lastText.isEmpty {
                    StickScroll(offset: scroll, height: heroReadingHeight,
                                sizesToContent: false, extent: onExtent) {
                        Text(heroText)
                            .optical(15, .medium)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(18)
        .background {
            // Opaque, not a material: this floats over scrolling content and its
            // whole job is to conceal the clip edge.
            RoundedRectangle(cornerRadius: 22)
                .fill(Color(nsColor: .controlBackgroundColor))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 22).stroke(.separator, lineWidth: 1)
        }
    }
}

private struct StatePill: View {
    let recent: Bool
    var body: some View {
        Text(recent ? "RECENT" : "IDLE")
            .optical(11, .bold).tracking(1.4)
            .foregroundStyle(recent ? .green : .secondary)
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background((recent ? Color.green : .secondary).opacity(0.16), in: .capsule)
    }
}

private struct SessionCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: Session
    let focused: Bool
    /// Armed by a first Ⓧ. Says so on the card, because a delete you cannot see coming is a trap
    /// — and the only cue otherwise would be a session vanishing.
    var armed: Bool = false
    let cardText: AttributedString

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Circle()
                    .fill(session.isRecent ? .green : Color.secondary.opacity(0.45))
                    .frame(width: 8, height: 8)
                Text(session.relative)
                    .optical(11, .medium)
                    .foregroundStyle(.tertiary)
                Spacer()
                if !session.looksSubstantial {
                    // Marked rather than hidden: a two-turn session is probably
                    // noise, but that is your call, not the app's.
                    Image(systemName: "circle.dotted")
                        .optical(10).foregroundStyle(.tertiary)
                }
            }
            Text(session.title)
                .optical(15, .semibold)
                .lineLimit(2).multilineTextAlignment(.leading)

            // The preview that makes the card worth looking at: what the agent
            // actually last said, not just what the session is called.
            if !session.lastText.isEmpty {
                Text(cardText)
                    .optical(12, .medium)
                    .foregroundStyle(.secondary)
                    .lineLimit(3).multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            if armed {
                HStack(spacing: 5) {
                    Image(systemName: "x.circle.fill").optical(11)
                    Text("Ⓧ again to delete").optical(11, .semibold)
                }
                .foregroundStyle(.red)
            } else {
                Text(session.activity)
                    .optical(11).foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .frame(width: 248, height: 168, alignment: .topLeading)
        .background(.background.secondary, in: .rect(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .stroke(armed ? AnyShapeStyle(.red)
                              : (focused ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator)),
                        lineWidth: armed || focused ? 2.5 : 1)
        }
        .shadow(color: .black.opacity(focused ? 0.55 : 0), radius: focused ? 16 : 0, y: 12)
        .scaleEffect(focused && !reduceMotion ? 1.07 : 1.0)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .focusScale, value: focused)
        .animation(.focusScale, value: armed)
    }
}

// MARK: - GitHub content layer

/// One shelf per repo, mirroring `Shelves`. No hero above it — a PR's title and
/// state fit on the card, so there is nothing to expand into a reading surface,
/// and dropping the hero gives the shelves the full height.
private struct PRShelves: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: AppModel

    var body: some View {
        ScrollViewReader { outer in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(model.prGroups.enumerated()), id: \.element.id) { gi, group in
                        PRShelf(group: group,
                                groupIndex: gi,
                                activeGroup: model.prGroupIndex,
                                activeItem: model.prItemIndex)
                            .id(group.id)
                    }
                }
                .padding(.top, 4)
            }
            // Clears the top fade band (ends ~6% down) so the first shelf's header and
            // top row sit at full strength at rest, not dimmed inside the gradient.
            .contentMargins(.top, 68, for: .scrollContent)
            .contentMargins(.bottom, 132, for: .scrollContent)
            .scrollIndicators(.never)
            .mask(
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.35), location: 0.02),
                    .init(color: .black, location: 0.06),
                    .init(color: .black, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            )
            .onChange(of: model.prGroupIndex) { _, gi in
                guard model.prGroups.indices.contains(gi) else { return }
                withAnimation(reduceMotion ? nil : .focusMove) {
                    outer.scrollTo(model.prGroups[gi].id, anchor: .center)
                }
            }
        }
    }
}

private struct PRShelf: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let group: PRGroup
    let groupIndex: Int
    let activeGroup: Int
    let activeItem: Int

    private var isActive: Bool { groupIndex == activeGroup }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .optical(13, .semibold)
                Text(group.repo)
                    .optical(17, .semibold)
                Text("\(group.prs.count)")
                    .optical(13, .medium)
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(isActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .padding(.leading, safeMargin + 12)

            ScrollViewReader { inner in
                ScrollView(.horizontal) {
                    HStack(spacing: 14) {
                        ForEach(Array(group.prs.enumerated()), id: \.element.id) { i, pr in
                            PRCard(pr: pr, focused: isActive && i == activeItem)
                                .id(pr.id)
                        }
                    }
                    .padding(.horizontal, safeMargin)
                    .padding(.top, 14)
                    .padding(.bottom, 20)
                }
                .scrollIndicators(.never)
                .scrollClipDisabled()
                .onChange(of: activeItem) { _, i in
                    guard isActive, group.prs.indices.contains(i) else { return }
                    withAnimation(reduceMotion ? nil : .focusMove) {
                        inner.scrollTo(group.prs[i].id, anchor: .center)
                    }
                }
            }
        }
        .opacity(isActive ? 1 : 0.62)
    }
}

private struct PRCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pr: PullRequest
    let focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: pr.isDraft ? "circle.dotted" : "arrow.triangle.pull")
                    .optical(11, .semibold)
                    .foregroundStyle(pr.isDraft ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.green))
                Text("#\(pr.number)")
                    .optical(11, .semibold).monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Text(pr.relative)
                    .optical(11, .medium)
                    .foregroundStyle(.tertiary)
            }
            Text(pr.title)
                .optical(15, .semibold)
                .lineLimit(3).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if pr.isDraft {
                    Text("DRAFT")
                        .optical(10, .bold).tracking(0.8)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Text(pr.repoShort)
                    .optical(11).foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(16)
        .frame(width: 248, height: 168, alignment: .topLeading)
        .background(.background.secondary, in: .rect(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .stroke(focused ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                        lineWidth: focused ? 2.5 : 1)
        }
        .shadow(color: .black.opacity(focused ? 0.55 : 0), radius: focused ? 16 : 0, y: 12)
        .scaleEffect(focused && !reduceMotion ? 1.07 : 1.0)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .focusScale, value: focused)
    }
}
