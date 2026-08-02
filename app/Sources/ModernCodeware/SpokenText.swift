import Foundation

/// Markdown → what a person would actually say.
///
/// Claude writes for a screen: backticks, asterisks, headings, bullets, fenced code, tables. Fed
/// straight to a speech model that is all pronounced — "star star fixed star star", file paths read
/// character by character, and a twenty-line diff recited as words. The screen wants the markup and
/// the ear does not, so the two need different renderings of the same answer.
///
/// This reuses `MarkdownDocument` rather than running regexes over the raw text, which matters for
/// a reason that is easy to miss: the parser is already the thing that decides what a code block IS
/// in this app, and a second, looser opinion living here would eventually disagree with the one on
/// screen. One parser, two renderers.
@MainActor
enum SpokenText {
    /// Speech for a chunk of markdown, or "" if there is nothing worth saying.
    static func render(_ markdown: String) -> String {
        var parts: [String] = []
        for block in MarkdownDocument.blocks(markdown) {
            switch block {
            // Headings are spoken, and end with a full stop they usually lack in the source. The
            // stop is not decoration: it is what makes the model put a beat after the heading
            // instead of running it into the sentence below, which is the whole reason a heading
            // reads as a heading out loud.
            case .heading(_, let text):
                parts.append(sentence(String(text.characters)))
            case .paragraph(let text):
                parts.append(String(text.characters))
            case .quote(let text):
                parts.append(String(text.characters))
            // List items get a terminator each, for the same reason as headings — without one the
            // model reads a bulleted list as a single breathless run-on.
            case .listItem(_, let text, _):
                parts.append(sentence(String(text.characters)))
            // SILENT. A code block read aloud is unintelligible, and it is also the single most
            // expensive thing that could be sent — this is billed per character. The card on screen
            // still shows it; the ear is not the surface for it.
            case .code, .diagram, .rule:
                continue
            // A table is a shape, and shapes do not survive being read out. Saying nothing is
            // better than reciting cells: the answer's prose almost always states the point the
            // table illustrates, so nothing is lost.
            case .table:
                continue
            }
        }
        return clean(parts.joined(separator: " "))
    }

    private static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return "" }
        return ".!?:;".contains(last) ? trimmed : trimmed + "."
    }

    /// What survives the parser but should still not be pronounced.
    ///
    /// `AttributedString(markdown:)` strips the INLINE markup — bold, italics, backticks, link
    /// syntax — so this is only about characters that are legitimate text and still read badly.
    private static func clean(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for character in text {
            switch character {
            // The controller glyphs. Ⓐ has no pronunciation, and a model handed one either says
            // nothing or invents something; "the A button" is what a person would say anyway.
            case "Ⓐ": out += "the A button"
            case "Ⓑ": out += "the B button"
            case "Ⓧ": out += "the X button"
            case "Ⓨ": out += "the Y button"
            case "☰": out += "the menu button"
            // An em dash is a pause in writing and a nothing in speech. A comma is the closest
            // thing the model will actually honour.
            case "—", "–": out += ","
            case "…": out += "."
            // Arrows are the one piece of notation this app's own prose is full of — "haiku →
            // opus", "low → max" — and they are read as nothing at all, which turns a sequence
            // into two nouns touching.
            case "→", "➔", "⟶": out += " to "
            case "←": out += " back to "
            default: out.append(character)
            }
        }
        // Collapse the whitespace the block joins leave behind. Newlines especially: they are
        // block structure, not pauses, and the terminators added above already carry the rhythm.
        var joined = out.split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        // The substitutions above are whitespace-agnostic, so " — hold" becomes " , hold". Left
        // alone the model reads the orphaned comma as a pause in the wrong place.
        for stray in [" ,", " .", " ;", " :"] {
            joined = joined.replacingOccurrences(of: stray, with: String(stray.dropFirst()))
        }
        return joined
    }

    /// Self-test hook: MCW_SPOKEN_TEST logs what a sample would be read as.
    ///
    /// Exists because the failure this guards against is inaudible from the code — the render can
    /// look right and still be wrong about which blocks it dropped, and the only way that surfaces
    /// otherwise is a bill for reading a diff aloud.
    static func selfTest() {
        let sample = """
        ## The radial is **live**

        I fixed the routing in `ControllerInput.swift` — hold Ⓨ for about a third of a second.

        - Model cycles haiku → opus
        - Effort cycles low → max

        ```swift
        pad.buttonY.pressedChangedHandler = { _, _, pressed in }
        ```

        | Sector | Cycles |
        |---|---|
        | Model | four |

        See [the controls doc](CONTROLS.md) for the rest.
        """
        let spoken = render(sample)
        Diag.log("spoken: \(sample.count) chars of markdown -> \(spoken.count) spoken")
        Diag.log("spoken: \(spoken)")
    }
}
