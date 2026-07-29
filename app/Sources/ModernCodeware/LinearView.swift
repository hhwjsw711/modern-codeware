import SwiftUI

/// Linear section: your assigned issues, one shelf per status.
///
/// Same spatial model as the agent and GitHub shelves — up/down changes status, left/right
/// moves within it, Ⓐ opens the issue in Linear.app. Nothing new to learn to read it. There
/// is no view of our own behind it yet, so Ⓐ hands off; the shelves are the whole page.
struct LinearPage: View {
    let model: AppModel

    var body: some View {
        switch model.linear.state {
        case .noCredentials(let why):
            ContentUnavailableView("Linear not connected",
                systemImage: "circle.dashed", description: Text(why))
                .frame(maxHeight: .infinity)
        case .failed(let why):
            ContentUnavailableView("Linear error",
                systemImage: "exclamationmark.triangle", description: Text(why))
                .frame(maxHeight: .infinity)
        case .idle, .loading where model.linear.groups.isEmpty:
            ProgressView("Loading issues…").frame(maxHeight: .infinity)
        default:
            IssueShelves(model: model)
        }
    }
}

private struct IssueShelves: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: AppModel

    var body: some View {
        ScrollViewReader { outer in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(model.linear.groups.enumerated()), id: \.element.id) { gi, group in
                        IssueShelf(group: group,
                                   groupIndex: gi,
                                   activeGroup: model.linearGroupIndex,
                                   activeItem: model.linearItemIndex)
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
            // Top-only fade, matching PRShelves: the bottom edge is already hidden behind
            // the footer, and a bottom fade would eat the focused card's shadow.
            .mask(
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.35), location: 0.02),
                    .init(color: .black, location: 0.06),
                    .init(color: .black, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            )
            .onChange(of: model.linearGroupIndex) { _, gi in
                guard model.linear.groups.indices.contains(gi) else { return }
                withAnimation(reduceMotion ? nil : .focusMove) {
                    outer.scrollTo(model.linear.groups[gi].id, anchor: .center)
                }
            }
        }
    }
}

/// Dot colour per status. Named statuses get Noah's chosen hues — In Review orange,
/// In Progress yellow, which type alone cannot distinguish since both are `started`.
/// Anything unlisted falls back to a per-type hue so the eye can still read stage.
private func statusTint(name: String, type: String) -> Color {
    switch name.lowercased() {
    case "in review": return .orange
    case "in progress": return .yellow
    case "done": return .green
    case "todo", "to do": return .blue
    default:
        switch type {
        case "completed": return .green
        case "started": return .orange
        case "unstarted": return .blue
        default: return .secondary
        }
    }
}

private struct IssueShelf: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let group: LinearGroup
    let groupIndex: Int
    let activeGroup: Int
    let activeItem: Int

    private var isActive: Bool { groupIndex == activeGroup }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Circle().fill(statusTint(name: group.statusName, type: group.statusType)).frame(width: 9, height: 9)
                Text(group.statusName).optical(17, .semibold)
                Text("\(group.issues.count)").optical(13, .medium).foregroundStyle(.tertiary)
            }
            .foregroundStyle(isActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .padding(.leading, safeMargin + 12)

            ScrollViewReader { inner in
                ScrollView(.horizontal) {
                    HStack(spacing: 14) {
                        ForEach(Array(group.issues.enumerated()), id: \.element.id) { i, issue in
                            IssueCard(issue: issue, focused: isActive && i == activeItem)
                                .id(issue.id)
                        }
                    }
                    .padding(.horizontal, safeMargin)
                    .padding(.top, 14)
                    .padding(.bottom, 20)
                }
                .scrollIndicators(.never)
                .scrollClipDisabled()
                .onChange(of: activeItem) { _, i in
                    guard isActive, group.issues.indices.contains(i) else { return }
                    withAnimation(reduceMotion ? nil : .focusMove) {
                        inner.scrollTo(group.issues[i].id, anchor: .center)
                    }
                }
            }
        }
        .opacity(isActive ? 1 : 0.62)
    }
}

private struct IssueCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let issue: LinearIssue
    let focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Text(issue.id).optical(11, .semibold).monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Text(issue.relative).optical(11, .medium).foregroundStyle(.tertiary)
            }
            Text(issue.title)
                .optical(15, .semibold)
                .lineLimit(3).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if let p = issue.priorityLabel {
                    // Urgent and High earn colour; Medium/Low stay quiet so the shelf is
                    // not a wall of chips competing with the focus ring.
                    Text(p.uppercased()).optical(10, .bold).tracking(0.6)
                        .foregroundStyle(issue.priority <= 2 ? AnyShapeStyle(.orange)
                                                             : AnyShapeStyle(.tertiary))
                }
                Spacer()
                Text(issue.team).optical(11).foregroundStyle(.tertiary).lineLimit(1)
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
