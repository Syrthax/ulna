import Foundation
import Testing
@testable import UlnaCore

@Suite("Syntax tokenizer")
struct SyntaxTests {
    /// (text, kind) pairs for a line, for readable expectations.
    func runs(_ line: String, _ tokens: [SyntaxToken]) -> [String] {
        let utf16 = Array(line.utf16)
        return tokens.map { "\(String(decoding: utf16[$0.start..<$0.start + $0.length], as: UTF16.self)):\($0.kind)" }
    }

    @Test func java() {
        let source = """
        public class main {
            public static void main(String[] args) {
                // Prints text
                System.out.println("Hello, World!\\n");
            }
        }
        """
        let lines = source.components(separatedBy: "\n")
        let tokens = SyntaxTokenizer(language: LanguageID("java")).tokenize(source)
        #expect(runs(lines[0], tokens[0]) == ["public:keyword", "class:keyword", "main:type"])
        #expect(runs(lines[1], tokens[1]).contains("main:function"))
        #expect(runs(lines[1], tokens[1]).contains("String:type"))
        #expect(runs(lines[2], tokens[2]) == ["// Prints text:comment"])
        let call = runs(lines[3], tokens[3])
        #expect(call.contains("System:type"))
        #expect(call.contains("out:property"))
        #expect(call.contains("println:function"))
        #expect(call.contains("\"Hello, World!:string"))
        #expect(call.contains("\\n:escape"))
    }

    @Test func cPreprocessorAndBlockComments() {
        let tokens = SyntaxTokenizer(language: LanguageID("c")).tokenize("#include <stdio.h>\n/* a\n b */ int x = 0x1F;")
        #expect(runs("#include <stdio.h>", tokens[0]) == ["#include:preprocessor", "<stdio.h>:string"])
        #expect(runs(" b */ int x = 0x1F;", tokens[2]) == [" b */:comment", "int:keyword", "0x1F:number"])
    }

    @Test func multilineStatesCarry() {
        let tokenizer = SyntaxTokenizer(language: LanguageID("python"))
        let tokens = tokenizer.tokenize("x = '''start\nmiddle\nend''' + 1")
        #expect(tokens[1] == [SyntaxToken(start: 0, length: 6, kind: .string)])
        #expect(runs("end''' + 1", tokens[2]) == ["end''':string", "1:number"])
    }

    @Test func javascriptRegexTemplateAndDollar() {
        let line = "const re = /a+b/g; const s = `x ${y}`; $(\"#hi\").textContent = a / b;"
        let result = runs(line, SyntaxTokenizer(language: LanguageID("javascript")).tokenize(line)[0])
        #expect(result.contains("/a+b/g:regex"))
        #expect(result.contains("`x ${y}`:string"))
        #expect(result.contains("$:function"))
        #expect(result.contains("textContent:property"))
        #expect(!result.contains { $0.hasSuffix(":regex") && $0.hasPrefix("/ b") })
    }

    @Test func htmlWithEmbeddedScriptAndStyle() {
        let source = """
        <div class="wrap" id=main>&amp;
        <script>
        const LBL = {new: "x"}; if (a < b) {}
        </script><style>.card { margin: 0 12px; color: #fff }</style>
        """
        let lines = source.components(separatedBy: "\n")
        let tokens = SyntaxTokenizer(language: LanguageID("html")).tokenize(source)
        #expect(runs(lines[0], tokens[0]) == [
            "<:punctuation", "div:tag", "class:attribute", "\"wrap\":string", "id:attribute", "main:string",
            ">:punctuation", "&amp;:escape",
        ])
        let script = runs(lines[2], tokens[2])
        #expect(script.contains("const:keyword"))
        #expect(script.contains("LBL:constantName"))
        #expect(script.contains("\"x\":string"))
        #expect(!script.contains("b:tag"))
        let style = runs(lines[3], tokens[3])
        #expect(style.prefix(3) == ["</:punctuation", "script:tag", "><:punctuation"])
        #expect(style.contains(".card:selector"))
        #expect(style.contains("margin:property"))
        #expect(style.contains("12px:number"))
        #expect(style.contains("#fff:number"))
        #expect(style.suffix(3) == ["</:punctuation", "style:tag", ">:punctuation"])
    }

    @Test func jsonKeysAndConfigKeys() {
        let json = "{\"name\": \"ulna\", \"ok\": true, \"n\": -1.5e3}"
        let result = runs(json, SyntaxTokenizer(language: LanguageID("json")).tokenize(json)[0])
        #expect(result == ["\"name\":property", "\"ulna\":string", "\"ok\":property", "true:constant", "\"n\":property", "1.5e3:number"])
        let yaml = "  build-dir: out # comment"
        #expect(runs(yaml, SyntaxTokenizer(language: LanguageID("yaml")).tokenize(yaml)[0]) == ["build-dir:tag", "# comment:comment"])
    }

    @Test func neverCrashesOnRandomInput() {
        let alphabet = Array("ab1 \"'`/*\\<>{}#$@.:=-\n\t<script></style>é😀".utf16)
        var generator = SystemRandomNumberGenerator()
        for language in ["c", "cpp", "javascript", "python", "html", "css", "markdown", "json", "yaml", "shellscript", "sql", "rust"] {
            let tokenizer = SyntaxTokenizer(language: LanguageID(language))
            var state = LexState.initial(for: tokenizer.grammar)
            for _ in 0..<300 {
                let line = (0..<Int.random(in: 0...60, using: &generator)).map { _ in alphabet.randomElement(using: &generator) ?? 0x20 }
                let tokens = tokenizer.tokenize(line, state: &state)
                for token in tokens {
                    #expect(token.start >= 0 && token.length > 0 && token.start + token.length <= line.count)
                }
            }
        }
    }
}
