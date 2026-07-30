import Foundation

/// A mermaid `sequenceDiagram`, parsed into something drawable.
///
/// The subset is deliberate, not a stub: participants, the four arrow forms, notes, and the
/// grouping blocks. That is what Claude actually emits when asked to explain a PR or a flow, and
/// every diagram type beyond it degrades to readable source rather than to an error.
struct MermaidSequence {
    struct Participant: Identifiable, Hashable {
        let id: String        // the key used in arrows ("A")
        let label: String     // what to draw ("Client")
    }

    struct Message: Identifiable, Hashable {
        let id = UUID()
        let from: String
        let to: String
        let text: String
        /// `-->` and `-->>` are the reply forms in mermaid, drawn dashed.
        let dashed: Bool
        /// Nesting depth from loop/alt/opt, so bands can be drawn behind the arrows they cover.
        let depth: Int
    }

    /// A note, or a `loop`/`alt`/`opt` band. Both are labelled things spanning participants, and
    /// drawing them the same way keeps the renderer small.
    struct Band: Identifiable, Hashable {
        let id = UUID()
        let kind: String       // "loop" | "alt" | "else" | "opt" | "note"
        let label: String
        /// Index into `rows` where this band starts and ends.
        let start: Int
        var end: Int
        let depth: Int
    }

    /// Rows are messages and notes interleaved in source order, because the vertical axis of a
    /// sequence diagram IS time.
    enum Row: Identifiable {
        case message(Message)
        case note(String, over: [String])
        var id: String {
            switch self {
            case .message(let m): "m-\(m.id)"
            case .note(let t, let over): "n-\(over.joined(separator: ","))-\(t.prefix(16))"
            }
        }
    }

    var participants: [Participant] = []
    var rows: [Row] = []
    var bands: [Band] = []

    /// Parse, or return nil so the caller falls back to showing the source.
    ///
    /// nil rather than a partial diagram on purpose: half a sequence diagram is misinformation
    /// about what talks to what, and unrendered source at least tells the truth.
    static func parse(_ source: String) -> MermaidSequence? {
        var lines = source.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("%%") }   // %% is a mermaid comment
        guard let first = lines.first,
              first.lowercased().hasPrefix("sequencediagram") else { return nil }
        lines.removeFirst()

        var out = MermaidSequence()
        var order: [String] = []
        var declared: [String: String] = [:]
        var openBands: [Int] = []
        var depth = 0

        func participant(_ key: String) {
            let k = key.trimmingCharacters(in: .whitespaces)
            guard !k.isEmpty, !order.contains(k) else { return }
            order.append(k)
        }

        for line in lines {
            // participant A as Client   |   actor A
            if let m = line.firstMatch(of: /^(?:participant|actor)\s+(\S+)(?:\s+as\s+(.+))?$/) {
                let key = String(m.output.1)
                participant(key)
                declared[key] = m.output.2.map(String.init) ?? key
                continue
            }
            // Note over A,B: text   |   Note right of A: text
            if let m = line.firstMatch(of: /^Note\s+(?:over|right of|left of)\s+([^:]+):\s*(.+)$/
                .ignoresCase()) {
                let over = String(m.output.1).split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                over.forEach(participant)
                out.rows.append(.note(String(m.output.2), over: over))
                continue
            }
            // loop / alt / opt / else / end
            if let m = line.firstMatch(of: /^(loop|alt|opt|par)\s*(.*)$/.ignoresCase()) {
                out.bands.append(Band(kind: String(m.output.1).lowercased(),
                                      label: String(m.output.2), start: out.rows.count,
                                      end: out.rows.count, depth: depth))
                openBands.append(out.bands.count - 1)
                depth += 1
                continue
            }
            if let m = line.firstMatch(of: /^else\s*(.*)$/.ignoresCase()) {
                // `else` closes the previous branch and opens a sibling at the same depth.
                if let last = openBands.last { out.bands[last].end = out.rows.count }
                out.bands.append(Band(kind: "else", label: String(m.output.1),
                                      start: out.rows.count, end: out.rows.count,
                                      depth: max(depth - 1, 0)))
                openBands.append(out.bands.count - 1)
                continue
            }
            if line.lowercased() == "end" {
                if let last = openBands.popLast() { out.bands[last].end = out.rows.count }
                depth = max(depth - 1, 0)
                continue
            }
            // A->>B: text  —  the arrow forms, longest first so "-->>" is not read as "->".
            if let m = line.firstMatch(of: /^(\S+?)\s*(-->>|->>|-->|->|-x|--x)\s*(\S+?)\s*:\s*(.+)$/) {
                let from = String(m.output.1), to = String(m.output.3)
                participant(from); participant(to)
                out.rows.append(.message(Message(from: from, to: to,
                                                 text: String(m.output.4),
                                                 dashed: String(m.output.2).hasPrefix("--"),
                                                 depth: depth)))
                continue
            }
            // Anything unrecognised is ignored rather than fatal: mermaid has directives
            // (autonumber, activate/deactivate, styling) that carry no structure we draw.
        }

        // Close anything left open by a truncated diagram.
        for i in openBands { out.bands[i].end = out.rows.count }

        guard !out.rows.isEmpty, order.count >= 1 else { return nil }
        out.participants = order.map { Participant(id: $0, label: declared[$0] ?? $0) }
        return out
    }
}
