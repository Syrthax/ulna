import Foundation
import Testing
import UlnaCore
import UlnaLSP
@testable import UlnaHost

@Suite struct DecorationStyleTests {
    @Test func parsesCSSColours() {
        #expect(RGBA(css: "#f00") == RGBA(red: 1, green: 0, blue: 0))
        #expect(RGBA(css: "#FF000080")?.alpha.rounded(toPlaces: 2) == 0.5)
        #expect(RGBA(css: "rgba(255, 0, 0, 0.25)") == RGBA(red: 1, green: 0, blue: 0, alpha: 0.25))
        #expect(RGBA(css: "rgb(0 128 255 / 50%)")?.alpha == 0.5)
        #expect(RGBA(css: "Red") == RGBA(red: 1, green: 0, blue: 0))
        #expect(RGBA(css: "#12") == nil)
        #expect(RGBA(css: "editorError.foreground") == nil)
        #expect(RGBA(css: nil) == nil)
    }

    @Test func parsesLengthsAndMargins() {
        #expect(CSSLength("3ch") == .characters(3))
        #expect(CSSLength("20px") == .points(20))
        #expect(CSSLength.leftMargin("0 0 0 3ch") == .characters(3))
        #expect(CSSLength.leftMargin("0 2ch") == .characters(2))
        #expect(CSSLength.leftMargin("1em") == .ems(1))
        #expect(CSSLength.characters(2).points(characterWidth: 7, fontSize: 13) == 14)
    }

    @Test func parsesBordersAndTextDecorations() {
        let style = DecorationStyle(json: [
            "border": "1px dashed #ff0000", "borderRadius": "3px", "textDecoration": "underline wavy green",
            "fontWeight": "700", "isWholeLine": true,
        ])
        #expect(style.borderWidth == 1)
        #expect(style.borderStyle == .dashed)
        #expect(style.borderColor == RGBA(red: 1, green: 0, blue: 0))
        #expect(style.borderRadius == 3)
        #expect(style.underline == .wavy)
        #expect(style.underlineColor == RGBA(red: 0, green: 0.5, blue: 0))
        #expect(style.bold)
        #expect(style.isWholeLine)

        // The `none; opacity: 0.5` trick dims text; `line-through` strikes it.
        let dim = DecorationStyle(json: ["textDecoration": "line-through; opacity: 0.5"])
        #expect(dim.strikethrough)
        #expect(dim.opacity == 0.5)
        #expect(dim.underline == nil)
        #expect(DecorationStyle(json: ["borderColor": "red", "borderStyle": "solid"]).borderWidth == 1)
        #expect(!DecorationStyle(json: [:]).drawsSomething)
    }

    /// Error Lens: the type says how the message looks, each instance says what it is.
    @Test func instanceRenderOptionsOverrideTheType() {
        let style = DecorationStyle(json: ["after": ["color": "#ff0000", "fontStyle": "italic", "margin": "0 0 0 3ch"]])
        let item = DecorationItem(json: [
            "range": ["start": ["line": 2, "character": 0], "end": ["line": 2, "character": 4]],
            "after": ["contentText": "Missing semicolon", "color": "#00ff00"], "hover": "why",
        ])
        let decoration = ExtensionDecoration(style: style, item: item ?? DecorationItem(range: TextSpan(start: .init(line: 0, character: 0), end: .init(line: 0, character: 0))))
        #expect(decoration.after?.contentText == "Missing semicolon")
        #expect(decoration.after?.color == RGBA(red: 0, green: 1, blue: 0))
        #expect(decoration.after?.italic == true)
        #expect(decoration.after?.margin == .characters(3))
        #expect(decoration.range.start.line == 2)
        #expect(decoration.hover == "why")
    }

    @Test func parsesActionsAndLenses() {
        #expect(HostCodeAction(json: ["id": 3, "title": "Fix", "kind": "quickfix", "isPreferred": true])?.isPreferred == true)
        #expect(HostCodeAction(json: ["id": 3, "title": ""]) == nil)
        #expect(HostCodeLens(json: ["id": 1, "line": 4, "title": "Run test"]) == HostCodeLens(id: 1, line: 4, title: "Run test"))
        #expect(HostCodeLens(json: ["id": 1, "line": -1, "title": "x"]) == nil)
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (self * scale).rounded() / scale
    }
}

@Suite struct DecorationShiftTests {
    private func item(_ line: Int) -> DecorationItem {
        DecorationItem(range: TextSpan(start: TextPosition(line: line, character: 2), end: TextPosition(line: line, character: 6)))
    }

    @Test func linesBelowAnEditMove() {
        #expect(item(5).shifted(editLine: 2, removedLines: 0, addedLines: 1, atLineStart: false)?.range.start.line == 6)
        #expect(item(5).shifted(editLine: 2, removedLines: 2, addedLines: 0, atLineStart: false)?.range.start.line == 3)
        #expect(item(1).shifted(editLine: 2, removedLines: 0, addedLines: 3, atLineStart: false)?.range.start.line == 1)
    }

    @Test func theEditedLineMovesOnlyWhenLinesGoInAboveIt() {
        #expect(item(2).shifted(editLine: 2, removedLines: 0, addedLines: 1, atLineStart: true)?.range.start.line == 3)
        #expect(item(2).shifted(editLine: 2, removedLines: 0, addedLines: 1, atLineStart: false)?.range.start.line == 2)
    }

    @Test func removedLinesTakeTheirDecorationsWithThem() {
        #expect(item(3).shifted(editLine: 2, removedLines: 2, addedLines: 0, atLineStart: false) == nil)
        #expect(item(4).shifted(editLine: 2, removedLines: 2, addedLines: 0, atLineStart: false) == nil)
        #expect(item(4).shifted(editLine: 2, removedLines: 1, addedLines: 1, atLineStart: false) == item(4))
    }
}
