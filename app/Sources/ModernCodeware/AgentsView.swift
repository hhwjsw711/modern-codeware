import SwiftUI

// ─────────────────────────────────────────────────────────────────
//  Glass belongs to the NAVIGATION layer only (WWDC25). Top bar and
//  footer get .glassEffect(); the hero and cards are content and use
//  ordinary fills. Applying glass to content is the one hard rule.
// ─────────────────────────────────────────────────────────────────

struct RootView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model)
            AgentsPage(model: model)
            FooterBar()
        }
        .padding(48)
        .frame(minWidth: 1280, minHeight: 760)
        .background { AmbientBackdrop(recent: model.current?.isRecent ?? false) }
        .task { await model.load() }
    }
}

/// Soft status-tinted wash. Glass has nothing to refract without it.
private struct AmbientBackdrop: View {
    let recent: Bool
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(
                colors: [(recent ? Color.green : Color.orange).opacity(0.22), .clear],
                center: .init(x: 0.12, y: 0.0), startRadius: 0, endRadius: 900)
            RadialGradient(colors: [Color.blue.opacity(0.16), .clear],
                           center: .init(x: 0.95, y: 0.15), startRadius: 0, endRadius: 780)
        }
        .animation(.easeInOut(duration: 0.5), value: recent)
        .ignoresSafeArea()
    }
}

// MARK: - Navigation layer (glass)

private struct TopBar: View {
    let model: AppModel
    @Namespace private var ns

    var body: some View {
        GlassEffectContainer(spacing: 18) {
            HStack(spacing: 6) {
                Text("LB").font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.secondary).padding(.horizontal, 6)

                ForEach(Section.allCases) { s in
                    SectionTab(section: s, active: s == model.section)
                        .glassEffectID(s.rawValue, in: ns)
                }

                Text("RB").font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.secondary).padding(.horizontal, 6)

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
        HStack(spacing: 26) {
            Hint(key: "A", tint: .green,  label: "Open")
            Hint(key: "X", tint: .blue,   label: "Stop agent")
            Hint(key: "Y", tint: .yellow, label: "Menu")
            Spacer()
            Hint(key: "LT", tint: nil, label: "Talk")
            Hint(key: "RT", tint: nil, label: "Dictate")
            Hint(key: "☰", tint: nil, label: "Home")
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .padding(.top, 20)
    }
}

private struct Hint: View {
    let key: String; let tint: Color?; let label: String
    var body: some View {
        HStack(spacing: 8) {
            if let tint {
                Text(key).font(.system(size: 12, weight: .black)).foregroundStyle(.black)
                    .frame(width: 24, height: 24).background(tint, in: .circle)
            } else {
                Text(key).font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(.white.opacity(0.12), in: .rect(cornerRadius: 6))
            }
            Text(label).font(.system(size: 14)).foregroundStyle(.secondary)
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
                Carousel(model: model)
            }
        }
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 210)
        .padding(28)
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
                .padding(.horizontal, 4)
                .padding(.vertical, 22)
            }
            .scrollIndicators(.hidden)
            .onChange(of: model.focused) { _, i in
                guard model.sessions.indices.contains(i) else { return }
                withAnimation(.snappy(duration: 0.3)) {
                    proxy.scrollTo(model.sessions[i].id, anchor: .center)
                }
            }
        }
        .frame(height: 210)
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
