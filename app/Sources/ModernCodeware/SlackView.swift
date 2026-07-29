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
            // Fade only where content is actually cut off. Unconditionally fading meant
            // the first row was ghosted while sitting at the top with nothing above it —
            // which reads as a rendering fault rather than as depth.
            let cutAbove = offset < -1
            let cutBelow = total + offset > geo.size.height + 1
            VStack(spacing: 10) {
                ForEach(Array(model.slack.dms.enumerated()), id: \.element.id) { index, dm in
                    DMRow(dm: dm, focused: index == model.slackIndex)
                }
            }
            // Inside the content, so at rest the first row sits below the floating top bar
            // rather than behind it, and scrolling still carries rows up past it.
            .padding(.top, 12)
            .frame(maxWidth: .infinity, alignment: .top)
            .offset(y: offset)
            .animation(.focusMove, value: model.slackIndex)
            // Rows dissolve under the top bar and footer instead of being sliced by them.
            // Applied inside the GeometryReader so the gradient is measured against the
            // list's own box rather than the padded outer frame.
            .mask(
                LinearGradient(stops: [
                    .init(color: cutAbove ? .clear : .black, location: 0),
                    .init(color: .black, location: cutAbove ? 0.07 : 0),
                    .init(color: .black, location: cutBelow ? 0.90 : 1),
                    .init(color: cutBelow ? .clear : .black, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            )
        }
        .padding(.horizontal, safeMargin)
        .frame(maxHeight: .infinity)
    }
}

private struct DMRow: View {
    let dm: DM
    let focused: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            // Face first — recognising a person is faster than reading their name, which
            // is the whole point at ten feet.
            ZStack(alignment: .topTrailing) {
                AsyncImage(url: dm.avatar) { phase in
                    if case .success(let image) = phase {
                        image.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        // Loading or no image: a neutral tile, never a guessed initial.
                        Rectangle().fill(.white.opacity(0.08))
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 11))

                // Unread rides on the avatar as a corner pip rather than a separate
                // column, so the row has one focal point instead of two.
                if dm.unread {
                    Circle().fill(.orange)
                        .frame(width: 13, height: 13)
                        .overlay { Circle().stroke(.black.opacity(0.55), lineWidth: 2.5) }
                        .offset(x: 4, y: -4)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text(dm.name).optical(21, dm.unread ? .bold : .semibold)
                    Spacer(minLength: 12)
                    Text(dm.relative).optical(14).foregroundStyle(.tertiary)
                }
                // Three states, not two: loaded-with-text, loaded-and-empty, and not yet
                // asked. Collapsing the last two into "No messages" was the UI asserting
                // something about Slack that we had not checked.
                Text(dm.previewLoaded ? (dm.lastText.isEmpty ? "No messages" : dm.lastText) : "…")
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

/// One message: face, name, prose. Avatars repeat per message rather than being grouped
/// into runs — at ten feet the face is how you tell who is speaking, and collapsing runs
/// removes exactly that cue from the messages after the first.
private struct MessageRow: View {
    let message: SlackMessage
    let model: AppModel

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            AsyncImage(url: model.slack.avatar(for: message.userID)) { phase in
                if case .success(let image) = phase {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    Rectangle().fill(.white.opacity(0.08))
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 9))

            VStack(alignment: .leading, spacing: 3) {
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
            HStack(spacing: 8) {
                Image(systemName: "rt.rectangle.roundedtop").optical(15)
                Text("hold to reply").optical(14)
            }
            .foregroundStyle(.tertiary)
            .padding(.bottom, 14)

            // Fills whatever is left rather than a fixed 560pt, which left a third of the
            // screen empty under a 176-message conversation.
            GeometryReader { geo in
                StickScroll(offset: model.readingScroll, height: geo.size.height,
                            sizesToContent: false,
                            extent: { model.reportReadingExtent($0) }) {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(model.slack.thread) { message in
                            MessageRow(message: message, model: model)
                        }
                    }
                    .padding(.trailing, 8)
                    // Clears the floating footer. Part of the content, not the container,
                    // so scrolling to the end actually reaches past the bar rather than
                    // stopping underneath it.
                    .padding(.bottom, 96)
                }
                .mask(
                    // Fade at both edges so messages dissolve under the bars instead of
                    // being sliced by them.
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .white, location: 0.05),
                        .init(color: .white, location: 0.95),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                )
            }
        }
        .padding(.horizontal, safeMargin)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}
