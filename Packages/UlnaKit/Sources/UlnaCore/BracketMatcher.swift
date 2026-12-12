import Foundation

/// Finds the bracket matching the one next to the caret. Only the same bracket kind is counted, so a stray `)` in
/// a string can't hide a `{` / `}` match; scanning is bounded so it stays instant in huge files.
public enum BracketMatcher {
    private static let pairs: [(open: unichar, close: unichar)] = [
        (0x28, 0x29), // ( )
        (0x5B, 0x5D), // [ ]
        (0x7B, 0x7D), // { }
    ]
    public static let maxScan = 50_000

    /// The two bracket ranges (the one at the caret and its partner), or nil.
    public static func match(in text: NSString, caret: Int) -> (NSRange, NSRange)? {
        let length = text.length
        guard length > 0 else { return nil }
        let caret = min(max(caret, 0), length)
        // A bracket just after the caret wins over one just before it, as in other editors.
        for offset in [caret, caret - 1] where offset >= 0 && offset < length {
            let unit = text.character(at: offset)
            for pair in pairs {
                if unit == pair.open, let partner = scan(text, from: offset, pair: pair, forward: true) {
                    return (NSRange(location: offset, length: 1), NSRange(location: partner, length: 1))
                }
                if unit == pair.close, let partner = scan(text, from: offset, pair: pair, forward: false) {
                    return (NSRange(location: offset, length: 1), NSRange(location: partner, length: 1))
                }
            }
        }
        return nil
    }

    private static func scan(_ text: NSString, from start: Int, pair: (open: unichar, close: unichar), forward: Bool) -> Int? {
        var depth = 0
        var index = start
        let step = forward ? 1 : -1
        let limit = forward ? min(text.length, start + maxScan) : max(-1, start - maxScan)
        while index != limit {
            let unit = text.character(at: index)
            if unit == (forward ? pair.open : pair.close) {
                depth += 1
            } else if unit == (forward ? pair.close : pair.open) {
                depth -= 1
                if depth == 0 { return index }
            }
            index += step
        }
        return nil
    }
}
