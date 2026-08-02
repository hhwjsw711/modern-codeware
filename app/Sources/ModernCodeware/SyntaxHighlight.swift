import SwiftUI

/// Colour for fenced code, for the languages we actually get handed.
///
/// A scanner rather than a library, matching the markdown parser next door and for the same reason:
/// the alternatives are a JavaScriptCore bridge to highlight.js, which means shipping a JS engine
/// and a stylesheet to colour eight lines of text, or a full Swift grammar library that is mostly
/// machinery for languages this console never sees.
///
/// AT TEN FEET, precision is not the point. You are not reading this code, you are recognising its
/// SHAPE — where the strings are, which line is a comment, is this the function or the call. Broad
/// strokes in six colours do that as well as a real parser would, and the failure mode of a scanner
/// getting a nested generic wrong is a word in the wrong colour, not a wrong answer.
///
/// UNKNOWN LANGUAGES ARE NOT GUESSED. A fence tagged with something not in the table renders exactly
/// as it did before, plain. Guessing between `#` and `//` on an unlabelled block is how a scanner
/// paints half a file as a comment, and being confidently wrong is worse here than doing nothing.
enum SyntaxHighlight {
    /// Xcode's dark palette, near enough. These are absolute colours rather than semantic styles
    /// because the surfaces they land on are dark glass, and the whole point is hue — `.secondary`
    /// on a keyword would defeat it.
    enum Palette {
        static let plain = Color.white.opacity(0.86)
        static let keyword = Color(red: 0.98, green: 0.47, blue: 0.66)
        static let string = Color(red: 0.55, green: 0.85, blue: 0.56)
        static let comment = Color.white.opacity(0.36)
        static let number = Color(red: 1.00, green: 0.73, blue: 0.44)
        static let type = Color(red: 0.45, green: 0.82, blue: 0.94)
    }

    struct Language {
        let lineComment: String?
        let blockComment: (open: String, close: String)?
        let quotes: Set<Character>
        let keywords: Set<String>
        /// Whether a Capitalised word is a type worth colouring. True for Swift and friends, false
        /// for bash and JSON, where capitalised words are just words.
        let capitalsAreTypes: Bool
    }

    /// Carried BETWEEN lines. A `/* */` that opens on one line and closes four later is the case a
    /// per-line highlighter gets wrong, and it is common in this codebase in particular.
    struct State {
        var inBlockComment = false
    }

    private static let cFamily: Set<String> = [
        "if", "else", "for", "while", "return", "break", "continue", "switch", "case", "default",
        "class", "struct", "enum", "func", "function", "let", "var", "const", "new", "this",
        "import", "export", "from", "as", "in", "of", "try", "catch", "finally", "throw", "throws",
        "async", "await", "true", "false", "null", "nil", "void", "public", "private", "static",
        "extends", "implements", "interface", "type", "typeof", "instanceof", "delete", "yield",
    ]

    private static let table: [String: Language] = {
        let swift = Language(
            lineComment: "//", blockComment: ("/*", "*/"), quotes: ["\""],
            keywords: cFamily.union([
                "guard", "defer", "protocol", "extension", "where", "some", "any", "self", "Self",
                "init", "deinit", "subscript", "lazy", "weak", "unowned", "mutating", "override",
                "final", "open", "internal", "fileprivate", "inout", "associatedtype", "typealias",
                "repeat", "is", "rethrows", "@MainActor", "actor", "nonisolated",
            ]),
            capitalsAreTypes: true)
        let js = Language(
            lineComment: "//", blockComment: ("/*", "*/"), quotes: ["\"", "'", "`"],
            keywords: cFamily.union(["undefined", "console", "require", "module", "exports"]),
            capitalsAreTypes: true)
        let python = Language(
            lineComment: "#", blockComment: nil, quotes: ["\"", "'"],
            keywords: ["def", "class", "return", "if", "elif", "else", "for", "while", "in", "is",
                       "not", "and", "or", "import", "from", "as", "with", "try", "except",
                       "finally", "raise", "lambda", "None", "True", "False", "pass", "break",
                       "continue", "yield", "global", "nonlocal", "assert", "async", "await",
                       "self", "del"],
            capitalsAreTypes: true)
        let shell = Language(
            lineComment: "#", blockComment: nil, quotes: ["\"", "'"],
            keywords: ["if", "then", "else", "elif", "fi", "for", "while", "do", "done", "case",
                       "esac", "function", "return", "export", "local", "echo", "cd", "set",
                       "unset", "source", "exit", "in"],
            capitalsAreTypes: false)
        let json = Language(
            lineComment: nil, blockComment: nil, quotes: ["\""],
            keywords: ["true", "false", "null"], capitalsAreTypes: false)
        let rust = Language(
            lineComment: "//", blockComment: ("/*", "*/"), quotes: ["\""],
            keywords: cFamily.union(["fn", "mut", "impl", "trait", "pub", "use", "mod", "match",
                                     "crate", "Some", "None", "Ok", "Err", "unsafe", "dyn", "move"]),
            capitalsAreTypes: true)
        let go = Language(
            lineComment: "//", blockComment: ("/*", "*/"), quotes: ["\"", "`"],
            keywords: cFamily.union(["package", "defer", "go", "chan", "range", "map", "select",
                                     "fallthrough", "goto"]),
            capitalsAreTypes: true)
        return [
            "swift": swift,
            "js": js, "javascript": js, "jsx": js, "mjs": js,
            "ts": js, "typescript": js, "tsx": js,
            "py": python, "python": python,
            "sh": shell, "bash": shell, "zsh": shell, "shell": shell, "console": shell,
            "json": json,
            "rs": rust, "rust": rust,
            "go": go, "golang": go,
            "c": js, "cpp": js, "java": js, "kotlin": js, "kt": js,
        ]
    }()

