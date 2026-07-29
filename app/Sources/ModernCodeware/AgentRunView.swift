import SwiftUI
import AppKit

/// The Claude mark itself (icons/claude.svg), tinted coral — used wherever the agent is
/// represented, so it reads as unmistakably Claude rather than a generic sparkle. Falls back
/// to the SF sparkles symbol only if the asset is missing from the bundle.
struct ClaudeMark: View {
    var size: CGFloat = 20
    var body: some View {
        Group {
            if let url = Bundle.main.resourceURL?.appending(path: "icons/claude.svg"),
               let img = NSImage(contentsOf: url) {
                Image(nsImage: img).renderingMode(.template).resizable().scaledToFit()
            } else {
                Image(systemName: "sparkles").resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .foregroundStyle(Color.claude)
    }
}

/// The couch view of a live agent run: the task at the top, its work streaming below,
/// a status line at the bottom. Shown over everything while the agent is working or its
/// result is up, because you are watching one thing and Ⓑ is the only way out.
struct AgentRunView: View {
    let run: AgentRun

    var body: some View {
        ZStack {
            // Dim, not blackout: the app stays visible behind so the run reads as a card
            // floating over it, the same as the voice overlay and the app picker. The
            // earlier full-window black fill was what made the whole UI look gone.
            Color.black.opacity(0.3).ignoresSafeArea()
            card
                .transition(.card)
        }
        .animation(.cardArrival, value: run.running)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(.white.opacity(0.12)).padding(.vertical, 14)
            transcript
            footer
        }
        .padding(26)
        // A fixed card, centred by the parent. Fixed rather than hugging content because a
        // ScrollView collapses to nothing under a fit-to-content height — so the card holds
        // its size and short answers simply sit at the top.
        .frame(width: 820, height: 560)
        .thickChrome(corner: 28)
        .overlay { RoundedRectangle(cornerRadius: 28).stroke(Color.claude.opacity(0.35), lineWidth: 1) }
        .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
    }

    private var header: some View {
        HStack(spacing: 12) {
            if run.running {
                ProgressView().controlSize(.small).tint(Color.claude)
            } else {
                Image(systemName: run.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .optical(20).foregroundStyle(run.ok ? .green : .orange)
            }
            Text(run.running ? "Agent working" : run.title)
                .optical(20, .bold)
            Spacer()
            ClaudeMark(size: 22)
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // The task itself, so what the agent is doing stays legible against
                    // what it was asked to do.
                    if run.running {
                        Text(run.title).optical(16, .medium).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(run.events) { event in
                        row(event).id(event.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 8)
            }
            .frame(maxHeight: .infinity)
            .onChange(of: run.events.count) { _, _ in
                // Follow the tail as work streams in.
                if let last = run.events.last {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    @ViewBuilder private func row(_ event: AgentEvent) -> some View {
        switch event.kind {
        case .text:
            Text(event.body).optical(18).foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        case .tool:
            HStack(spacing: 10) {
                Image(systemName: toolIcon(event.title)).optical(14).foregroundStyle(.tint)
                    .frame(width: 20)
                Text(event.title).optical(14, .semibold).foregroundStyle(.secondary)
                Text(event.body).optical(14).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.white.opacity(0.05), in: .rect(cornerRadius: 9))
        case .denied:
            label(event.body, "hand.raised.fill", .orange)
        case .error:
            label(event.body, "exclamationmark.triangle.fill", .red)
        }
    }

    private func label(_ text: String, _ symbol: String, _ tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).optical(14).foregroundStyle(tint)
            Text(text).optical(15, .medium).foregroundStyle(tint)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(tint.opacity(0.12), in: .rect(cornerRadius: 9))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: "b.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.black.opacity(0.82), .red)
                .optical(16)
            Text(run.running ? "cancel" : "dismiss").optical(14).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.top, 12)
    }

    private func toolIcon(_ name: String) -> String {
        switch name {
        case "Bash": "terminal"
        case "Edit", "MultiEdit": "pencil"
        case "Write": "square.and.pencil"
        case "Read": "doc.text"
        case "Grep", "Glob": "magnifyingglass"
        case "TodoWrite": "checklist"
        case "WebFetch", "WebSearch": "globe"
        default: "gearshape"
        }
    }
}
