import Foundation
import Testing
@testable import UlnaCore

@Suite("Incremental line states")
struct LineStateCacheTests {
    /// Fresh, non-incremental states for comparison.
    func fullStates(_ lines: [String], _ tokenizer: SyntaxTokenizer) -> [LexState] {
        var state = LexState.initial(for: tokenizer.grammar)
        var result = [state]
        for line in lines.dropLast() {
            _ = tokenizer.tokenize(Array(line.utf16), state: &state)
            result.append(state)
        }
        return result
    }

    @Test(arguments: ["c", "javascript", "python", "html", "markdown", "css"])
    func randomEditsMatchFullRelex(language: String) {
        let tokenizer = SyntaxTokenizer(language: LanguageID(language))
        let fragments = ["int a = 1;", "/*", "*/", "\"str", "\"", "'''", "`", "<script>", "</script>", "<!--", "-->",
                         "```", "x", "", "{", "}", "// c", "<style>", "</style>", "a /* b */ c"]
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            var lines = (0..<Int.random(in: 1...60, using: &generator)).map { _ in fragments.randomElement(using: &generator) ?? "" }
            var cache = LineStateCache(tokenizer: tokenizer)
            cache.ensure(through: lines.count - 1, lineCount: lines.count) { Array(lines[$0].utf16) }
            for _ in 0..<25 {
                // Edit: replace lines [start, start+removed) inside one line span with `added` new lines.
                let start = Int.random(in: 0..<lines.count, using: &generator)
                let removed = Int.random(in: 0...min(3, lines.count - 1 - start), using: &generator)
                let replacement = (0...Int.random(in: 0...3, using: &generator)).map { _ in
                    fragments.randomElement(using: &generator) ?? ""
                }
                cache.willEdit(line: start, removedLines: removed, addedLines: replacement.count - 1)
                lines.replaceSubrange(start...(start + removed), with: replacement)
                // Sometimes only look at part of the file, like a viewport.
                let through = Bool.random(using: &generator) ? lines.count - 1 : Int.random(in: 0..<lines.count, using: &generator)
                cache.ensure(through: through, lineCount: lines.count) { Array(lines[$0].utf16) }
                let expected = fullStates(lines, tokenizer)
                for line in 0...through {
                    #expect(cache.state(at: line) == expected[line], "line \(line) of \(lines.count) in \(language)")
                }
            }
        }
    }
}