    static func language(for tag: String) -> Language? {
        table[tag.lowercased().trimmingCharacters(in: .whitespaces)]
    }

    /// One line, coloured. `state` carries block-comment nesting to the next line.
    static func line(_ text: String, _ lang: Language, _ state: inout State) -> AttributedString {
        var out = AttributedString()
        let chars = Array(text)
        var i = 0

        func append(_ range: Range<Int>, _ colour: Color) {
            guard !range.isEmpty else { return }
            var piece = AttributedString(String(chars[range]))
            piece.foregroundColor = colour
            out += piece
        }
        func matches(_ token: String, at index: Int) -> Bool {
            let t = Array(token)
            guard index + t.count <= chars.count else { return false }
            return Array(chars[index ..< index + t.count]) == t
        }
        func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "@" }

        while i < chars.count {
            // Inside a block comment that opened on an earlier line: consume to its close, or the
            // whole line if it does not close here.
            if state.inBlockComment, let close = lang.blockComment?.close {
                var j = i
                while j < chars.count, !matches(close, at: j) { j += 1 }
                if j < chars.count {
                    append(i ..< j + close.count, Palette.comment)
                    i = j + close.count
                    state.inBlockComment = false
                } else {
                    append(i ..< chars.count, Palette.comment)
                    i = chars.count
                }
                continue
            }
            if let marker = lang.lineComment, matches(marker, at: i) {
                append(i ..< chars.count, Palette.comment)
                break
            }
            if let block = lang.blockComment, matches(block.open, at: i) {
                state.inBlockComment = true
                i += block.open.count
                append(i - block.open.count ..< i, Palette.comment)
                continue
            }
            let c = chars[i]
            if lang.quotes.contains(c) {
                // Backslash escapes are honoured so that "she said \" ..." does not end early. An
                // unterminated quote colours to end of line rather than bleeding into the next —
                // in practice that is a broken snippet, not a multi-line string.
                var j = i + 1
                while j < chars.count {
                    if chars[j] == "\\" { j += 2; continue }
                    if chars[j] == c { j += 1; break }
                    j += 1
                }
                append(i ..< min(j, chars.count), Palette.string)
                i = min(j, chars.count)
                continue
            }
            // A digit only starts a number when it is not part of an identifier, so the 2 in
            // `utf8Decode2` stays one word.
            if c.isNumber, i == 0 || !isWord(chars[i - 1]) {
                var j = i
                while j < chars.count, chars[j].isHexDigit || "._xXbBoOeE".contains(chars[j]) { j += 1 }
                append(i ..< j, Palette.number)
                i = j
                continue
            }
            if isWord(c), i == 0 || !isWord(chars[i - 1]) {
                var j = i
                while j < chars.count, isWord(chars[j]) { j += 1 }
                let word = String(chars[i ..< j])
                let colour: Color = lang.keywords.contains(word) ? Palette.keyword
                    : (lang.capitalsAreTypes && (word.first?.isUppercase ?? false)) ? Palette.type
                    : Palette.plain
                append(i ..< j, colour)
                i = j
                continue
            }
            append(i ..< i + 1, Palette.plain)
            i += 1
        }
        return out
    }

    /// Self-test hook: MCW_SYNTAX_TEST logs the colour of every token in a sample.
    ///
    /// Worth having because this is the one feature whose output I cannot check by reading a log
    /// line — it is entirely about colour, and "it rendered" says nothing about whether the right
    /// words got the right hue. Naming the colours turns it back into text.
    /// Highlight real markdown — a whole agent answer — through the SAME parse the view does, and
    /// log the colours. Canned samples only prove the scanner handles what I thought to write; this
    /// proves it handles what the model actually emits, which is the thing that ships.
    @MainActor static func report(markdown: String) {
        for block in MarkdownDocument.blocks(markdown) {
            guard case .code(let tag, let lines) = block else { continue }
            guard let lang = language(for: tag) else {
                Diag.log("syntax[\(tag.isEmpty ? "untagged" : tag)] plain, \(lines.count) lines")
                continue
            }
            var state = State()
            Diag.log("syntax[\(tag)] \(lines.count) lines:")
            for line in lines {
                let coloured = Self.line(line, lang, &state)
                let runs = coloured.runs.map { "\(name($0.foregroundColor)):\(String(coloured[$0.range].characters))" }
                Diag.log("  " + runs.joined(separator: " | "))
            }
        }
    }

    static func selfTest() {
        let samples: [(String, [String])] = [
            ("swift", ["/* a block", "   still comment */ let x = 42  // trailing",
                       "struct Foo { var name = \"hi\" }"]),
            ("python", ["def go(n=3):  # count", "    return f'{n} items'"]),
            ("bash", ["export KEY=1  # set it", "echo \"done\""]),
            ("json", ["{\"a\": 1, \"b\": true}"]),
            ("brainfuck", ["+++[->+++<]  // not a language we know"]),
        ]
        for (tag, lines) in samples {
            guard let lang = language(for: tag) else {
                Diag.log("syntax: \(tag) — not highlighted (correct: unknown languages stay plain)")
                continue
            }
            var state = State()
            for line in lines {
                let coloured = Self.line(line, lang, &state)
                let runs = coloured.runs.map { run -> String in
                    let text = String(coloured[run.range].characters)
                    return "\(name(run.foregroundColor)):\(text)"
                }
                Diag.log("syntax[\(tag)] \(runs.joined(separator: " | "))")
            }
        }
    }

    private static func name(_ colour: Color?) -> String {
        switch colour {
        case Palette.keyword: "kw"
        case Palette.string:  "str"
        case Palette.comment: "com"
        case Palette.number:  "num"
        case Palette.type:    "type"
        default:              "plain"
        }
    }
}
