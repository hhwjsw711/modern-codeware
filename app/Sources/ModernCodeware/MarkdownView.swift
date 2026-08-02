import SwiftUI

/// Renders parsed markdown blocks for a surface that is read from across a room.
///
/// Not a faithful markdown view, deliberately (D12). Prose structure is what makes an
/// explanation skimmable at ten feet — headings to anchor, lists to separate steps — so those
/// are rendered properly. Code is shown but bounded, and tables collapse to a marker, because a
/// wall of monospace or a table too narrow to read is noise you can neither parse nor act on.
struct MarkdownView: View {
    let text: String
    /// Base prose size. Callers differ: the agent card reads at 19, a Slack message at 19, a
    /// preview smaller — everything else scales from this so one number moves the whole block.
    var size: CGFloat = 19

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(MarkdownDocument.blocks(text)) { block in
                row(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func row(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            // Two steps only. Six heading sizes is a typographic hierarchy for a document you
            // scan with your eyes close up; at this distance the useful distinction is "this is
            // a section" versus "this is not".
            Text(text)
                .optical(level <= 2 ? size + 3 : size + 1, .bold)
                .padding(.top, 4)

        case .paragraph(let text):
            Text(text)
                .optical(size, .medium)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .listItem(let marker, let text, let ordered):
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                // Fixed-width marker so wrapped lines hang against a straight edge instead of
                // stepping in and out with the width of "1." versus "12.".
                Text(marker)
                    .optical(size - 1, .semibold)
                    .foregroundStyle(.tertiary)
                    .frame(width: ordered ? 30 : 14, alignment: .trailing)
                    .monospacedDigit()
                Text(text)
                    .optical(size, .medium)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

        case .code(let language, let lines):
            codeBlock(language: language, lines: lines)

        case .quote(let text):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(.tertiary)
                    .frame(width: 3)
                Text(text)
                    .optical(size, .medium)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)

        case .rule:
            Divider().overlay(.white.opacity(0.12)).padding(.vertical, 2)

        case .table(let rows):
            marker("tablecells", "table · \(rows) row\(rows == 1 ? "" : "s")")

        case .diagram(let d):
            MermaidView(diagram: d)
                .padding(.vertical, 4)
        }
    }

    /// Bounded rather than collapsed to a marker. A short snippet is often the answer — "run
    /// this" — so hiding it entirely would be worse than showing it. A long one is a wall, and
    /// the tail is what gets truncated because a fence's first lines are the informative ones.
    /// Raised from 8 when syntax colour landed, because the first real answer tested against it was
    /// a 20-line Swift function whose first six lines were a doc comment — so the card showed the
    /// comment, the signature, and "+12 more lines". The entire answer was the part cut off.
    ///
    /// 8 was right for grey monospace, where a long fence really is a wall. Coloured, the shape is
    /// scannable and more of it earns its space; the left stick already scrolls the surface, so this
    /// is a bound on the card's height rather than on what you are allowed to read.
    private static let codeLineLimit = 22

    /// Visible code lines, coloured. An untagged or unrecognised fence comes back exactly as it
    /// went in — plain, and rendered by `.foregroundStyle(.secondary)` as before — so adding
    /// highlighting cost nothing for the languages we do not know.
    private static func colour(_ lines: [String], language: String) -> [AttributedString] {
        guard let lang = SyntaxHighlight.language(for: language) else {
            return lines.map(AttributedString.init)
        }
        var state = SyntaxHighlight.State()
        return lines.map { SyntaxHighlight.line($0, lang, &state) }
    }

    @ViewBuilder private func codeBlock(language: String, lines: [String]) -> some View {
        let shown = lines.prefix(Self.codeLineLimit)
        let hidden = lines.count - shown.count
        // Scanned ONCE for the whole block rather than per row, because a block comment carries
        // state across lines: colour each row independently and the second line of a `/* */` comes
        // back as code. Only the visible rows are scanned — the truncated tail is never drawn.
        let coloured = Self.colour(Array(shown), language: language)
        VStack(alignment: .leading, spacing: 3) {
            if !language.isEmpty {
                Text(language.uppercased())
                    .optical(size - 8, .bold).tracking(0.8)
                    .foregroundStyle(.tertiary)
            }
            ForEach(Array(coloured.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: size - 4, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if hidden > 0 {
                Text("+\(hidden) more line\(hidden == 1 ? "" : "s")")
                    .optical(size - 6, .medium)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.05), in: .rect(cornerRadius: 9))
    }

    private func marker(_ symbol: String, _ label: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).optical(size - 5)
            Text(label).optical(size - 4, .medium)
        }
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 11).padding(.vertical, 7)
        .background(.white.opacity(0.04), in: .capsule)
    }
}
