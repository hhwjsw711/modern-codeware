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

/// The agent's answer, shown only once it has finished. Just the final message — no status
/// header, no streaming tool log: "generating… / Done" said nothing worth the space, and the
/// tool calls are the agent's business, not the couch's. A compact card that hugs its text,
/// so a one-line reply is a one-line card rather than a wall.
struct AgentRunView: View {
    let run: AgentRun

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ClaudeMark(size: 22)
            Text(run.responseText)
                .optical(19, .medium)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            Image(systemName: "b.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.black.opacity(0.82), .red)
                .optical(19)
        }
        .padding(.horizontal, 22).padding(.vertical, 18)
        // Hugs content up to a readable width, so short answers are small. No ScrollView, so
        // there is no fit-to-content collapse; a long answer simply makes a taller card.
        .frame(width: 680, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        // Plain glass, no coloured outline: nothing else in the UI has a tinted border, and
        // the Claude mark already says whose words these are.
        .thickChrome(corner: 22)
        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
    }
}
