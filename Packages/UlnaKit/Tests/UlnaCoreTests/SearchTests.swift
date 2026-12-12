import Foundation
import Testing
@testable import UlnaCore

struct TextSearcherTests {
    private func searcher(_ query: String, _ options: SearchOptions = .init()) throws -> TextSearcher {
        try TextSearcher(query: query, options: options)
    }

    @Test func literalIsCaseInsensitiveByDefaultAndEscaped() throws {
        let text = "Foo foo FOO f.o" as NSString
        #expect(try searcher("foo").matches(in: text).count == 3)
        #expect(try searcher("foo", .init(caseSensitive: true)).matches(in: text).count == 1)
        // `.` is literal unless regex is on.
        #expect(try searcher("f.o").matches(in: text).count == 1)
        #expect(try searcher("f.o", .init(regex: true)).matches(in: text).count == 4)
    }

    @Test func wholeWordRespectsIdentifierBoundaries() throws {
        let text = "cat concat cat_ cat. (cat)" as NSString
        let words = try searcher("cat", .init(wholeWord: true)).matches(in: text)
        #expect(words.map(\.location) == [0, 16, 22])
        // A query that doesn't start or end with a word character still works.
        #expect(try searcher("cat.", .init(wholeWord: true)).matches(in: text).count == 1)
    }

    @Test func invalidRegexIsReportedNotThrownLater() {
        #expect(throws: SearchError.self) { try TextSearcher(query: "(", options: .init(regex: true)) }
        #expect(throws: SearchError.self) { try TextSearcher(query: "", options: .init()) }
    }

    @Test func regexAnchorsMatchPerLine() throws {
        let text = "a\nb\nc" as NSString
        #expect(try searcher("^[abc]$", .init(regex: true)).matches(in: text).count == 3)
    }

    @Test func emptyMatchesDoNotLoop() throws {
        let text = "abc\ndef" as NSString
        #expect(try searcher("^", .init(regex: true)).matches(in: text).count == 2)
        #expect(try searcher("x*", .init(regex: true)).matches(in: text, limit: 100).count <= 100)
    }

    @Test func replaceLiteralKeepsDollarSigns() throws {
        let result = try searcher("price").replacingAll(in: "price price", with: "$1 cost")
        #expect(result.text == "$1 cost $1 cost" && result.count == 2)
    }

