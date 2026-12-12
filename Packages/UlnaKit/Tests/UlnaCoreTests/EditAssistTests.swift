import Foundation
import Testing
@testable import UlnaCore

/// Applies an assist edit (or plain insertion) and renders the caret as `|`.
private func type(_ typed: String, into source: String, language: String = "c") -> String {
    let caret = (source as NSString).range(of: "|")
    let text = (source as NSString).replacingCharacters(in: caret, with: "") as NSString
    let assist = EditAssist(language: LanguageID(language))
    let edit = assist.typing(typed, in: text, selection: NSRange(location: caret.location, length: 0))
        ?? AssistEdit(range: NSRange(location: caret.location, length: 0), text: typed,
                      selection: NSRange(location: caret.location + 1, length: 0))
    let result = text.replacingCharacters(in: edit.range, with: edit.text) as NSString
    return result.replacingCharacters(in: NSRange(location: edit.selection.location, length: 0), with: "|")
}

struct EditAssistTests {
    @Test func autoClosesBracketsAndQuotes() {
        #expect(type("(", into: "f|") == "f(|)")
        #expect(type("{", into: "int main(void)|") == "int main(void){|}")
        #expect(type("\"", into: "printf(|)") == "printf(\"|\")")
        #expect(type("[", into: "a| b") == "a[|] b")
    }

    @Test func doesNotAutoCloseBeforeWordsOrAfterWordsForQuotes() {
        #expect(type("(", into: "|foo") == "(|foo")
        #expect(type("'", into: "don|") == "don'|")
        #expect(type("\"", into: "plain|", language: "plaintext") == "plain\"|")
    }

    @Test func typesOverClosers() {
        #expect(type(")", into: "f(|)") == "f()|")
        #expect(type("\"", into: "\"abc|\"") == "\"abc\"|")
        #expect(type("}", into: "{|}") == "{}|")
    }

    @Test func outdentsCloserOnBlankLine() {
        #expect(type("}", into: "int main(void){\n    return 0;\n    |") == "int main(void){\n    return 0;\n}|")
        #expect(type("}", into: "  x|") == "  x}|")
    }

    @Test func wrapsSelection() {
        let assist = EditAssist(language: LanguageID("c"))
        let edit = assist.typing("(", in: "abc" as NSString, selection: NSRange(location: 0, length: 3))
        #expect(edit?.text == "(abc)")
        #expect(edit?.selection == NSRange(location: 1, length: 3))
    }

    @Test func backspaceDeletesEmptyPair() {
        let assist = EditAssist(language: LanguageID("c"))
        #expect(assist.deleteBackward(in: "f()" as NSString, selection: NSRange(location: 2, length: 0))?.range
            == NSRange(location: 1, length: 2))
        #expect(assist.deleteBackward(in: "f(x)" as NSString, selection: NSRange(location: 3, length: 0)) == nil)
    }

    @Test func returnBetweenBracesSplitsAndIndents() {
        let assist = EditAssist(language: LanguageID("c"))
        let text = "    if (x) {}" as NSString
        let edit = assist.newline(in: text, selection: NSRange(location: 12, length: 0))
        #expect(edit.text == "\n        \n    ")
        #expect(edit.selection.location == 12 + 9)
        #expect(assist.newline(in: "  foo" as NSString, selection: NSRange(location: 5, length: 0)).text == "\n  ")
    }

    @Test func neverCrashesOnHostileInput() {
        let assist = EditAssist(language: LanguageID("c"))
        for text in ["", "(", "\"", "😀", "\r\n"] as [NSString] {
            for location in [-5, 0, 1, 2, 99] {
                let selection = NSRange(location: location, length: location > 50 ? 9 : 0)
                _ = assist.typing("(", in: text, selection: selection)
                _ = assist.typing("}", in: text, selection: selection)
                _ = assist.deleteBackward(in: text, selection: selection)
                _ = assist.newline(in: text, selection: selection)
                _ = LexicalContext.isInStringOrComment(text, at: location, language: LanguageID("c"))
            }
        }
    }

    @Test func lexicalContext() {
        let c = LanguageID("c")
        #expect(LexicalContext.isInStringOrComment("printf(\"hel" as NSString, at: 11, language: c))
        #expect(LexicalContext.isInStringOrComment("x = 1; // no" as NSString, at: 12, language: c))
        #expect(!LexicalContext.isInStringOrComment("printf(\"a\", fo" as NSString, at: 14, language: c))
        #expect(!LexicalContext.isInStringOrComment("a = \"\\\"\" + b" as NSString, at: 12, language: c))
    }
}

@Suite("EditAssist without auto-close")
struct EditAssistAutoCloseOffTests {
    let assist = EditAssist(language: LanguageID("swift"), autoClosePairs: false)

    @Test func typesPlainCharacters() {
        let text = "let x = " as NSString
        let caret = NSRange(location: text.length, length: 0)
        #expect(assist.typing("(", in: text, selection: caret) == nil)
        #expect(assist.typing("\"", in: text, selection: caret) == nil)
        #expect(assist.typing("[", in: "ab" as NSString, selection: NSRange(location: 0, length: 2)) == nil)
        #expect(assist.deleteBackward(in: "()" as NSString, selection: NSRange(location: 1, length: 0)) == nil)
    }

    @Test func stillOutdentsCloser() {
        let edit = assist.typing("}", in: "if x {\n        " as NSString, selection: NSRange(location: 15, length: 0))
        #expect(edit?.text == "    }")
    }
}
