import Foundation

/// One laid-out piece of a markdown document.
///
/// A deliberately small set. Per D12 this is a couch view, not a faithful chat: code and tables
/// are summarised rather than reproduced, because a wall of monospace at ten feet is noise you
/// cannot read and cannot act on. Everything that carries *prose* structure — headings, both
/// kinds of list, quotes — is kept, because that is what makes an explanation skimmable.
enum MarkdownBlock: Identifiable {
    case heading(level: Int, text: AttributedString)
    case paragraph(AttributedString)
    /// The marker is carried rather than re-derived so an ordered list keeps the author's own
    /// numbering — Claude writes "1." … "12." and renumbering from the index would silently
    /// renumber a list that was already correct.
    case listItem(marker: String, text: AttributedString, ordered: Bool)
    case code(language: String, lines: [String])
    case quote(AttributedString)
    case rule
    case table(rows: Int)
    /// A parsed mermaid sequence diagram. Parsed at BLOCK time, not render time: if it does not
    /// parse it stays a code block, so an unsupported diagram type shows readable source instead
    /// of an empty space where a picture should be.
    case diagram(MermaidSequence)

    var id: String {
        switch self {
        case .heading(let l, let t): "h\(l)-\(t.characters.count)-\(String(t.characters.prefix(24)))"
        case .paragraph(let t): "p-\(t.characters.count)-\(String(t.characters.prefix(24)))"
        case .listItem(let m, let t, _): "li-\(m)-\(String(t.characters.prefix(24)))"
        case .code(let lang, let lines): "code-\(lang)-\(lines.count)-\(lines.first ?? "")"
        case .quote(let t): "q-\(String(t.characters.prefix(24)))"
        case .rule: "rule"
        case .table(let r): "table-\(r)"
        case .diagram(let d): "diagram-\(d.participants.count)-\(d.rows.count)"
        }
    }
}

/// Markdown → blocks, for the surfaces that show a document rather than a line.
///
/// No dependency, on purpose. Foundation's `AttributedString(markdown:)` already handles every
/// INLINE span correctly (bold, italic, inline code, links), so this only has to split the
/// document into blocks and hand each block's text to it. A full library would additionally
/// render code and tables faithfully, which is precisely what D12 does not want.
@MainActor
enum MarkdownDocument {
    private static var cache: [String: [MarkdownBlock]] = [:]

    static func blocks(_ raw: String) -> [MarkdownBlock] {
        if let hit = cache[raw] { return hit }
        let result = parse(raw)
        // Bounded for the same reason MarkdownPreview's cache is: a long conversation would
        // otherwise grow this without limit.
        if cache.count > 200 { cache.removeAll() }
        cache[raw] = result
        return result
    }

    private static func parse(_ raw: String) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        var paragraph: [String] = []
        var fence: (language: String, lines: [String])?
        var tableRows = 0

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            out.append(.paragraph(inline(paragraph.joined(separator: " "))))
            paragraph.removeAll()
        }
        func flushTable() {
            if tableRows > 0 { out.append(.table(rows: tableRows)); tableRows = 0 }
        }

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            // Fenced code first: inside a fence, nothing else is markup. Without this a "#"
            // comment in a shell snippet became a heading.
            if line.hasPrefix("```") {
                if var open = fence {
                    out.append(Self.block(language: open.language, lines: open.lines))
                    open.lines.removeAll()
                    fence = nil
                } else {
                    flushParagraph(); flushTable()
                    fence = (String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces), [])
                }
                continue
            }
            if fence != nil {
                fence?.lines.append(rawLine)
                continue
            }

            if line.isEmpty { flushParagraph(); flushTable(); continue }

            // Table rows are counted, not laid out — a table needs width this surface does not
            // have, and the count at least says something was there.
            if line.hasPrefix("|") { flushParagraph(); tableRows += 1; continue }
            flushTable()

            if line.count >= 3, line.allSatisfy({ "-=*_".contains($0) }) {
                flushParagraph(); out.append(.rule); continue
            }
            if let m = line.firstMatch(of: /^([#]{1,6})\s+(.*)$/) {
                flushParagraph()
                out.append(.heading(level: m.output.1.count, text: inline(String(m.output.2))))
                continue
            }
            if let m = line.firstMatch(of: /^>\s?(.*)$/) {
                flushParagraph()
                out.append(.quote(inline(String(m.output.1))))
                continue
            }
            if let m = line.firstMatch(of: /^(\d{1,3})[.)]\s+(.*)$/) {
                flushParagraph()
                out.append(.listItem(marker: String(m.output.1) + ".",
                                     text: inline(String(m.output.2)), ordered: true))
                continue
            }
            if let m = line.firstMatch(of: /^[-*+]\s+(.*)$/) {
                flushParagraph()
                out.append(.listItem(marker: "•", text: inline(String(m.output.1)),
                                     ordered: false))
                continue
            }
            paragraph.append(line)
        }

        // A document can end mid-fence when a reply is truncated; keep what was collected
        // rather than dropping it.
        if let open = fence { out.append(Self.block(language: open.language, lines: open.lines)) }
        flushParagraph()
        flushTable()
        return out
    }

    /// A fence becomes a diagram if it parses as one, and a code block otherwise. The decision
    /// happens here so the fallback is structural rather than something the view has to handle.
    private static func block(language: String, lines: [String]) -> MarkdownBlock {
        if language.lowercased() == "mermaid",
           let diagram = MermaidSequence.parse(lines.joined(separator: "\n")) {
            return .diagram(diagram)
        }
        return .code(language: language, lines: lines)
    }

    /// Inline spans only. Block syntax has already been consumed by the caller, and links
    /// collapse to their label — a URL is unreadable at ten feet and unclickable from a pad.
    private static func inline(_ text: String) -> AttributedString {
        let delinked = text.replacing(/\[([^\]]+)\]\([^)]*\)/) { String($0.output.1) }
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        options.failurePolicy = .returnPartiallyParsedIfPossible
        return (try? AttributedString(markdown: delinked, options: options))
            ?? AttributedString(delinked)
    }
}

