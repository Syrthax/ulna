import Foundation

/// A replacement the editor should make instead of the default behaviour, plus where the caret goes after.
public struct AssistEdit: Equatable, Sendable {
    public var range: NSRange
    public var text: String
    public var selection: NSRange

    public init(range: NSRange, text: String, selection: NSRange) {
        self.range = range
        self.text = text
        self.selection = selection
    }

    /// No text change, only a caret move (typing over an existing closer).
    public var isCaretMoveOnly: Bool { range.length == 0 && text.isEmpty }
}

/// VS Code-style typing assistance: auto-closing pairs, typing over closers, deleting empty pairs,
/// wrapping selections, smart Return between brackets, and outdenting a closer typed on a blank line.
///
/// Pure functions over an `NSString` + selection, so they're unit tested and can never touch text out of range.
public struct EditAssist: Sendable {
    public var language: LanguageID
    public var tabWidth: Int
    public var insertSpaces: Bool
    /// Auto-close brackets and quotes (and their type-over, wrap and pair-delete companions).
    public var autoClosePairs: Bool

    public init(language: LanguageID, tabWidth: Int = 4, insertSpaces: Bool = true, autoClosePairs: Bool = true) {
        self.language = language
        self.tabWidth = max(1, tabWidth)
        self.insertSpaces = insertSpaces
        self.autoClosePairs = autoClosePairs
    }

    static let brackets: [String: String] = ["(": ")", "[": "]", "{": "}"]
    static let closers: Set<String> = [")", "]", "}"]

    private var indentUnit: String { insertSpaces ? String(repeating: " ", count: tabWidth) : "\t" }

    private var isProse: Bool { ["plaintext", "markdown"].contains(language.rawValue) }

    /// Quote characters that auto-close in this language.
    private var quotes: Set<String> {
        if language.rawValue == "plaintext" { return [] }
        if language.rawValue == "markdown" { return ["`"] }
        var result: Set<String> = ["\""]
        // `'` is a lifetime in Rust and a char in C-family, but VS Code closes it everywhere except Rust.
        if language.rawValue != "rust" { result.insert("'") }
        if ["javascript", "javascriptreact", "typescript", "typescriptreact", "go", "shellscript", "kotlin"]
            .contains(language.rawValue) { result.insert("`") }
        return result
    }

    // MARK: - Typing

    public func typing(_ typed: String, in text: NSString, selection rawSelection: NSRange) -> AssistEdit? {
        guard typed.utf16.count == 1 else { return nil }
        let selection = text.ulnaClamp(rawSelection)
        let isQuote = autoClosePairs && quotes.contains(typed)
        let closer = autoClosePairs ? Self.brackets[typed] ?? (isQuote ? typed : nil) : nil

        // Wrap a selection: `(` around `abc` → `(abc)` with `abc` still selected.
        if selection.length > 0 {
            guard let closer, !isProse || Self.brackets[typed] != nil else { return nil }
            let inner = text.substring(with: selection)
            return AssistEdit(
                range: selection, text: typed + inner + closer,
                selection: NSRange(location: selection.location + 1, length: selection.length)
            )
        }

        let location = selection.location
        let next = character(in: text, at: location)
        let previous = character(in: text, at: location - 1)

        // Type over a closer or closing quote that's already there.
        if autoClosePairs, Self.closers.contains(typed) || isQuote, next == typed {
            if !isQuote || isInsideString(text, at: location, quote: typed) {
                return AssistEdit(range: NSRange(location: location, length: 0), text: "",
                                  selection: NSRange(location: location + 1, length: 0))
            }
        }

        // Auto-close.
        if let closer {
            let nextAllows = next == nil || next?.first?.isWhitespace == true || [")", "]", "}", ";", ",", ":"].contains(next ?? "")
            var allowed = nextAllows
            if isQuote {
                // Not after a word character (`don't`, `x'`) and not when already inside a string of this quote.
                let afterWord = previous.map { $0.first.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false } ?? false
                allowed = allowed && !afterWord && previous != typed && !isInsideString(text, at: location, quote: typed)
            }
            if allowed {
                return AssistEdit(range: NSRange(location: location, length: 0), text: typed + closer,
                                  selection: NSRange(location: location + 1, length: 0))
            }
        }

        // `}` typed on a blank line: outdent one level, like VS Code's onEnter/outdent rules.
        if Self.closers.contains(typed) {
            let lineStart = text.lineRange(for: NSRange(location: location, length: 0)).location
            let before = text.substring(with: NSRange(location: lineStart, length: location - lineStart))
            if !before.isEmpty, before.allSatisfy({ $0 == " " || $0 == "\t" }) {
                let width = max(0, columns(of: before) - tabWidth)
                let indent = makeIndent(columns: width)
                let replacement = indent + typed
                return AssistEdit(
                    range: NSRange(location: lineStart, length: location - lineStart), text: replacement,
                    selection: NSRange(location: lineStart + (replacement as NSString).length, length: 0)
                )
            }
        }
        return nil
    }

