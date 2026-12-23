import Foundation
import Testing
@testable import UlnaCore
@testable import UlnaLSP

struct SymbolPathTests {
    private let url = URL(fileURLWithPath: "/p/a.swift")

    private func span(_ l1: Int, _ c1: Int, _ l2: Int, _ c2: Int) -> JSONValue {
        ["start": ["line": .int(l1), "character": .int(c1)], "end": ["line": .int(l2), "character": .int(c2)]]
    }

    private var hierarchical: [SymbolItem] {
        let json: JSONValue = [
            ["name": "Shape", "kind": 5, "range": span(0, 0, 20, 1), "selectionRange": span(0, 6, 0, 11), "children": [
                ["name": "area", "kind": 6, "range": span(2, 4, 6, 5), "selectionRange": span(2, 9, 2, 13), "children": [
                    ["name": "total", "kind": 13, "range": span(3, 8, 3, 20), "selectionRange": span(3, 12, 3, 17)],
                ]],
                ["name": "draw", "kind": 6, "range": span(8, 4, 12, 5), "selectionRange": span(8, 9, 8, 13)],
            ]],
            ["name": "main", "kind": 12, "range": span(22, 0, 30, 1), "selectionRange": span(22, 5, 22, 9)],
        ]
        return SymbolParser.documentSymbols(from: json, in: url)
    }

    @Test func caretInsideMethodGivesClassThenMethod() {
        let path = SymbolParser.path(in: hierarchical, at: TextPosition(line: 4, character: 2))
        #expect(path.map(\.name) == ["Shape", "area"])
    }

    @Test func caretOnNestedVariable() {
        #expect(SymbolParser.path(in: hierarchical, at: TextPosition(line: 3, character: 14)).map(\.name) == ["Shape", "area", "total"])
    }

    @Test func caretBetweenSymbols() {
        #expect(SymbolParser.path(in: hierarchical, at: TextPosition(line: 21, character: 0)).isEmpty)
        #expect(SymbolParser.path(in: hierarchical, at: TextPosition(line: 25, character: 0)).map(\.name) == ["main"])
    }

    @Test func stickyRowsAreOpenSymbolsAboveTheTop() {
        #expect(SymbolParser.sticky(in: hierarchical, topLine: 4).map(\.name) == ["Shape", "area"])
        // A symbol starting on the top line itself isn't sticky yet.
        #expect(SymbolParser.sticky(in: hierarchical, topLine: 2).map(\.name) == ["Shape"])
        #expect(SymbolParser.sticky(in: hierarchical, topLine: 0).isEmpty)
        // Single-line symbols (the variable) never stick.
        #expect(SymbolParser.sticky(in: hierarchical, topLine: 4, limit: 1).map(\.name) == ["area"])
    }

    @Test func flatSymbolInformationNestsByRange() {
        let json: JSONValue = [
            ["name": "Box", "kind": 5, "location": ["uri": "file:///p/a.swift", "range": span(0, 0, 10, 1)]],
            ["name": "open", "kind": 6, "location": ["uri": "file:///p/a.swift", "range": span(2, 0, 4, 1)], "containerName": "Box"],
        ]
        let symbols = SymbolParser.documentSymbols(from: json, in: url)
        #expect(SymbolParser.path(in: symbols, at: TextPosition(line: 3, character: 0)).map(\.name) == ["Box", "open"])
    }
}
