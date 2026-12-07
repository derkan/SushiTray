import Foundation

/// Shell-like tokenizer for Process argv (supports quotes, escapes, `\` line
/// continuation, and `#` comments).
enum CommandTokenizer {
    /// macOS smart dashes turn `--` into `–`/`—`; restore ASCII hyphens for flags.
    static func restoringASCIIHyphens(_ input: String) -> String {
        input
            .replacingOccurrences(of: "\u{2014}", with: "--") // em dash —
            .replacingOccurrences(of: "\u{2013}", with: "--") // en dash –
            .replacingOccurrences(
                of: #"(^|[\s])-{3,}"#,
                with: "$1--",
                options: .regularExpression
            )
    }

    /// Shell-style comment removal: `#` at the start of a word (outside quotes,
    /// unescaped) runs to the end of the line. Mirrors bash: `#` inside quotes,
    /// mid-word `#` (`a#b`, `"foo"#bar`), and `\#` stay literal, and a trailing
    /// `\` inside a comment is literal — the comment ends at the newline instead
    /// of swallowing the next line's continuation. The newline itself is kept so
    /// it still separates tokens.
    private static func removingComments(_ input: String) -> String {
        var result: [Character] = []
        var inSingle = false
        var inDouble = false
        var escape = false
        var wordStarted = false
        let chars = Array(input)

        var i = 0
        while i < chars.count {
            let c = chars[i]
            if escape {
                result.append(c)
                // An escaped newline is a line continuation, not a word character.
                if c != "\n" && c != "\r" { wordStarted = true }
                escape = false
                i += 1
                continue
            }
            if c == "\\" && !inSingle {
                escape = true
                i += 1
                continue
            }
            if c == "'" && !inDouble {
                inSingle.toggle()
                wordStarted = true
                result.append(c)
                i += 1
                continue
            }
            if c == "\"" && !inSingle {
                inDouble.toggle()
                wordStarted = true
                result.append(c)
                i += 1
                continue
            }
            if c == "#" && !inSingle && !inDouble && !wordStarted {
                while i < chars.count && chars[i] != "\n" { i += 1 }
                continue
            }
            if (c == " " || c == "\t" || c == "\n" || c == "\r") && !inSingle && !inDouble {
                wordStarted = false
                result.append(c)
                i += 1
                continue
            }
            wordStarted = true
            result.append(c)
            i += 1
        }
        return String(result)
    }

    static func tokenize(_ input: String) -> [String] {
        // Swift folds CR+LF into a single grapheme cluster, so normalize line
        // endings first; then drop comments, then join continuations.
        let unix = input.replacingOccurrences(of: "\r\n", with: "\n")
        let normalized = removingComments(restoringASCIIHyphens(unix)).replacingOccurrences(
            of: #"\\\r?\n"#,
            with: " ",
            options: .regularExpression
        )
        var tokens: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escape = false
        let chars = Array(normalized)

        var i = 0
        while i < chars.count {
            let c = chars[i]
            if escape {
                current.append(c)
                escape = false
                i += 1
                continue
            }
            if c == "\\" && !inSingle {
                escape = true
                i += 1
                continue
            }
            if c == "'" && !inDouble {
                inSingle.toggle()
                i += 1
                continue
            }
            if c == "\"" && !inSingle {
                inDouble.toggle()
                i += 1
                continue
            }
            if (c == " " || c == "\t" || c == "\n" || c == "\r") && !inSingle && !inDouble {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                i += 1
                continue
            }
            current.append(c)
            i += 1
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }
}
