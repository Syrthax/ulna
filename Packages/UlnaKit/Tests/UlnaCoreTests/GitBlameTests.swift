import Foundation
import Testing
@testable import UlnaCore

struct GitBlameTests {
    @Test func parsesPorcelainEntry() throws {
        let text = """
        4a567b1c0ffee4a567b1c0ffee4a567b1c0ffee0 12 12 1
        author Ada Lovelace
        author-mail <ada@example.com>
        author-time 1766400000
        author-tz +0000
        summary Fix the parser
        filename main.c
        \tint x = 1;
        """
        let blame = try #require(GitBlameParser.parse(text))
        #expect(blame.author == "Ada Lovelace")
        #expect(blame.summary == "Fix the parser")
        #expect(!blame.isUncommitted)
        #expect(blame.annotation(now: Date(timeIntervalSince1970: 1766400000 + 3 * 86400)).hasPrefix("Ada Lovelace, 3 days ago"))
    }

    @Test func uncommittedLine() throws {
        let text = "0000000000000000000000000000000000000000 1 1 1\nauthor Not Committed Yet\nsummary Version of main.c from main.c\n\tx\n"
        let blame = try #require(GitBlameParser.parse(text))
        #expect(blame.isUncommitted)
        #expect(blame.annotation() == "You, uncommitted changes")
    }

    @Test func garbageGivesNil() {
        #expect(GitBlameParser.parse("fatal: no such path") == nil)
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/git")))
    func blamesARealRepository() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-blame-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func git(_ args: [String]) async { _ = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/git"), arguments: args, directory: folder, environment: nil, timeout: 30) }
        await git(["init", "-q"])
        try "one\ntwo\n".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        await git(["add", "a.txt"])
        await git(["-c", "user.name=Tester", "-c", "user.email=t@example.com", "commit", "-q", "-m", "First lines"])
        let buffer = folder.appendingPathComponent("buffer.txt")
        try "one\nchanged\n".write(to: buffer, atomically: true, encoding: .utf8)
        guard case .ready(let client) = await GitClient.discover(folder: folder) else { Issue.record("no repo"); return }
        let first = try #require(await client.blame(path: "a.txt", line: 0, contents: buffer))
        #expect(first.author == "Tester")
        #expect(first.summary == "First lines")
        let second = try #require(await client.blame(path: "a.txt", line: 1, contents: buffer))
        #expect(second.isUncommitted)
    }
}
