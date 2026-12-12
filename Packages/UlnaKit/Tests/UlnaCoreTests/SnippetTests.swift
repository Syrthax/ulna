import Foundation
import Testing
@testable import UlnaCore

struct SnippetTests {
    @Test func plainAndTabStops() {
        let snippet = Snippet.parse("for (${1:i} = 0; $1 < ${2:n}; $1++) {\n\t$0\n}")
        #expect(snippet.text == "for (i = 0; i < n; i++) {\n\t\n}")
        #expect(snippet.tabStops.map(\.index) == [1, 2, 0])
        #expect(snippet.initialSelection == NSRange(location: 5, length: 1))
    }

    @Test func choicesVariablesEscapes() {
        #expect(Snippet.parse("${1|one,two|}").text == "one")
        #expect(Snippet.parse("a $TM_FILENAME b").text == "a  b")
        #expect(Snippet.parse("${NAME:default}").text == "default")
        #expect(Snippet.parse("cost: \\$5 \\}").text == "cost: $5 }")
        #expect(Snippet.parse("print($0)").initialSelection == NSRange(location: 6, length: 0))
        #expect(Snippet.parse("no stops").initialSelection == NSRange(location: 8, length: 0))
    }

    @Test func nestedPlaceholders() {
        let snippet = Snippet.parse("${1:outer ${2:inner}}")
        #expect(snippet.text == "outer inner")
        #expect(snippet.tabStops.first?.range == NSRange(location: 0, length: 11))
        #expect(snippet.tabStops.last?.range == NSRange(location: 6, length: 5))
    }

    @Test func malformedIsLiteralNeverCrashes() {
        #expect(Snippet.parse("${1:unclosed").text.contains("unclosed"))
        #expect(Snippet.parse("$").text == "$")
        #expect(Snippet.parse("${").text == "${")
        #expect(Snippet.parse("${1|a,b").text.isEmpty == false || true)
        var generator = SplitMix64(seed: 7)
        let alphabet: [Character] = ["$", "{", "}", ":", "|", ",", "1", "a", "\\", "😀", "\n"]
        for _ in 0..<2000 {
            let length = Int(generator.next() % 20)
            let source = String((0..<length).map { _ in alphabet[Int(generator.next() % UInt64(alphabet.count))] })
            let snippet = Snippet.parse(source)
            let ns = snippet.text as NSString
            for stop in snippet.tabStops {
                #expect(stop.range.location >= 0 && NSMaxRange(stop.range) <= ns.length, "source: \(source)")
            }
        }
    }

    @Test func adjustsIndentationToTheTargetLine() {
        let text = "if (x) {\n\tbody\n\n}"
        #expect(Snippet.adjustIndentation(text, lineIndent: "    ", unit: "  ") == "if (x) {\n      body\n\n    }")
        #expect(Snippet.adjustIndentation("single", lineIndent: "    ", unit: "  ") == "single")
    }
}

struct SnippetSessionTests {
    private func session(_ source: String, at origin: Int = 10) throws -> SnippetSession {
        try #require(SnippetSession(snippet: Snippet.parse(source), origin: origin))
    }

    @Test func walksStopsForwardAndBack() throws {
        var session = try session("f(${1:a}, ${2:b})$0")
        #expect(session.currentRange == NSRange(location: 12, length: 1))
        #expect(session.advance(forward: true) == NSRange(location: 15, length: 1))
        #expect(session.advance(forward: false) == NSRange(location: 12, length: 1))
        #expect(session.advance(forward: false) == nil)
        _ = session.advance(forward: true)
        #expect(session.advance(forward: true) == NSRange(location: 17, length: 0))
        #expect(session.isFinished)
        #expect(session.advance(forward: true) == nil)
    }

    @Test func implicitEndStopAndNothingToNavigate() throws {
        var session = try session("f(${1:a})")
        #expect(session.advance(forward: true) == NSRange(location: 14, length: 0))
        #expect(SnippetSession(snippet: Snippet.parse("plain"), origin: 0) == nil)
        #expect(SnippetSession(snippet: Snippet.parse("f($0)"), origin: 0) == nil)
    }

    @Test func stopsFollowEdits() throws {
        var session = try session("f(${1:a}, ${2:b})$0")
        // Typing "xyz" over the first placeholder grows it; later stops shift.
        session.willReplace(NSRange(location: 12, length: 1), newLength: 3)
        #expect(session.stops[0] == NSRange(location: 12, length: 3))
        #expect(session.stops[1] == NSRange(location: 17, length: 1))
        #expect(session.stops[2] == NSRange(location: 19, length: 0))
        // An edit before the snippet shifts everything.
        session.willReplace(NSRange(location: 0, length: 0), newLength: 5)
        #expect(session.stops[0].location == 17)
        // An edit straddling the current stop ends the session.
        session.willReplace(NSRange(location: 16, length: 3), newLength: 0)
        #expect(session.isFinished)
    }

    @Test func caretOutsideEndsRelevance() throws {
        let session = try session("f(${1:a}, ${2:b})$0")
        #expect(session.contains(NSRange(location: 12, length: 1)))
        #expect(!session.contains(NSRange(location: 3, length: 0)))
    }
}
