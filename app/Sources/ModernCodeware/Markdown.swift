import Foundation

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