/// Inline markdown for previews.
///
/// Bold, italic and inline code survive; block syntax is flattened, because a
/// card shows two lines rather than a document. `AttributedString(markdown:)`
/// does the parsing — Foundation ships it, so there is no dependency here.
///
/// The full block renderer (headings, lists, fenced code, tables) belongs to
/// the chat page where those actually need to lay out. Building one to display
/// two lines would be the wrong shape.
@MainActor
enum MarkdownPreview {
    private static var cache: [String: AttributedString] = [:]

    static func inline(_ raw: String, limit: Int = 320) -> AttributedString {
        // Key includes the limit. Without it, the card's 180-char call poisoned the
        // cache and the hero — asking for 4000 — got the truncated string back.
        let key = "\(limit)|\(raw)"
        if let hit = cache[key] { return hit }

        var text = flatten(raw)
        if text.count > limit { text = String(text.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…" }

        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        options.failurePolicy = .returnPartiallyParsedIfPossible
        let result = (try? AttributedString(markdown: text, options: options))
            ?? AttributedString(text)

        // Bounded so a long session list cannot grow this without limit.
        if cache.count > 400 { cache.removeAll() }
        cache[key] = result
        return result
    }

    /// Collapse a markdown document into one line of prose.
    private static func flatten(_ raw: String) -> String {
        var kept: [String] = []
        var inFence = false

        for line in raw.components(separatedBy: .newlines) {
            var l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("```") { inFence.toggle(); continue }
            if inFence || l.isEmpty { continue }
            if l.hasPrefix("|") { continue }                                  // table rows
            if !l.isEmpty, l.allSatisfy({ "-=*_ ".contains($0) }) { continue } // rules

            l = l.replacing(/^#{1,6}\s+/, with: "")   // headings
            l = l.replacing(/^>\s+/, with: "")        // quotes
            l = l.replacing(/^[-*+]\s+/, with: "")    // bullets
            l = l.replacing(/^\d+\.\s+/, with: "")    // ordered items
            if !l.isEmpty { kept.append(l) }
        }

        var joined = kept.joined(separator: " ")
        // Links collapse to their label. A bare URL is noise in a preview, and
        // you cannot click one from a couch anyway.
        joined = joined.replacing(/\[([^\]]+)\]\([^)]*\)/) { String($0.output.1) }
        return joined.replacing(/\s{2,}/, with: " ")
    }
}

extension MarkdownDocument {
    /// Prints the block structure of a sample to the diag log. Exists because the parser is the
    /// part with real logic — fences swallowing headings, ordered lists keeping the author's
    /// numbering, an unterminated fence at the end of a truncated reply — and none of that is
    /// visible by looking at the rendered result. Exercises the SHIPPING parser rather than a
    /// copy of it, which a standalone script could not.
    static func selfTest() {
        let sample = """
        ## What a rebase does

        Rebase **replays** your commits onto a new base. Use `git rebase main`.

        1. Find the merge base
        2. Save each commit as a patch
        12. Reapply them in order

        - Keeps history linear
        - Avoids a merge commit

        ```bash
        # a comment, NOT a heading
        git rebase -i HEAD~3
        ```

        > Rewriting shared history is the hazard.

        | col | col |
        |-----|-----|
        | a   | b   |

        ---

        See [the docs](https://git-scm.com/docs) for detail.

        ```mermaid
        sequenceDiagram
            participant U as User
            participant C as Client App
            participant A as Auth Server
            participant R as Resource Server
        
            U->>C: Click "Login with Provider"
            C->>A: Redirect to /authorize (client_id, redirect_uri, scope, state)
            A->>U: Show consent screen
            U->>A: Approve access
            A-->>C: Redirect back with authorization code
            C->>A: POST /token (code, client_secret)
            A-->>C: Access token (+ refresh token)
            C->>R: Request user data (Bearer token)
            R-->>C: Return protected resource
        ```

        ```mermaid
        graph TD
          A-->B
        ```

        ```swift
        let unterminated = true
        """
        for b in blocks(sample) {
            switch b {
            case .heading(let l, let t): Diag.log("md: H\(l) \(t.characters.count) chars — \(String(t.characters.prefix(30)))")
            case .paragraph(let t):      Diag.log("md: P — \(String(t.characters.prefix(44)))")
            case .listItem(let m, let t, let o): Diag.log("md: \(o ? "OL" : "UL") '\(m)' — \(String(t.characters.prefix(34)))")
            case .code(let lang, let ls): Diag.log("md: CODE[\(lang.isEmpty ? "-" : lang)] \(ls.count) lines — \(ls.first ?? "")")
            case .quote(let t):          Diag.log("md: QUOTE — \(String(t.characters.prefix(34)))")
            case .rule:                  Diag.log("md: RULE")
            case .table(let r):          Diag.log("md: TABLE \(r) rows")
            case .diagram(let d):
                Diag.log("md: DIAGRAM \(d.participants.count) participants "
                         + "[\(d.participants.map(\.label).joined(separator: ", "))], "
                         + "\(d.rows.count) rows, \(d.bands.count) bands")
            }
        }
    }
}
