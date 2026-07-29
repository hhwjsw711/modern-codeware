import SwiftUI

/// Slack section: DM list, then one thread.
///
/// A flat vertical list rather than shelves — DMs have no second dimension to group by,
/// and inventing one (by recency bucket, say) would add a axis to learn for no
/// information. Ⓐ opens a thread, Ⓑ or left closes it.
struct SlackPage: View {
    let model: AppModel

    var body: some View {
        switch model.slack.state {
        case .noCredentials(let why):
            ContentUnavailableView("Slack not connected",
                systemImage: "bubble.left.slash", description: Text(why))
                .frame(maxHeight: .infinity)
        case .failed(let why):
            ContentUnavailableView("Slack error",
                systemImage: "exclamationmark.triangle", description: Text(why))
                .frame(maxHeight: .infinity)
        case .idle, .connecting:
            ProgressView("Connecting to Slack…").frame(maxHeight: .infinity)
        case .live:
            if model.slack.threadChannel != nil {
                ThreadView(model: model)
            } else {
                DMList(model: model)
            }
        }
    }
}

private struct DMList: View {
    let model: AppModel

    var body: some View {
        // The whole list slides so the focused row stays put, the same trick the shelves
        // use: a controller cannot drive a scroll view, so the content moves instead.
        GeometryReader { geo in
            let rowHeight: CGFloat = 92
            let total = CGFloat(model.slack.dms.count) * rowHeight
            // Centre the focused row, then clamp both ends. Without the clamp the first
            // row was centred with nothing above it — a screen-height hole — and the last
            // row left the same gap below.
            let centred = geo.size.height / 2 - rowHeight / 2
                - CGFloat(model.slackIndex) * rowHeight
            let offset = min(0, max(centred, min(0, geo.size.height - total)))
            VStack(spacing: 10) {
                ForEach(Array(model.slack.dms.enumerated()), id: \.element.id) { index, dm in
                    DMRow(dm: dm, focused: index == model.slackIndex)
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)
            .offset(y: offset)
            .animation(.focusMove, value: model.slackIndex)
        }
        .padding(.horizontal, safeMargin)
        .frame(maxHeight: .infinity)
    }
}

private struct DMRow: View {
    let dm: DM
    let focused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            // Unread is a dot, not a colour on the whole row: it has to be legible at ten
            // feet without recolouring the text underneath it.
            Circle()
                .fill(dm.unread ? Color.orange : Color.secondary.opacity(0.28))
                .frame(width: 10, height: 10)
                .padding(.top, 7)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text(dm.name).optical(21, dm.unread ? .bold : .semibold)
                    Spacer(minLength: 12)
                    Text(dm.relative).optical(14).foregroundStyle(.tertiary)
                }
                Text(dm.lastText.isEmpty ? "No messages" : dm.lastText)
                    .optical(16)
                    .foregroundStyle(dm.lastText.isEmpty ? .tertiary : .secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .frame(height: 82)
        .background(RoundedRectangle(cornerRadius: 16).fill(.white.opacity(0.05)))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .stroke(focused ? Color.accentColor : .clear, lineWidth: 3)
        }
        .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 14, y: 6)
    }
}

/// One conversation, oldest at the top. Deliberately not a faithful Slack thread —
/// per D12 this is a couch view: prose in large type, no avatars, no reaction rows.
private struct ThreadView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "chevron.left").optical(15, .semibold).foregroundStyle(.tertiary)
                Text(model.currentDM?.name ?? "Conversation").optical(24, .bold)
                Spacer()
                Text("\(model.slack.thread.count) messages")
                    .optical(14).foregroundStyle(.tertiary)
            }
            .padding(.bottom, 16)

            StickScroll(offset: model.readingScroll, height: 560, sizesToContent: false,
                        extent: { model.readingExtent = $0 }) {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(model.slack.thread) { message in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(message.mine ? "You" : model.slack.name(for: message.userID))
                                .optical(14, .semibold)
                                .foregroundStyle(message.mine ? .tertiary : .secondary)
                            Text(message.text)
                                .optical(19)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(.trailing, 8)
            }
        }
        .padding(.horizontal, safeMargin)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}
