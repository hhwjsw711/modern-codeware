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
private let heroHeight: CGFloat = 196
private let heroGap: CGFloat = 20

struct RootView: View {
    let model: AppModel

    var body: some View {
        // Backdrop sits OUTSIDE the safe-area padding so the wash reaches the
        // screen edges; content stays inside the TV overscan margin.
        ZStack {
            AmbientBackdrop(recent: model.current?.isRecent ?? false)
            VStack(spacing: 0) {
                TopBar(model: model).padding(.horizontal, safeMargin)
                AgentsPage(model: model)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.vertical, 40)

            // Footer floats above the content so shelves scroll UNDER it and
            // blur behind the glass, rather than hard-cutting short of it.
            VStack {
                Spacer()
                FooterBar().padding(.horizontal, safeMargin)
            }
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .background(WindowConfigurator())
        .task { await model.load() }
    }
}

/// Behind-window vibrancy plus a soft status tint.
///
/// `.behindWindow` blending samples what is actually behind the window, which
/// only works if the NSWindow is non-opaque — see WindowConfigurator. An opaque
/// fill here is what made the app look solid: the glass bars were refracting a
/// local gradient rather than the desktop.
private struct AmbientBackdrop: View {
    let recent: Bool
    var body: some View {
        ZStack {
            VisualEffect(material: .underWindowBackground)
            // Kept low so the vibrancy still reads through the tint.
            RadialGradient(
                colors: [(recent ? Color.green : Color.orange).opacity(0.09), .clear],
                center: .init(x: 0.12, y: 0.0), startRadius: 0, endRadius: 900)
            RadialGradient(colors: [Color.blue.opacity(0.06), .clear],
                           center: .init(x: 0.95, y: 0.15), startRadius: 0, endRadius: 780)
        }
        .animation(.easeInOut(duration: 0.5), value: recent)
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
    @Namespace private var ns

    var body: some View {
        GlassEffectContainer(spacing: 18) {
            HStack(spacing: 6) {
                Image(systemName: "lb.rectangle.roundedbottom")
                    .font(.system(size: 20)).foregroundStyle(.tertiary)
                    .padding(.trailing, 2)

                ForEach(Section.allCases) { s in
                    SectionTab(section: s, active: s == model.section)
                        .glassEffectID(s.rawValue, in: ns)
                }

                Image(systemName: "rb.rectangle.roundedbottom")
                    .font(.system(size: 20)).foregroundStyle(.tertiary)
                    .padding(.leading, 2)

                Spacer()

                if model.padConnected {
                    Label("CONTROLLER", systemImage: "logo.xbox")
                        .font(.system(size: 12, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(.green)
                }
                Text("Opus 4.8 · high")
                    .font(.system(size: 14)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
        }
    }
}

private struct SectionTab: View {
    let section: Section
    let active: Bool

    var body: some View {
        HStack(spacing: 8) {
            SectionIcon(section: section)
                .frame(width: 17, height: 17)
            Text(section.label).font(.system(size: 17, weight: active ? .semibold : .regular))
            if let b = section.badge {
                Text("\(b)")
                    .font(.system(size: 12, weight: .bold))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(section == .home ? .orange : Color.secondary.opacity(0.35),
                                in: .capsule)
                    .foregroundStyle(section == .home ? .black : .primary)
            }
        }
        .foregroundStyle(active ? .primary : .secondary)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background {
            if active {
                RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.14))
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(.tint).frame(height: 2.5)
                            .padding(.horizontal, 6)
                    }
            }
        }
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
                .font(.system(size: 15, weight: .semibold))
        }
    }
}

private struct FooterBar: View {
    var body: some View {
        HStack(spacing: 24) {
            Hint("a.circle.fill", tint: .green,  "Open")
            Hint("x.circle.fill", tint: .blue,   "Stop agent")
            Hint("y.circle.fill", tint: .yellow, "Menu")
            Spacer()
            Hint("lt.rectangle.roundedtop", "Talk")
            Hint("rt.rectangle.roundedtop", "Dictate")
            Hint("line.3.horizontal", "Home")
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .padding(.top, 20)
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

    init(_ symbol: String, tint: Color? = nil, _ label: String) {
        self.symbol = symbol; self.tint = tint; self.label = label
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
            .font(.system(size: 21, weight: .regular))
            Text(label)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Content layer (no glass)

private struct AgentsPage: View {
    let model: AppModel

    var body: some View {
        // Explicit gap: the hero and the first shelf header were colliding.
        VStack(spacing: 22) {
            if let err = model.loadError, model.sessions.isEmpty {
                ContentUnavailableView("No sessions",
                    systemImage: "square.stack.3d.up.slash", description: Text(err))
                    .frame(maxHeight: .infinity)
            } else if model.sessions.isEmpty {
                ProgressView("Reading sessions…").frame(maxHeight: .infinity)
            } else {
                ZStack(alignment: .top) {
                    Shelves(model: model)
                    Hero(session: model.current, group: model.focusedGroup)
                        .frame(height: heroHeight)
                        .padding(.horizontal, safeMargin)
                }
            }
        }
        .frame(maxHeight: .infinity)
        .padding(.top, 18)
    }
}

/// One shelf per repo. Up/down changes repo, left/right moves within it —
/// the same spatial model every TV interface uses, and it means ↑↓ finally
/// do something on this screen.
private struct Shelves: View {
    let model: AppModel

    var body: some View {
        ScrollViewReader { outer in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(model.groups.enumerated()), id: \.element.id) { gi, group in
                        Shelf(group: group,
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
            .contentMargins(.top, heroHeight + heroGap, for: .scrollContent)
            .contentMargins(.bottom, 108, for: .scrollContent)
            .scrollIndicators(.never)
            // NOT scrollClipDisabled: on the vertical axis that lets shelf
            // content draw over the hero above. Scaled cards are handled by the
            // per-shelf vertical padding instead.
            //
            // No vertical fade. Gradient stops are fractions of the container,
            // so a fade wide enough to see was eating ~40px — the top of the
            // first shelf and the bottom shelf's shadow.
            .onChange(of: model.groupIndex) { _, gi in
                guard model.groups.indices.contains(gi) else { return }
                withAnimation(.snappy(duration: 0.3)) {
                    outer.scrollTo(model.groups[gi].id, anchor: .center)
                }
            }
        }
    }
}

private struct Shelf: View {
    let group: ProjectGroup
    let groupIndex: Int
    let activeGroup: Int
    let activeItem: Int

    private var isActive: Bool { groupIndex == activeGroup }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.system(size: 13, weight: .semibold))
                Text(group.project)
                    .font(.system(size: 17, weight: .semibold))
                Text("\(group.sessions.count)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(isActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .padding(.leading, safeMargin + 12)

            ScrollViewReader { inner in
                ScrollView(.horizontal) {
                    HStack(spacing: 14) {
                        ForEach(Array(group.sessions.enumerated()), id: \.element.id) { i, s in
                            SessionCard(session: s, focused: isActive && i == activeItem)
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
                    withAnimation(.snappy(duration: 0.3)) {
                        inner.scrollTo(group.sessions[i].id, anchor: .center)
                    }
                }
            }
        }
        .opacity(isActive ? 1 : 0.62)
        .animation(.easeInOut(duration: 0.2), value: isActive)
    }
}

private struct Hero: View {
    let session: Session?
    let group: ProjectGroup?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let s = session {
                HStack(spacing: 12) {
                    StatePill(recent: s.isRecent)
                    Label(s.project, systemImage: "folder")
                        .font(.system(size: 14)).foregroundStyle(.secondary)
                    if let g = group, g.sessions.count > 1 {
                        Text("· \(g.sessions.count) sessions")
                            .font(.system(size: 14)).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Text(s.relative).font(.system(size: 14)).foregroundStyle(.tertiary)
                }
                Text(s.title)
                    .font(.system(size: 28, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                if !s.lastText.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("LAST SAID")
                            .font(.system(size: 10, weight: .bold)).tracking(1.5)
                            .foregroundStyle(.tertiary)
                        Text(MarkdownPreview.inline(s.lastText))
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Capsule().fill(.tint).frame(width: 3) }
                }
                Spacer(minLength: 0)
                Text(s.activity).font(.system(size: 13)).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(26)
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
            .font(.system(size: 11, weight: .bold)).tracking(1.4)
            .foregroundStyle(recent ? .green : .secondary)
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background((recent ? Color.green : .secondary).opacity(0.16), in: .capsule)
    }
}

private struct SessionCard: View {
    let session: Session
    let focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Circle()
                    .fill(session.isRecent ? .green : Color.secondary.opacity(0.45))
                    .frame(width: 8, height: 8)
                Text(session.relative)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
                Spacer()
                if !session.looksSubstantial {
                    // Marked rather than hidden: a two-turn session is probably
                    // noise, but that is your call, not the app's.
                    Image(systemName: "circle.dotted")
                        .font(.system(size: 10)).foregroundStyle(.tertiary)
                }
            }
            Text(session.title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(2).multilineTextAlignment(.leading)

            // The preview that makes the card worth looking at: what the agent
            // actually last said, not just what the session is called.
            if !session.lastText.isEmpty {
                Text(MarkdownPreview.inline(session.lastText, limit: 180))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(3).multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Text(session.activity)
                .font(.system(size: 11)).foregroundStyle(.tertiary)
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
        .scaleEffect(focused ? 1.07 : 1.0)
        .animation(.snappy(duration: 0.25), value: focused)
    }
}
