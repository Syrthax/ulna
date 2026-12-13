import Foundation
import Testing
@testable import UlnaCore

struct FuzzyMatcherTests {
    @Test func basicMatches() {
        #expect(FuzzyMatcher.score(pattern: "gtU", in: "getUser") != nil)
        #expect(FuzzyMatcher.score(pattern: "fb", in: "foo_bar") != nil)
        #expect(FuzzyMatcher.score(pattern: "xyz", in: "getUser") == nil)
        #expect(FuzzyMatcher.score(pattern: "", in: "anything") == 0)
    }

    @Test func prefixBeatsScattered() throws {
        let prefix = try #require(FuzzyMatcher.score(pattern: "con", in: "console"))
        let scattered = try #require(FuzzyMatcher.score(pattern: "con", in: "accountName"))
        #expect(prefix > scattered)
    }

    @Test func pathScoringPrefersFileName() throws {
        let byName = try #require(FuzzyMatcher.scorePath(pattern: "app", relativePath: "src/App.swift"))
        let byDir = try #require(FuzzyMatcher.scorePath(pattern: "app", relativePath: "app/models/User.swift"))
        #expect(byName > byDir)
    }

    @Test func nonASCIIAndLongInputsDoNotCrash() {
        _ = FuzzyMatcher.score(pattern: "é", in: "café")
        _ = FuzzyMatcher.score(pattern: String(repeating: "a", count: 500), in: String(repeating: "a", count: 500))
        _ = FuzzyMatcher.scorePath(pattern: "zz", relativePath: String(repeating: "dir/", count: 200) + "zz.swift")
        #expect(FuzzyMatcher.matchedIndices(pattern: "gu", in: "getUser") == [0, 3])
        // Highlights follow the scored match (the hump `B`), not the first `b` in the word.
        #expect(FuzzyMatcher.matchedIndices(pattern: "fb", in: "fabBar") == [0, 3])
        #expect(FuzzyMatcher.matchedIndices(pattern: "é", in: "café") == [3])
    }
}

struct LanguageAndFileTests {
    @Test func detectsLanguages() {
        #expect(LanguageID.detect(for: URL(fileURLWithPath: "/a/b.ts")).rawValue == "typescript")
        #expect(LanguageID.detect(for: URL(fileURLWithPath: "/a/Makefile")).rawValue == "makefile")
        #expect(LanguageID.detect(for: URL(fileURLWithPath: "/a/noext")) == .plaintext)
    }

    @Test func lineEndingDetection() {
        #expect(LineEnding.detect(in: "a\r\nb\r\n") == .crlf)
        #expect(LineEnding.detect(in: "a\nb") == .lf)
        #expect(LineEnding.detect(in: "") == .lf)
    }

    @Test func readWriteRoundTripAndBinaryRefusal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("a.txt")
        try TextFile.write("héllo\n", to: file, encoding: .utf8)
        #expect(try TextFile.read(file).text == "héllo\n")

        let binary = dir.appendingPathComponent("b.bin")
        try Data([0x41, 0x00, 0x42]).write(to: binary)
        #expect(throws: TextFileError.self) { try TextFile.read(binary) }

        #expect(throws: TextFileError.self) { try TextFile.read(dir.appendingPathComponent("missing")) }
    }

    @Test func scannerSkipsExcludedFolders() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("node_modules/x"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try Data().write(to: dir.appendingPathComponent("node_modules/x/i.js"))
        try Data().write(to: dir.appendingPathComponent("src/a.swift"))
        let files = FileScanner.allFiles(under: dir).map(\.lastPathComponent)
        #expect(files == ["a.swift"])
        let children = FileScanner.children(of: dir).map(\.name)
        #expect(children == ["node_modules", "src"])
    }
}

@Suite("Watcher noise filter")
struct WatcherFilterTests {
    @Test func ignoresDependenciesAndBuildOutputBelowTheRoot() {
        let root = "/Users/me/projects/app"
        #expect(FileScanner.isIgnoredForWatching("\(root)/node_modules/react/index.js", root: root))
        #expect(FileScanner.isIgnoredForWatching("\(root)/.git/index", root: root))
        #expect(FileScanner.isIgnoredForWatching("\(root)/packages/web/dist/main.js", root: root))
        #expect(!FileScanner.isIgnoredForWatching("\(root)/src/main.swift", root: root))
    }

    @Test func aProjectInsideABuildFolderStillWorks() {
        let root = "/Users/me/build/app"
        #expect(!FileScanner.isIgnoredForWatching("\(root)/src/main.swift", root: root))
        #expect(FileScanner.isIgnoredForWatching("\(root)/build/out.o", root: root))
    }
}