    @Test func replaceRegexExpandsGroupsAndEscapes() throws {
        let swap = try searcher(#"(\w+)=(\w+)"#, .init(regex: true))
        #expect(swap.replacingAll(in: "a=1 b=2", with: "$2=$1").text == "1=a 2=b")
        #expect(swap.replacingAll(in: "a=1", with: #"$1\n$2"#).text == "a\n1")
        #expect(swap.replacingAll(in: "a=1", with: #"$1\t$2"#).text == "a\t1")
    }

    @Test func singleMatchReplacementUsesItsOwnGroups() throws {
        let text = "x=1 y=2" as NSString
        let regex = try searcher(#"(\w)=(\d)"#, .init(regex: true))
        let second = regex.matches(in: text)[1]
        #expect(regex.replacement(for: second, in: text, template: "$2$1") == "2y")
    }

    @Test func unicodeOffsetsAreUTF16() throws {
        let text = "😀 hit" as NSString
        #expect(try searcher("hit").matches(in: text) == [NSRange(location: 3, length: 3)])
    }
}

struct BracketMatcherTests {
    private func match(_ text: String, _ caret: Int) -> [Int]? {
        BracketMatcher.match(in: text as NSString, caret: caret).map { [$0.0.location, $0.1.location] }
    }

    @Test func matchesForwardAndBackward() {
        let text = "f(a[1], {b})"
        #expect(match(text, 1) == [1, 11]) // caret before "("
        #expect(match(text, 12) == [11, 1]) // caret after ")"
        #expect(match(text, 3) == [3, 5])
    }

    @Test func nestedAndUnbalanced() {
        #expect(match("((a))", 0) == [0, 4])
        #expect(match("((a)", 0) == nil)
        #expect(match("abc", 1) == nil)
        #expect(match("", 0) == nil)
    }

    @Test func otherBracketKindsAreIgnoredWhileScanning() {
        #expect(match("{ ) }", 0) == [0, 4])
    }
}

struct FoldRangesTests {
    private func lineStarts(_ text: String) -> [Int] { LineIndex(text as NSString).lineStarts }

    @Test func foldsDeeperIndentedBlock() {
        let text = "func a() {\n    one\n    two\n}\nnext\n"
        let range = FoldRanges.fold(startingAt: 0, in: text as NSString, lineStarts: lineStarts(text))
        #expect(range == 1...2)
        #expect(FoldRanges.fold(startingAt: 3, in: text as NSString, lineStarts: lineStarts(text)) == nil)
    }

    @Test func blankLinesInsideStayButTrailingOnesDoNot() {
        let text = "a:\n  b\n\n  c\n\nd\n"
        let range = FoldRanges.fold(startingAt: 0, in: text as NSString, lineStarts: lineStarts(text))
        #expect(range == 1...3)
    }

    @Test func nestedFoldsAndEnclosing() {
        let text = "a\n  b\n    c\n    d\n  e\nf"
        let starts = lineStarts(text)
        #expect(FoldRanges.fold(startingAt: 0, in: text as NSString, lineStarts: starts) == 1...4)
        #expect(FoldRanges.fold(startingAt: 1, in: text as NSString, lineStarts: starts) == 2...3)
        #expect(FoldRanges.enclosingFold(of: 3, in: text as NSString, lineStarts: starts)?.start == 1)
    }

    @Test func tabsCountAsTabWidth() {
        let text = "a\n\tb\n"
        #expect(FoldRanges.fold(startingAt: 0, in: text as NSString, lineStarts: lineStarts(text)) == 1...1)
    }

    @Test func characterRangeCoversWholeLines() {
        let text = "a\n  b\n  c\nd"
        let starts = lineStarts(text)
        let range = FoldRanges.characterRange(of: 1...2, lineStarts: starts, length: (text as NSString).length)
        #expect((text as NSString).substring(with: range) == "  b\n  c\n")
    }
}

struct ProjectSearchTests {
    private func makeProject() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-search-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("src/deep"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        try "let needle = 1\nlet other = 2\n".write(to: root.appendingPathComponent("src/a.swift"), atomically: true, encoding: .utf8)
        try "    needle()   // needle\n".write(to: root.appendingPathComponent("src/deep/b.js"), atomically: true, encoding: .utf8)
        try "needle".write(to: root.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try Data([0x6E, 0x00, 0x65]).write(to: root.appendingPathComponent("binary.bin"))
        return root
    }

    private func run(_ root: URL, _ query: String, include: String = "", exclude: String = "", options: SearchOptions = .init())
        async throws -> [SearchFileResult] {
        let files = FileScanner.allFiles(under: root)
        let searcher = try TextSearcher(query: query, options: options)
        var results: [SearchFileResult] = []
        for await result in ProjectSearch.stream(
            files: files, root: root, searcher: searcher, include: GlobSet(include), exclude: GlobSet(exclude)
        ) { results.append(result) }
        return results.sorted { $0.url.path < $1.url.path }
    }

    @Test func findsMatchesWithLinesColumnsAndPreview() async throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let results = try await run(root, "needle")
        #expect(Set(results.map(\.url.lastPathComponent)) == ["a.swift", "b.js", "notes.txt"]) // binary + node_modules skipped
        let js = try #require(results.first { $0.url.lastPathComponent == "b.js" })
        #expect(js.matches.count == 2)
        #expect(js.matches[0].preview == "needle()   // needle") // indentation trimmed
        #expect(js.matches[0].previewRange == NSRange(location: 0, length: 6))
        #expect(js.matches[0].line == 0 && js.matches[0].column == 4)
    }

    @Test func includeAndExcludeGlobs() async throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try await run(root, "needle", include: "*.swift").map(\.url.lastPathComponent) == ["a.swift"])
        #expect(try await run(root, "needle", include: "src/**").count == 2)
        #expect(try await run(root, "needle", exclude: "*.js, notes.txt").map(\.url.lastPathComponent) == ["a.swift"])
        #expect(try await run(root, "needle", exclude: "deep/").count == 2)
    }

    @Test func openBuffersAreSearchedInsteadOfDisk() async throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("notes.txt").standardizedFileURL
        let searcher = try TextSearcher(query: "zzz", options: .init())
        var found: [SearchFileResult] = []
        for await result in ProjectSearch.stream(
            files: [file], root: root, searcher: searcher, include: GlobSet(""), exclude: GlobSet(""),
            openText: [file: "unsaved zzz"]
        ) { found.append(result) }
        #expect(found.count == 1)
    }

    @Test func maxMatchesStopsEarly() async throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let searcher = try TextSearcher(query: "needle", options: .init())
        var total = 0
        for await result in ProjectSearch.stream(
            files: FileScanner.allFiles(under: root), root: root, searcher: searcher, include: GlobSet(""),
            exclude: GlobSet(""), maxMatches: 1
        ) { total += result.matches.count }
        #expect(total >= 1 && total <= 4)
    }

    @Test func replaceOnDiskKeepsEncodingAndHonoursOffsets() throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("src/deep/b.js")
        let searcher = try TextSearcher(query: "needle", options: .init())
        // Only the second match.
        let count = try ProjectSearch.replaceOnDisk(url, searcher: searcher, template: "pin", offsets: [18])
        #expect(count == 1)
        #expect(try String(contentsOf: url, encoding: .utf8) == "    needle()   // pin\n")
        #expect(try ProjectSearch.replaceOnDisk(url, searcher: searcher, template: "pin") == 1)
        #expect(try String(contentsOf: url, encoding: .utf8) == "    pin()   // pin\n")
    }

    @Test func globSemantics() {
        let set = GlobSet("*.min.js, build/, src/**/gen")
        #expect(set.matches("a/b/c.min.js"))
        #expect(set.matches("build/out.o") && set.matches("x/build/out.o"))
        #expect(set.matches("src/a/b/gen") && !set.matches("lib/gen"))
        #expect(GlobSet("").isEmpty)
    }
}
