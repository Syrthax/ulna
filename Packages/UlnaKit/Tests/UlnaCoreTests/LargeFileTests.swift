import Foundation
import Testing
@testable import UlnaCore

/// Big inputs must stay fast and correct, and must never hang the editor. Time limits are generous (CI machines are slow);
/// they exist to catch accidental quadratic behaviour, not to benchmark.
@Suite struct LargeFileTests {
    /// ~13 MB, 300k lines: mostly code-like lines with a marker every 1000th line.
    private static let big: String = {
        var lines: [String] = []
        lines.reserveCapacity(300_000)
        for index in 0..<300_000 {
            lines.append(index % 1000 == 0 ? "    func marker\(index)() { return needle }" : "    let value\(index) = compute(\(index), \"text\")")
        }
        return lines.joined(separator: "\n") + "\n"
    }()

    private func elapsed(_ work: () -> Void) -> Double {
        let start = ContinuousClock.now
        work()
        let duration = ContinuousClock.now - start
        return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    @Test func lineIndexBuildsQuicklyAndAnswersQueries() {
        let text = Self.big as NSString
        var index: LineIndex?
        #expect(elapsed { index = LineIndex(text) } < 3)
        let built = try! #require(index)
        #expect(built.lineCount == 300_001)
        #expect(built.line(containing: text.length) == 300_000)
        #expect(built.line(containing: 0) == 0)
        let middle = built.offset(of: TextPosition(line: 150_000, character: 4))
        #expect(built.position(at: middle) == TextPosition(line: 150_000, character: 4))
    }

    @Test func searchFindsEveryMatch() throws {
        let searcher = try TextSearcher(query: "needle", options: SearchOptions())
        var count = 0
        #expect(elapsed { count = searcher.matches(in: Self.big as NSString, limit: 10_000).count } < 5)
        #expect(count == 300)
        let regex = try TextSearcher(query: #"marker\d+\(\)"#, options: SearchOptions(regex: true))
        #expect(regex.matches(in: Self.big as NSString, limit: 10_000).count == 300)
    }

    @Test func searchLimitStopsEarly() throws {
        let searcher = try TextSearcher(query: "value", options: SearchOptions())
        let found = searcher.matches(in: Self.big as NSString, limit: 100)
        #expect(found.count == 100)
    }

    @Test func foldRangesAreComputedOnDemandOnly() {
        let text = Self.big as NSString
        let index = LineIndex(text)
        // Asking about one line must not scan the whole file.
        #expect(elapsed { _ = FoldRanges.isFoldable(line: 150_000, in: text, lineStarts: index.lineStarts, tabWidth: 4) } < 1)
    }

    @Test func lineDiffRefusesHugeInputsInsteadOfFreezing() {
        let old = Self.big
        let new = Self.big + "extra\n"
        var regions: [LineChangeRegion] = [LineChangeRegion(kind: .added, lines: 0..<1, removedCount: 0, oldLines: [])]
        #expect(elapsed { regions = LineDiff.regions(old: old, new: new) } < 3)
        #expect(regions.isEmpty)
    }

    @Test func lineDiffHandlesLargeButAllowedFiles() {
        let lines = (0..<20_000).map { "line \($0)" }
        var edited = lines
        edited[10_000] = "changed"
        edited.remove(at: 500)
        edited.insert("new", at: 19_000)
        var regions: [LineChangeRegion] = []
        #expect(elapsed { regions = LineDiff.regions(oldLines: lines, newLines: edited) } < 5)
        #expect(regions.count == 3)
    }

    @Test func conflictParserHandlesManyBlocks() {
        var lines: [String] = []
        for index in 0..<20_000 { lines += ["<<<<<<< HEAD", "a\(index)", "=======", "b\(index)", ">>>>>>> other", "plain"] }
        var blocks: [ConflictBlock] = []
        #expect(elapsed { blocks = ConflictParser.blocks(in: lines) } < 3)
        #expect(blocks.count == 20_000)
    }

    @Test func fileTooLargeIsRefusedNotLoaded() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-huge-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        // A sparse file just over the limit: no real 50 MB written.
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(TextFile.maxSize + 1))
        try handle.close()
        do {
            _ = try TextFile.read(url)
            Issue.record("expected tooLarge")
        } catch {
            if case .tooLarge = error {} else { Issue.record("wrong error: \(error)") }
        }
    }

    @Test func largeTextFileRoundTrips() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-big-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.big.write(to: url, atomically: true, encoding: .utf8)
        let file = try TextFile.read(url)
        #expect(file.text.utf8.count == Self.big.utf8.count)
        #expect(file.lineEnding == .lf)
    }

    @Test func projectSearchSkipsBinaryAndHugeFiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-ps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ok = dir.appendingPathComponent("ok.txt")
        let binary = dir.appendingPathComponent("bin.dat")
        let huge = dir.appendingPathComponent("big.txt")
        try "needle here\n".write(to: ok, atomically: true, encoding: .utf8)
        try Data([0x6E, 0x65, 0x65, 0x64, 0x6C, 0x65, 0x00, 0x01]).write(to: binary)
        try String(repeating: "needle ", count: 1_000_000).write(to: huge, atomically: true, encoding: .utf8)  // ~7 MB > 5 MB cap
        let searcher = try TextSearcher(query: "needle", options: SearchOptions())
        var found: [String] = []
        for await result in ProjectSearch.stream(
            files: [ok, binary, huge], root: dir, searcher: searcher, include: GlobSet(""), exclude: GlobSet("")
        ) {
            found.append(result.url.lastPathComponent)
        }
        #expect(found == ["ok.txt"])
    }
}