    // MARK: - Backspace

    /// Backspace between an empty pair (`(|)`, `"|"`) deletes both characters.
    public func deleteBackward(in text: NSString, selection rawSelection: NSRange) -> AssistEdit? {
        let selection = text.ulnaClamp(rawSelection)
        guard selection.length == 0, selection.location > 0,
              let previous = character(in: text, at: selection.location - 1),
              let next = character(in: text, at: selection.location) else { return nil }
        guard autoClosePairs else { return nil }
        let pairs = Self.brackets.merging(Dictionary(uniqueKeysWithValues: quotes.map { ($0, $0) })) { first, _ in first }
        guard pairs[previous] == next else { return nil }
        return AssistEdit(range: NSRange(location: selection.location - 1, length: 2), text: "",
                          selection: NSRange(location: selection.location - 1, length: 0))
    }

    // MARK: - Return

    /// Keeps indentation, indents after an opener, and splits `{|}` onto three lines with the caret indented.
    public func newline(in text: NSString, selection rawSelection: NSRange) -> AssistEdit {
        let selection = text.ulnaClamp(rawSelection)
        let location = selection.location
        let lineStart = text.lineRange(for: NSRange(location: location, length: 0)).location
        let before = text.substring(with: NSRange(location: lineStart, length: location - lineStart))
        let indent = String(before.prefix { $0 == " " || $0 == "\t" })
        let trimmed = before.trimmingCharacters(in: .whitespaces)
        let last = trimmed.last.map(String.init)
        let opensBlock = last.map { Self.brackets[$0] != nil } ?? false
            || (language.rawValue == "python" && last == ":")

        let afterLocation = NSMaxRange(selection)
        let next = character(in: text, at: afterLocation)
        let range = selection

        if let last, let closer = Self.brackets[last], next == closer {
            let inner = "\n" + indent + indentUnit
            let replacement = inner + "\n" + indent
            return AssistEdit(range: range, text: replacement,
                              selection: NSRange(location: location + (inner as NSString).length, length: 0))
        }
        let replacement = "\n" + indent + (opensBlock && !isProse ? indentUnit : "")
        return AssistEdit(range: range, text: replacement,
                          selection: NSRange(location: location + (replacement as NSString).length, length: 0))
    }

    // MARK: - Helpers

    private func character(in text: NSString, at location: Int) -> String? {
        guard location >= 0, location < text.length else { return nil }
        return text.substring(with: text.rangeOfComposedCharacterSequence(at: location))
    }

    /// Whether `location` is inside a `quote`-delimited string on its line (odd count of unescaped quotes before it).
    private func isInsideString(_ text: NSString, at location: Int, quote: String) -> Bool {
        let lineStart = text.lineRange(for: NSRange(location: location, length: 0)).location
        let before = text.substring(with: NSRange(location: lineStart, length: location - lineStart))
        var count = 0
        var escaped = false
        for character in before {
            if escaped { escaped = false; continue }
            if character == "\\" { escaped = true; continue }
            if String(character) == quote { count += 1 }
        }
        return count % 2 == 1
    }

    private func columns(of whitespace: String) -> Int {
        whitespace.reduce(0) { $0 + ($1 == "\t" ? tabWidth : 1) }
    }

    private func makeIndent(columns: Int) -> String {
        if insertSpaces { return String(repeating: " ", count: columns) }
        return String(repeating: "\t", count: columns / tabWidth) + String(repeating: " ", count: columns % tabWidth)
    }
}

/// Where the caret is, lexically: used to keep suggestions quiet inside strings and comments.
public enum LexicalContext {
    /// True if `location` is inside a `//` or `#` line comment, or inside a `"`/`'` string, on its line.
    /// Heuristic (single line, no block comments), good enough to suppress quick suggestions.
    public static func isInStringOrComment(_ text: NSString, at location: Int, language: LanguageID) -> Bool {
        let safe = max(0, min(location, text.length))
        let lineStart = text.lineRange(for: NSRange(location: safe, length: 0)).location
        let before = text.substring(with: NSRange(location: lineStart, length: safe - lineStart))
        let hashComments = ["python", "shellscript", "ruby", "yaml", "toml", "makefile"].contains(language.rawValue)
        var quote: Character?
        var escaped = false
        var previous: Character?
        for character in before {
            if let open = quote {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == open { quote = nil }
            } else if character == "\"" || character == "'" || character == "`" {
                quote = character
            } else if character == "/" && previous == "/" {
                return true
            } else if character == "#" && hashComments {
                return true
            }
            previous = character
        }
        return quote != nil
    }
}
