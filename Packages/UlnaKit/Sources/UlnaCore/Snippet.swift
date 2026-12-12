import Foundation

/// LSP / VS Code snippet syntax, reduced to plain text plus tab-stop ranges.
///
/// Supports `$1`, `${1}`, `${1:placeholder}` (nested), `${1|a,b|}` (first choice), `$0`, variables like
/// `$TM_FILENAME` / `${VAR:default}` (default or empty), and `\` escapes. Malformed input degrades to literal text.
public struct Snippet: Equatable, Sendable {
    public struct TabStop: Equatable, Sendable {
        public var index: Int
        /// UTF-16 range within `text`.
        public var range: NSRange
    }

    public var text: String
    /// Ordered by index, with `$0` last. Empty when the snippet has none.
    public var tabStops: [TabStop]

    /// Where the caret goes first: the first tab stop's range, else the end of the text.
    public var initialSelection: NSRange {
        tabStops.first?.range ?? NSRange(location: (text as NSString).length, length: 0)
    }

    /// Re-indents multi-line insertion text to the line it lands on: every line after the first gets
    /// `lineIndent`, and the server's leading tabs become `unit` (spaces when the editor indents with spaces).
    public static func adjustIndentation(_ text: String, lineIndent: String, unit: String) -> String {
        guard text.contains("\n") else { return text }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var result = String(lines[0])
        for line in lines.dropFirst() {
            let tabs = line.prefix { $0 == "\t" }.count
            let body = line.dropFirst(tabs)
            // Blank lines stay blank rather than gaining trailing whitespace.
            let indent = body.isEmpty ? "" : lineIndent + String(repeating: unit, count: tabs)
            result += "\n" + indent + body
        }
        return result
    }

    public static func parse(_ source: String) -> Snippet {
        // Pass 1 learns each tab stop's placeholder text; pass 2 repeats it at mirrors (`${1:i} … $1`).
        var first = Parser(Array(source), defaults: [:])
        let firstText = first.parse(until: nil) as NSString
        var defaults: [Int: String] = [:]
        for stop in first.stops where stop.range.length > 0 && defaults[stop.index] == nil {
            defaults[stop.index] = firstText.substring(with: stop.range)
        }
        var parser = Parser(Array(source), defaults: defaults)
        let text = parser.parse(until: nil)
        let stops = parser.stops
            .sorted { lhs, rhs in
                let left = lhs.index == 0 ? Int.max : lhs.index
                let right = rhs.index == 0 ? Int.max : rhs.index
                return left == right ? lhs.range.location < rhs.range.location : left < right
            }
        // Keep the first occurrence of each index (mirrors are not edited together yet).
        var seen = Set<Int>()
        let unique = stops.filter { seen.insert($0.index).inserted }
        return Snippet(text: text, tabStops: unique)
    }

    private struct Parser {
        let chars: [Character]
        let defaults: [Int: String]
        var position = 0
        var output = ""
        var stops: [TabStop] = []

        init(_ chars: [Character], defaults: [Int: String]) {
            self.chars = chars
            self.defaults = defaults
        }

        /// A bare `$N` / `${N}`: inserts the placeholder text of that stop, if any.
        mutating func appendMirror(_ index: Int) {
            let begin = utf16Length
            output += defaults[index] ?? ""
            stops.append(TabStop(index: index, range: NSRange(location: begin, length: utf16Length - begin)))
        }

        var utf16Length: Int { (output as NSString).length }

        /// Parses until `terminator` (not consumed) or end. Returns the full output so far.
        mutating func parse(until terminator: Character?) -> String {
            while position < chars.count {
                let character = chars[position]
                if let terminator, character == terminator { break }
                if character == "\\", position + 1 < chars.count, "$}\\,|".contains(chars[position + 1]) {
                    output.append(chars[position + 1])
                    position += 2
                } else if character == "$" {
                    parseDollar()
                } else {
                    output.append(character)
                    position += 1
                }
            }
            return output
        }

        mutating func parseDollar() {
            let start = position
            position += 1 // `$`
            guard position < chars.count else { output.append("$"); return }

            if chars[position].isNumber {
                appendMirror(readNumber())
                return
            }
            if chars[position] == "{" {
                position += 1
                if position < chars.count, chars[position].isNumber {
                    parseBracedTabStop(start: start)
                } else {
                    parseBracedVariable(start: start)
                }
                return
            }
            if chars[position] == "_" || chars[position].isLetter {
                _ = readName() // variable: resolve to empty
                return
            }
            output.append("$")
        }

        mutating func parseBracedTabStop(start: Int) {
            let index = readNumber()
            let begin = utf16Length
            guard position < chars.count else { return fallback(from: start, outputLength: begin) }
            switch chars[position] {
            case "}":
                position += 1
                return appendMirror(index)
            case ":":
                position += 1
                _ = parse(until: "}")
                guard position < chars.count else { return fallback(from: start, outputLength: begin) }
                position += 1
            case "|":
                position += 1
                var choice = ""
                var first = true
                while position < chars.count, chars[position] != "|" {
                    if chars[position] == "," { first = false } else if first { choice.append(chars[position]) }
                    position += 1
                }
                position += 1 // `|`
                if position < chars.count, chars[position] == "}" { position += 1 }
                output += choice
            default:
                return fallback(from: start, outputLength: begin)
            }
            stops.append(TabStop(index: index, range: NSRange(location: begin, length: utf16Length - begin)))
        }

        mutating func parseBracedVariable(start: Int) {
            let begin = utf16Length
            let name = readName()
            guard !name.isEmpty, position < chars.count else { return fallback(from: start, outputLength: begin) }
            if chars[position] == "}" {
                position += 1
            } else if chars[position] == ":" {
                position += 1
                _ = parse(until: "}")
                if position < chars.count { position += 1 }
            } else {
                // Transforms (`${VAR/regex/format/}`) are unsupported: skip to the closing brace.
                while position < chars.count, chars[position] != "}" { position += 1 }
                if position < chars.count { position += 1 }
            }
        }

        /// Malformed construct: emit the raw source text from `start` instead.
        mutating func fallback(from start: Int, outputLength: Int) {
            let ns = output as NSString
            output = ns.substring(to: min(outputLength, ns.length))
            stops.removeAll { $0.range.location >= outputLength }
            output += String(chars[start..<min(position, chars.count)])
        }

        mutating func readNumber() -> Int {
            var digits = ""
            while position < chars.count, chars[position].isNumber, digits.count < 6 {
                digits.append(chars[position])
                position += 1
            }
            return Int(digits) ?? 0
        }

        mutating func readName() -> String {
            var name = ""
            while position < chars.count, chars[position] == "_" || chars[position].isLetter || chars[position].isNumber {
                name.append(chars[position])
                position += 1
            }
            return name
        }
    }
}
