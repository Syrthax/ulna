import Foundation

/// Indentation-based folding (the VS Code default): a line folds when the next non-blank line is indented deeper,
/// and the fold covers every following line that stays deeper. Computed on demand for one line, so nothing is
/// cached and nothing can go stale while typing.
public enum FoldRanges {
    /// Lines `start + 1 ... end` (zero-based, inclusive) hidden when line `start` folds; nil if it isn't foldable.
    public static func fold(startingAt start: Int, in text: NSString, lineStarts: [Int], tabWidth: Int = 4) -> ClosedRange<Int>? {
        guard lineStarts.indices.contains(start) else { return nil }
        guard let base = indent(ofLine: start, text, lineStarts, tabWidth) else { return nil } // blank lines don't fold
        var end: Int?
        var line = start + 1
        while line < lineStarts.count {
            if let value = indent(ofLine: line, text, lineStarts, tabWidth) {
                if value <= base { break }
                end = line
            }
            line += 1
        }
        guard let end else { return nil }
        return (start + 1)...end
    }

    /// Whether `line` could fold, without finding where the fold ends (cheap enough to ask for every visible line).
    public static func isFoldable(line: Int, in text: NSString, lineStarts: [Int], tabWidth: Int = 4) -> Bool {
        guard lineStarts.indices.contains(line), let base = indent(ofLine: line, text, lineStarts, tabWidth) else { return false }
        var next = line + 1
        while next < lineStarts.count {
            if let value = indent(ofLine: next, text, lineStarts, tabWidth) { return value > base }
            next += 1
        }
        return false
    }

    /// The innermost foldable line at or above `line` whose fold covers `line` (or starts on it).
    public static func enclosingFold(of line: Int, in text: NSString, lineStarts: [Int], tabWidth: Int = 4)
        -> (start: Int, hidden: ClosedRange<Int>)? {
        if let own = fold(startingAt: line, in: text, lineStarts: lineStarts, tabWidth: tabWidth) { return (line, own) }
        var candidate = line - 1
        var scanned = 0
        while candidate >= 0, scanned < 5_000 {
            if let hidden = fold(startingAt: candidate, in: text, lineStarts: lineStarts, tabWidth: tabWidth),
               hidden.contains(line) { return (candidate, hidden) }
            candidate -= 1
            scanned += 1
        }
        return nil
    }

    /// The character range hidden when `hidden` lines fold: whole lines, including their terminators.
    public static func characterRange(of hidden: ClosedRange<Int>, lineStarts: [Int], length: Int) -> NSRange {
        let from = lineStarts[hidden.lowerBound]
        let to = hidden.upperBound + 1 < lineStarts.count ? lineStarts[hidden.upperBound + 1] : length
        return NSRange(location: from, length: max(to - from, 0))
    }

    /// Indent width of a line, or nil when it is blank.
    static func indent(ofLine line: Int, _ text: NSString, _ lineStarts: [Int], _ tabWidth: Int) -> Int? {
        var index = lineStarts[line]
        let end = line + 1 < lineStarts.count ? lineStarts[line + 1] : text.length
        var width = 0
        while index < end {
            switch text.character(at: index) {
            case 0x20: width += 1
            case 0x09: width += tabWidth - (width % max(tabWidth, 1))
            case 0x0A, 0x0D: return nil
            default: return width
            }
            index += 1
        }
        return nil
    }
}
