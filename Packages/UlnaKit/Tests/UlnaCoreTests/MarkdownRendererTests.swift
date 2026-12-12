import Testing
@testable import UlnaCore

struct MarkdownRendererTests {
    @Test func headingsAndEmphasis() {
        let html = MarkdownRenderer.html("# Title\n\nSome **bold**, *it* and `a<b`.")
        #expect(html.contains("<h1>Title</h1>"))
        #expect(html.contains("<strong>bold</strong>"))
        #expect(html.contains("<em>it</em>"))
        #expect(html.contains("<code>a&lt;b</code>"))
    }

    @Test func listsAndTasks() {
        let html = MarkdownRenderer.html("- one\n- [x] two\n  - nested\n\n1. a\n2. b")
        #expect(html.contains("<li>one</li>"))
        #expect(html.contains("checked"))
        #expect(html.contains("<ul>\n<li>nested</li>"))
        #expect(html.contains("<ol>"))
    }

    @Test func fencesTablesQuotes() {
        let html = MarkdownRenderer.html("```swift\nlet a = 1 < 2\n```\n\n| a | b |\n|---|--:|\n| 1 | 2 |\n\n> quoted")
        #expect(html.contains("language-swift"))
        #expect(html.contains("1 &lt; 2"))
        #expect(html.contains("<th style=\"text-align:right\">b</th>"))
        #expect(html.contains("<blockquote>"))
    }

    @Test func rawHTMLAndScriptLinksAreNeutralised() {
        let html = MarkdownRenderer.html("<script>alert(1)</script>\n\n[x](javascript:alert(1)) [ok](https://a.b/c_d_e)")
        #expect(!html.contains("<script>"))
        #expect(!html.contains("javascript:"))
        #expect(html.contains("href=\"https://a.b/c_d_e\""))
    }
}
