import Foundation
import Testing
@testable import UlnaCore
@testable import UlnaLSP

struct InlayHintTests {
    @Test func parsesStringAndPartLabels() {
        let json: JSONValue = [
            ["position": ["line": 1, "character": 4], "label": "width:", "kind": 2, "paddingRight": true],
            ["position": ["line": 2, "character": 9], "label": [["value": ": "], ["value": "Vec<i32>"]], "kind": 1],
            ["position": ["line": 3, "character": 0], "label": ""],
            ["label": "no position"],
        ]
        let hints = InlayHint.parse(json)
        #expect(hints.count == 2)
        #expect(hints[0].label == "width:" && hints[0].kind == .parameter && hints[0].paddingRight)
        #expect(hints[1].label == ": Vec<i32>" && hints[1].kind == .type)
    }
}
