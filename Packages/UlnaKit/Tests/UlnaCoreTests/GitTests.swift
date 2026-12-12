import Foundation
import Testing
@testable import UlnaCore

@Suite struct GitParserTests {
    @Test func statusParsesBranchAndChanges() {
        let output = [
            "# branch.oid abc123", "# branch.head main", "# branch.upstream origin/main", "# branch.ab +2 -1",
            "1 .M N... 100644 100644 100644 aaa bbb src/a b.swift",
            "1 A. N... 000000 100644 100644 000 bbb new.swift",
            "1 MM N... 100644 100644 100644 aaa bbb both.swift",
            "2 R. N... 100644 100644 100644 aaa bbb R100 renamed.swift", "old.swift",
            "u UU N... 100644 100644 100644 100644 a b c conflict.swift",
            "? untracked.txt",
        ].joined(separator: "\0") + "\0"
        let status = GitParsers.parseStatus(output)
        #expect(status.branch == "main")
        #expect(status.upstream == "origin/main")
        #expect(status.ahead == 2 && status.behind == 1)
        #expect(status.changes.count == 6)
        #expect(status.changes[0].path == "src/a b.swift")
        #expect(status.changes[0].worktree == .modified && status.changes[0].index == nil)
        #expect(status.changes[3].originalPath == "old.swift" && status.changes[3].index == .renamed)
        #expect(status.conflicts.map(\.path) == ["conflict.swift"])
        #expect(status.staged.map(\.path) == ["new.swift", "both.swift", "renamed.swift"])
        #expect(status.unstaged.map(\.path) == ["src/a b.swift", "both.swift", "untracked.txt"])
    }

    @Test func detachedAndInitial() {
        let status = GitParsers.parseStatus("# branch.oid (initial)\0# branch.head (detached)\0")
        #expect(status.isDetached && status.commit == nil)
    }

    @Test func logAndBranchesAndStashes() {
        let log = "h1\u{1f}h\u{1f}Ann\u{1f}1700000000\u{1f}HEAD -> main, origin/main\u{1f}Fix: a | b\u{1e}\nh2\u{1f}h2\u{1f}Bob\u{1f}1600000000\u{1f}\u{1f}Init\u{1e}"
        let commits = GitParsers.parseLog(log)
        #expect(commits.count == 2)
        #expect(commits[0].refs == ["HEAD -> main", "origin/main"] && commits[0].subject == "Fix: a | b")
        #expect(commits[1].refs.isEmpty && commits[1].hash == "h2")
        let branches = GitParsers.parseBranches("*\u{1f}main\u{1f}origin/main\n \u{1f}dev\u{1f}\n")
        #expect(branches.map(\.name) == ["main", "dev"] && branches[0].isCurrent && branches[1].upstream == nil)
        let stashes = GitParsers.parseStashes("stash@{0}: On main: wip\n")
        #expect(stashes.first?.ref == "stash@{0}" && stashes.first?.message == "On main: wip")
    }

    @Test func gitHubRemotes() {
        #expect(GitHubRepo.parse(remoteURL: "https://github.com/foo/bar.git") == GitHubRepo(owner: "foo", name: "bar"))
        #expect(GitHubRepo.parse(remoteURL: "git@github.com:foo/bar.git") == GitHubRepo(owner: "foo", name: "bar"))
        #expect(GitHubRepo.parse(remoteURL: "ssh://git@github.com/foo/bar") == GitHubRepo(owner: "foo", name: "bar"))
        #expect(GitHubRepo.parse(remoteURL: "https://gitlab.com/foo/bar.git") == nil)
        #expect(GitHubRepo.parse(remoteURL: "") == nil)
    }
}

@Suite struct GitClientIntegrationTests {
    private func makeRepo() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-git-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func fullWorkflow() async throws {
        let dir = try makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        guard case .notARepository = await GitClient.discover(folder: dir) else {
            Issue.record("expected not a repository"); return
        }
        guard case .success = await GitClient.initialize(folder: dir) else { Issue.record("init failed"); return }
        guard case .ready(let client) = await GitClient.discover(folder: dir) else { Issue.record("not ready"); return }
        // Identity for CI machines without a global git config.
        let configured = await ProcessRunner.run(
            URL(fileURLWithPath: "/usr/bin/env"), arguments: ["git", "config", "user.email", "t@example.com"],
            directory: dir, environment: nil, timeout: 10
        )
        _ = configured
        _ = await ProcessRunner.run(
            URL(fileURLWithPath: "/usr/bin/env"), arguments: ["git", "config", "user.name", "Test"],
            directory: dir, environment: nil, timeout: 10
        )
        try "hello".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        var status = try await client.status().get()
        #expect(status.changes.map(\.path) == ["a.txt"] && status.changes[0].isUntracked)
        #expect(await client.log().isEmpty)

        try await client.stage(["a.txt"]).get()
        status = try await client.status().get()
        #expect(status.staged.map(\.path) == ["a.txt"])
        try await client.unstage(["a.txt"]).get()   // no HEAD yet: exercises the fallback
        status = try await client.status().get()
        #expect(status.staged.isEmpty)

        try await client.stageAll().get()
        try await client.commit(message: "first").get()
        #expect(await client.log().first?.subject == "first")
        #expect(try await client.status().get().changes.isEmpty)

        try "changed".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        #expect(try await client.status().get().unstaged.first?.worktree == .modified)
        try await client.discard(["a.txt"]).get()
        #expect(try await client.status().get().changes.isEmpty)

        try await client.createBranch("feature").get()
        #expect(await client.branches().contains { $0.name == "feature" && $0.isCurrent })
        let failure = await client.switchBranch("does-not-exist")
        if case .success = failure { Issue.record("switching to a missing branch should fail") }
    }
}
