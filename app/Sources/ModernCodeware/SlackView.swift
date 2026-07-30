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
                HStack(alignment: .top, spacing: 18) {
                    MentionColumn(model: model)
                    DMColumn(model: model)
                }
                .padding(.horizontal, safeMargin)
            }
        }
    }
}

/// The list mechanics both columns share: focus-centred offset, clamped at both ends, and
/// a constant fade at both edges with the content inset past it.
private struct FocusColumn<Row: View>: View {
    let count: Int
    let index: Int
    let rowHeight: CGFloat
    @ViewBuilder let rows: Row

    var body: some View {
        GeometryReader { geo in
            let total = CGFloat(count) * rowHeight
            let centred = geo.size.height / 2 - rowHeight / 2 - CGFloat(index) * rowHeight
            let offset = min(0, max(centred, min(0, geo.size.height - total)))
            // A constant fade, with the content starting below it.
            //
            // The previous version switched the gradient stops on whether the list was
            // scrolled, so the fade snapped in and out on a single press — a hard flick,
            // worse than either state held. Unconditional removes the pop, and the top
            // inset keeps the first row clear of the band so nothing dims at rest.
            // Short, so content dissolves over a few points rather than drifting through a
            // long ramp — a wide gradient reads as the list being dim rather than as an edge.
            let fade: CGFloat = 28
            // Clearance is its own number, not fade + a nudge. It has to keep the first row
            // fully past the band with room to spare, and tying it to the band meant
            // shortening the fade also pulled the first row back into it.
            let clearance: CGFloat = 92
            let band = fade / max(geo.size.height, 1)
            VStack(spacing: 10) { rows }
                .frame(maxWidth: .infinity, alignment: .top)
                // Room for the focused row to grow into. A scaled row is wider than its
                // container, and `.mask` clips to the frame — so without this inset the
                // left and right edges of the focus border were masked away and only the
                // top and bottom strokes survived.
                .padding(.horizontal, 16)
                .padding(.top, clearance)
                .offset(y: offset)
                .animation(.focusMove, value: index)
                .mask(
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: band),
                        .init(color: .black, location: 1 - band * 1.6),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                )
        }
        .frame(maxHeight: .infinity)
    }
}

private struct ColumnHeader: View {
    let title: String
    let count: Int
    let active: Bool

    var body: some View {
        HStack(spacing: 9) {
            Text(title.uppercased()).optical(13, .bold).tracking(0.9)
            Text("\(count)").optical(13).foregroundStyle(.tertiary)
            Spacer()
            // Which column the pad is on, said once at the top rather than inferred from
            // where the ring happens to be.
            if active {
                Image(systemName: "dpad.up.filled").optical(13).foregroundStyle(.tint)
            }
        }
        .foregroundStyle(active ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
        .padding(.bottom, 4)
    }
}

private struct MentionColumn: View {
    let model: AppModel
    private var active: Bool { model.slackColumn == .activity }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ColumnHeader(title: "Activity", count: model.slack.activity.count, active: active)
            if model.slack.activity.isEmpty {
                Text("Nothing waiting on you").optical(16)
                    .foregroundStyle(.tertiary).frame(maxHeight: .infinity)
            } else {
                FocusColumn(count: model.slack.activity.count, index: model.activityIndex,
                            rowHeight: 100) {
                    ForEach(Array(model.slack.activity.enumerated()), id: \.element.id) { i, a in
                        MentionRow(item: a, model: model,
                                   focused: active && i == model.activityIndex)
                    }
                }
            }
        }
        .opacity(active ? 1 : 0.62)
        .animation(.focusScale, value: active)
    }
}

private struct MentionRow: View {
    let item: Activity
    let model: AppModel
    let focused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack(alignment: .topTrailing) {
                AsyncImage(url: model.slack.avatar(for: item.userID)) { phase in
                    if case .success(let image) = phase {
                        image.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle().fill(.white.opacity(0.08))
                    }
                }
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                // Unread pip: a new reply since you last spoke. The whole feed's reason
                // for existing, so it rides on the avatar rather than hiding in a corner.
                if item.unread {
                    Circle().fill(.orange).frame(width: 12, height: 12)
                        .overlay { Circle().stroke(.black.opacity(0.55), lineWidth: 2.5) }
                        .offset(x: 4, y: -4)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    // Channel before author: where it happened is what decides whether it
                    // matters, and it is the thing a DM row cannot tell you.
                    Text("#\(item.channelName)").optical(16, .semibold)
                    // "@ you" earns its own marker — a direct tag is a stronger pull than a
                    // reply in a thread you happen to be in.
                    if item.mentioned {
                        Text("@ you").optical(11, .bold)
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.orange.opacity(0.15), in: .capsule)
                    }
                    Spacer(minLength: 8)
                    Text(item.relative).optical(13).foregroundStyle(.tertiary)
                }
                HStack(spacing: 6) {
                    Text(model.slack.name(for: item.userID)).optical(13, .medium)
                        .foregroundStyle(.tertiary)
                    if item.replyCount > 0 {
                        Text("· \(item.replyCount) repl\(item.replyCount == 1 ? "y" : "ies")")
                            .optical(12).foregroundStyle(.tertiary)
                    }
                }
                // Flattened, not block-rendered: a one-line preview wants bold and code spans
                // to survive while headings and bullets collapse into prose. Blocks here would
                // try to lay out a document inside a single row.
                Text(MarkdownPreview.inline(item.text, limit: 140))
                    .optical(15).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(height: 90)
        .background(RoundedRectangle(cornerRadius: 16).fill(.white.opacity(0.05)))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .stroke(focused ? Color.accentColor : .clear, lineWidth: 3)
        }
        .shadow(color: .black.opacity(focused ? 0.55 : 0), radius: focused ? 16 : 0, y: 12)
        .scaleEffect(focused ? 1.02 : 1.0)
        .opacity(focused ? 1 : 0.55)
        .animation(.focusScale, value: focused)
    }
}

private struct DMColumn: View {
    let model: AppModel
    private var active: Bool { model.slackColumn == .dms }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ColumnHeader(title: "Direct messages", count: model.slack.dms.count, active: active)
            FocusColumn(count: model.slack.dms.count, index: model.slackIndex,
                        rowHeight: 92) {
                ForEach(Array(model.slack.dms.enumerated()), id: \.element.id) { index, dm in
                    DMRow(dm: dm, focused: active && index == model.slackIndex)
                }
            }
        }
        .opacity(active ? 1 : 0.62)
        .animation(.focusScale, value: active)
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
                Text(dm.previewLoaded
                     ? (dm.lastText.isEmpty ? AttributedString("No messages")
                                            : MarkdownPreview.inline(dm.lastText, limit: 140))
                     : AttributedString("…"))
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
        // Same falloff as a session card: the focused row grows and keeps full weight
        // while the rest recede. 1.03 rather than the card's 1.07 — a full-width row
        // travelling that far reads as lurching.
        .shadow(color: .black.opacity(focused ? 0.55 : 0), radius: focused ? 16 : 0, y: 12)
        .scaleEffect(focused ? 1.02 : 1.0)
        .opacity(focused ? 1 : 0.55)
        .animation(.focusScale, value: focused)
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
                // Slack messages carry markdown too — code spans, bullets, bold — and the
                // same renderer handles them, so a thread and an answer read alike.
                MarkdownView(text: message.text, size: 19)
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
