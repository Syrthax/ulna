import Foundation

/// Lexer state at the start of every line, kept up to date incrementally.
///
/// After an edit the old states are kept, shifted for added or removed lines. Re-lexing restarts at the edited
/// line and stops as soon as a recomputed state equals the old one below every pending edit: the text after that
/// point is unchanged, so the old states after it are still right. Ordinary typing re-lexes one or two lines.
public struct LineStateCache: Sendable {
    public let tokenizer: SyntaxTokenizer
    /// `states[i]` is the state at the start of line i; only the first `validCount` are trusted.
    private(set) var states: [LexState]
    public private(set) var validCount = 1
    /// Convergence may be trusted only on lines after this one (the end of every edit since states were whole).
    private var convergeAfter: Int?
    /// Old states from this line on predate a pass that stopped early (at the viewport). States between the last
    /// pass's end and here belong to a newer text than those below, so converging above this line would mix them.
    private var staleFrom: Int?

    public init(tokenizer: SyntaxTokenizer) {
        self.tokenizer = tokenizer
        states = [LexState.initial(for: tokenizer.grammar)]
    }

    public mutating func reset() {
        states = [LexState.initial(for: tokenizer.grammar)]
        validCount = 1
        convergeAfter = nil
        staleFrom = nil
    }

    /// Before an edit starting on `editLine` that removes `removedLines` line breaks and adds `addedLines`.
    public mutating func willEdit(line editLine: Int, removedLines: Int, addedLines: Int) {
        let editLine = max(editLine, 0)
        let first = editLine + 1
        if first < states.count {
            let last = min(editLine + max(removedLines, 0), states.count - 1)
            if first <= last { states.removeSubrange(first...last) }
            let filler = states[min(editLine, states.count - 1)]
            states.insert(contentsOf: repeatElement(filler, count: max(addedLines, 0)), at: min(first, states.count))
        }
        validCount = max(1, min(validCount, editLine + 1))
        let shift = { (line: Int) in line > editLine ? max(editLine + 1, line + addedLines - removedLines) : line }
        convergeAfter = max(convergeAfter.map(shift) ?? editLine + addedLines, editLine + addedLines)
        staleFrom = staleFrom.map(shift)
    }

    /// Makes states valid through `line`, lexing at most `budget` lines. Returns false if the budget ran out
    /// first (call again later). `text(i)` returns line i's UTF-16 (without its line break).
    @discardableResult
    public mutating func ensure(
        through line: Int, lineCount: Int, budget: Int = .max, text: (Int) -> [UInt16]
    ) -> Bool {
        var remaining = budget
        if states.count > lineCount { states.removeSubrange(max(lineCount, 1)...) }
        validCount = min(validCount, states.count)
        while validCount <= line, validCount < lineCount {
            if remaining <= 0 { break }
            remaining -= 1
            var state = states[validCount - 1]
            _ = tokenizer.tokenize(text(validCount - 1), state: &state)
            if validCount < states.count {
                if let converge = convergeAfter, validCount > converge, validCount >= (staleFrom ?? 0),
                   states[validCount] == state {
                    validCount = states.count
                    convergeAfter = nil
                    staleFrom = nil
                    continue
                }
                states[validCount] = state
            } else {
                states.append(state)
            }
            validCount += 1
        }
        if validCount >= states.count {
            convergeAfter = nil
            staleFrom = nil
        } else {
            staleFrom = max(staleFrom ?? 0, validCount)
        }
        return validCount > min(line, lineCount - 1)
    }

    /// State at the start of `line`; only call for `line < validCount`.
    public func state(at line: Int) -> LexState {
        states[min(max(line, 0), states.count - 1)]
    }
}
