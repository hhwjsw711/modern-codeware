import SwiftUI

/// A sequence diagram, drawn for a room rather than a monitor.
///
/// Native rather than mermaid.js in a webview, which is what GitHub effectively renders. D12 is
/// explicit that this surface is "not a degraded copy of the desktop chat; a different artifact
/// for a different distance, like a car dashboard" — and mermaid's own typography is thin, small,
/// and tuned for arm's length. Drawing it here means the type is large, the contrast is ours, and
/// there is no megabyte of JavaScript or webview in a couch app. The cost is that only the
/// diagram types implemented here render; everything else falls back to source.
struct MermaidView: View {
    let diagram: MermaidSequence

    /// Layout constants. Generous by desktop standards, which is the point.
    private let columnWidth: CGFloat = 190
    private let rowHeight: CGFloat = 54
    private let headerHeight: CGFloat = 46
    private let bandInset: CGFloat = 10

    private var width: CGFloat { CGFloat(diagram.participants.count) * columnWidth }
    private var height: CGFloat { headerHeight + CGFloat(diagram.rows.count) * rowHeight + 18 }

    private func x(of key: String) -> CGFloat {
        let i = diagram.participants.firstIndex { $0.id == key } ?? 0
        return CGFloat(i) * columnWidth + columnWidth / 2
    }

    var body: some View {
        // Horizontally scrollable: participant count is the one dimension that can exceed a
        // screen, and shrinking type to fit would defeat the entire reason for drawing this
        // natively.
        ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                lifelines
                bands
                rows
                headers
            }
            .frame(width: max(width, 1), height: height, alignment: .topLeading)
            .padding(.horizontal, 4)
        }
        .scrollIndicators(.never)
        .frame(height: height)
    }

    /// The vertical line under each participant — the "lifeline" that makes it a sequence diagram
    /// rather than a list of sentences.
    private var lifelines: some View {
        ForEach(diagram.participants) { p in
            Rectangle()
                .fill(.white.opacity(0.12))
                .frame(width: 1, height: height - headerHeight)
                .offset(x: x(of: p.id) - 0.5, y: headerHeight)
        }
    }

    private var headers: some View {
        ForEach(diagram.participants) { p in
            Text(p.label)
                .optical(15, .semibold)
                .lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.white.opacity(0.10), in: .rect(cornerRadius: 9))
                .frame(width: columnWidth - 16)
                .offset(x: x(of: p.id) - (columnWidth - 16) / 2, y: 4)
        }
    }

    /// loop / alt / opt bands, drawn behind the arrows they enclose so nesting reads as depth.
    private var bands: some View {
        ForEach(diagram.bands) { band in
            let top = headerHeight + CGFloat(band.start) * rowHeight - 6
            let h = max(CGFloat(band.end - band.start) * rowHeight + 12, rowHeight)
            let inset = bandInset * CGFloat(band.depth)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(.white.opacity(0.16), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                Text(band.label.isEmpty ? band.kind : "\(band.kind) \(band.label)")
                    .optical(11, .bold).tracking(0.5)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: .capsule)
                    .offset(x: 8, y: -8)
            }
            .frame(width: max(width - inset * 2, 40), height: h)
            .offset(x: inset, y: top)
        }
    }

    private var rows: some View {
        ForEach(Array(diagram.rows.enumerated()), id: \.element.id) { i, row in
            let y = headerHeight + CGFloat(i) * rowHeight + rowHeight / 2
            switch row {
            case .message(let m):
                MessageArrow(from: x(of: m.from), to: x(of: m.to),
                             text: m.text, dashed: m.dashed)
                    .offset(y: y - rowHeight / 2)
            case .note(let text, let over):
                let xs = over.map { x(of: $0) }
                let mid = (xs.min() ?? 0) + ((xs.max() ?? 0) - (xs.min() ?? 0)) / 2
                Text(text)
                    .optical(13, .medium)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .frame(maxWidth: columnWidth * 1.6)
                    .background(.yellow.opacity(0.10), in: .rect(cornerRadius: 7))
                    .overlay { RoundedRectangle(cornerRadius: 7).stroke(.yellow.opacity(0.25)) }
                    .fixedSize(horizontal: false, vertical: true)
                    .offset(x: mid - columnWidth * 0.8, y: y - rowHeight / 2 + 6)
            }
        }
    }
}

/// One arrow with its label sitting above the line.
///
/// A self-call (from == to) is drawn as a loop back to the same lifeline rather than a
/// zero-length arrow, because "the service calls itself" is a real and common step.
private struct MessageArrow: View {
    let from: CGFloat
    let to: CGFloat
    let text: String
    let dashed: Bool

    private var isSelf: Bool { abs(to - from) < 1 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Text(text)
                .optical(14, .medium)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.black.opacity(0.55), in: .capsule)
                .offset(x: min(from, to) + (isSelf ? 14 : 10),
                        y: 2)

            Canvas { ctx, _ in
                let y: CGFloat = 30
                var path = Path()
                if isSelf {
                    // Out, down, and back — a visible round trip on one lifeline.
                    path.move(to: CGPoint(x: from, y: y))
                    path.addLine(to: CGPoint(x: from + 42, y: y))
                    path.addLine(to: CGPoint(x: from + 42, y: y + 12))
                    path.addLine(to: CGPoint(x: from + 4, y: y + 12))
                } else {
                    path.move(to: CGPoint(x: from, y: y))
                    path.addLine(to: CGPoint(x: to, y: y))
                }
                ctx.stroke(path, with: .color(.white.opacity(0.55)),
                           style: StrokeStyle(lineWidth: 1.5,
                                              dash: dashed ? [5, 4] : []))

                // Arrowhead at the destination, pointing the way the call travels.
                let tipX = isSelf ? from + 4 : to
                let tipY = isSelf ? y + 12 : y
                let back: CGFloat = isSelf ? 8 : (to > from ? -8 : 8)
                var head = Path()
                head.move(to: CGPoint(x: tipX, y: tipY))
                head.addLine(to: CGPoint(x: tipX + back, y: tipY - 5))
                head.addLine(to: CGPoint(x: tipX + back, y: tipY + 5))
                head.closeSubpath()
                ctx.fill(head, with: .color(.white.opacity(0.7)))
            }
        }
    }
}
