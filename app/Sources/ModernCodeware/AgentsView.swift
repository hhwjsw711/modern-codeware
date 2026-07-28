import SwiftUI
import AppKit

// ─────────────────────────────────────────────────────────────────
//  Glass belongs to the NAVIGATION layer only (WWDC25). Top bar and
//  footer get .glassEffect(); the hero and cards are content and use
//  ordinary fills. Applying glass to content is the one hard rule.
// ─────────────────────────────────────────────────────────────────

struct RootView: View {
    let model: AppModel

    var body: some View {
        // Backdrop sits OUTSIDE the safe-area padding so the wash reaches the
        // screen edges; content stays inside the TV overscan margin.
        ZStack {
            AmbientBackdrop(recent: model.current?.isRecent ?? false)
            VStack(spacing: 0) {
                TopBar(model: model)
                AgentsPage(model: model)
                FooterBar()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 48)
            .padding(.vertical, 40)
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
                colors: [(recent ? Color.green : Color.orange).opacity(0.16), .clear],
                center: .init(x: 0.12, y: 0.0), startRadius: 0, endRadius: 900)
            RadialGradient(colors: [Color.blue.opacity(0.11), .clear],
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
                    Label("controller", systemImage: "gamecontroller.fill")
                        .font(.system(size: 14, weight: .medium))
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
            Image(systemName: section.symbol)
                .font(.system(size: 15, weight: .semibold))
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
        VStack(spacing: 0) {
            if let err = model.loadError, model.sessions.isEmpty {
                ContentUnavailableView("No sessions",
                    systemImage: "square.stack.3d.up.slash", description: Text(err))
                    .frame(maxHeight: .infinity)
            } else if model.sessions.isEmpty {
                ProgressView("Reading sessions…").frame(maxHeight: .infinity)
            } else {
                Hero(session: model.current)
                    .frame(maxHeight: .infinity)
                Carousel(model: model)
                    .frame(height: 232)
            }
        }
        .frame(maxHeight: .infinity)
        .padding(.top, 22)
    }
}

private struct Hero: View {
    let session: Session?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let s = session {
                HStack(spacing: 12) {
                    StatePill(recent: s.isRecent)
                    Text(s.project).font(.system(size: 15)).foregroundStyle(.secondary)
                }
                Text(s.title)
                    .font(.system(size: 34, weight: .semibold))
                    .lineLimit(2).minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                VStack(alignment: .leading, spacing: 5) {
                    Text("LAST TOUCHED").font(.system(size: 11, weight: .bold))
                        .tracking(1.6).foregroundStyle(.tertiary)
                    Text(s.relative).font(.system(size: 17)).foregroundStyle(.secondary)
                }
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Capsule().fill(.tint).frame(width: 3)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(32)
        .background(.background.secondary, in: .rect(cornerRadius: 22))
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

private struct Carousel: View {
    let model: AppModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    ForEach(Array(model.sessions.enumerated()), id: \.element.id) { i, s in
                        SessionCard(session: s, focused: i == model.focused).id(s.id)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 14)
            }
            .scrollIndicators(.never)
            .scrollClipDisabled()
            .onChange(of: model.focused) { _, i in
                guard model.sessions.indices.contains(i) else { return }
                withAnimation(.snappy(duration: 0.3)) {
                    proxy.scrollTo(model.sessions[i].id, anchor: .center)
                }
            }
        }
    }
}

private struct SessionCard: View {
    let session: Session
    let focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Circle()
                .fill(session.isRecent ? .green : Color.secondary.opacity(0.5))
                .frame(width: 10, height: 10)
            Text(session.title)
                .font(.system(size: 16, weight: .semibold))
                .lineLimit(3).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            HStack {
                Text(session.project); Spacer(); Text(session.relative)
            }
            .font(.system(size: 12)).foregroundStyle(.tertiary)
        }
        .padding(18)
        .frame(width: 218, height: 150, alignment: .topLeading)
        .background(.background.secondary, in: .rect(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .stroke(focused ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                        lineWidth: focused ? 2.5 : 1)
        }
        .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: focused ? 22 : 0, y: 10)
        .scaleEffect(focused ? 1.07 : 1.0)
        .animation(.snappy(duration: 0.25), value: focused)
    }
}
