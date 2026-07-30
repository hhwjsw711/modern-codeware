import SwiftUI

/// The continuous LT conversation, read end to end.
///
/// One thread, always appended to, until "start a new session" rolls it over — so this is a
/// transcript rather than a list of sessions. The Agents section already lists every session
/// there is; this is specifically *ours*, the one LT talks to.
struct ChatPage: View {
    let model: AppModel

    var body: some View {
        switch model.chat.state {
        case .idle, .loading where model.chat.turns.isEmpty:
            ProgressView("Reading the conversation…").frame(maxHeight: .infinity)
        case .empty(let why):
            ContentUnavailableView("No conversation yet", systemImage: "text.bubble",
                                   description: Text(why))
                .frame(maxHeight: .infinity)
        case .failed(let why):
            ContentUnavailableView("Could not read the conversation",
                                   systemImage: "exclamationmark.triangle", description: Text(why))
                .frame(maxHeight: .infinity)
        default:
            Transcript(model: model)
        }
    }
}

private struct Transcript: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            GeometryReader { geo in
                // Fade measured in POINTS, with the content inset past it — the same fix the
                // Slack columns needed. Fractional stops (0.05/0.95) scale with the viewport, so
                // on a tall window the band swallowed the first turn and the transcript opened
                // already dimmed. Clearance is its own number rather than fade + a nudge, because
                // tying them together means shortening the fade drags the first line back in.
                let fade: CGFloat = 28
                let clearance: CGFloat = 40
                // The footer bar floats OVER this content rather than sitting below it, so the
                // last turns were behind it with no way to scroll them clear. Padding the content
                // is what lets them come up: it lengthens the scrollable extent, so the bottom of
                // the conversation can reach the middle of the screen instead of stopping under
                // the glass. 132 is the value the shelves already use for the same bar.
                let footerClearance: CGFloat = 132
                let band = fade / max(geo.size.height, 1)
                // The same stick-driven reader the Slack thread uses, so scrolling a conversation
                // feels identical wherever you are.
                StickScroll(offset: model.readingScroll, height: geo.size.height,
                            sizesToContent: false,
                            extent: { model.reportReadingExtent($0) }) {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(model.chat.turns) { turn in
                            TurnRow(turn: turn)
                        }
                    }
                    .padding(.top, clearance)
                    .padding(.bottom, footerClearance)
                    .padding(.trailing, 8)
                }
                .mask(
                    // Dissolve under the bars rather than being sliced by them.
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: band),
                        .init(color: .black, location: 1 - band * 1.6),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                )
            }
        }
        .padding(.horizontal, safeMargin)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var header: some View {
        HStack(spacing: 12) {
            ClaudeMark(size: 20)
            Text("This conversation").optical(24, .bold)
            Spacer()
            // Turn count, and the truncation stated plainly. A capped view that looks complete is
            // how you end up believing a conversation started where the cap begins.
            if model.chat.total > model.chat.turns.count {
                Text("last \(model.chat.turns.count) of \(model.chat.total)")
                    .optical(14).foregroundStyle(.tertiary)
            } else {
                Text("\(model.chat.turns.count) turns").optical(14).foregroundStyle(.tertiary)
            }
            if let id = model.chat.sessionId {
                Text(id.prefix(8)).optical(13).monospaced().foregroundStyle(.quaternary)
            }
        }
        .padding(.bottom, 14)
    }
}

private struct TurnRow: View {
    let turn: ChatTurn

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            // Who spoke, as a mark rather than a name: at ten feet a glyph resolves faster than
            // reading "You" or "Claude" on every turn.
            Group {
                if turn.mine {
                    Image(systemName: "person.fill")
                        .optical(15).foregroundStyle(.tertiary)
                } else {
                    ClaudeMark(size: 18)
                }
            }
            .frame(width: 22, alignment: .center)
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 7) {
                if !turn.text.isEmpty {
                    // Your own words stay plain; the agent's are markdown, because that is what
                    // it writes. Rendering a spoken sentence as markdown would try to interpret
                    // stray asterisks in speech as formatting.
                    if turn.mine {
                        Text(turn.text)
                            .optical(18, .medium)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    } else {
                        MarkdownView(text: turn.text, size: 18)
                    }
                }
                // Tool calls as a quiet trail. Present so a minute of silent work is legible as
                // work, but subordinated so they never compete with the prose.
                if !turn.tools.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(turn.tools.enumerated()), id: \.offset) { _, tool in
                            HStack(spacing: 7) {
                                Image(systemName: "chevron.right").optical(10)
                                Text(tool).optical(13).lineLimit(1).truncationMode(.middle)
                            }
                            .foregroundStyle(.quaternary)
                        }
                    }
                }
            }
        }
    }
}
