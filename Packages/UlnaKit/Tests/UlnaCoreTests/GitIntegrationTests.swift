import Foundation
import Testing
@testable import UlnaCore

/// Drives the real `git` against a throwaway repository: hunk staging, unstaging, discarding and merge resolution.
@Suite struct GitIntegrationTests {
    private func sh(_ dir: URL, _ args: String...) async {
        _ = await ProcessRunner.run(
            URL(fileURLWithPath: "/usr/bin/env"), arguments: ["git", "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args,
            directory: dir, environment: ProcessInfo.processInfo.environment, timeout: 20
        )
    }

    private func makeRepo() async throws -> (URL, GitClient) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        await sh(dir, "init", "-q", "-b", "main")
        guard case .ready(let client) = await GitClient.discover(folder: dir) else {
            Issue.record("git unavailable")
            throw CancellationError()
        }
        return (dir, client)
    }

    private func lines(_ n: Int, changing: [Int: String] = [:]) -> String {
        (1...n).map { changing[$0] ?? "line \($0)" }.joined(separator: "\n") + "\n"
    }

    @Test func stageUnstageAndDiscardOneHunk() async throws {
        let (dir, client) = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        try lines(40).write(to: file, atomically: true, encoding: .utf8)
        await sh(dir, "add", "."); await sh(dir, "commit", "-q", "-m", "init")
        // Two separate changes, far apart: two hunks.
        try lines(40, changing: [3: "THREE", 35: "THIRTY-FIVE"]).write(to: file, atomically: true, encoding: .utf8)

        guard case .success(let work) = await client.diff(path: "a.txt", staged: false) else { Issue.record("diff failed"); return }
        #expect(work.hunks.count == 2)

        // Stage only the first hunk.
        guard case .success = await client.applyPatch(work.patch(for: work.hunks[0]), cached: true, reverse: false) else {
            Issue.record("stage hunk failed"); return
        }
        guard case .success(let staged) = await client.diff(path: "a.txt", staged: true) else { Issue.record("staged diff failed"); return }
        #expect(staged.hunks.count == 1 && staged.hunks[0].lines.contains { $0.text == "THREE" })
        guard case .success(let rest) = await client.diff(path: "a.txt", staged: false) else { Issue.record("diff failed"); return }
        #expect(rest.hunks.count == 1 && rest.hunks[0].lines.contains { $0.text == "THIRTY-FIVE" })

        // Unstage it again.
        guard case .success = await client.applyPatch(staged.patch(for: staged.hunks[0]), cached: true, reverse: true) else {
            Issue.record("unstage hunk failed"); return
        }
        guard case .success(let none) = await client.diff(path: "a.txt", staged: true) else { Issue.record("diff failed"); return }
        #expect(none.isEmpty)

        // Discard the second hunk from the work tree; the first change stays.
        guard case .success(let again) = await client.diff(path: "a.txt", staged: false) else { Issue.record("diff failed"); return }
        let second = try #require(again.hunks.last)
        guard case .success = await client.applyPatch(again.patch(for: second), cached: false, reverse: true) else {
            Issue.record("discard hunk failed"); return
        }
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("THREE") && !text.contains("THIRTY-FIVE") && text.contains("line 35"))
    }

    @Test func committedTextForGutter() async throws {
        let (dir, client) = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        try "one\ntwo\n".write(to: dir.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        await sh(dir, "add", "."); await sh(dir, "commit", "-q", "-m", "init")
        #expect(await client.headContent(path: "f.txt") == "one\ntwo\n")
        #expect(await client.headContent(path: "missing.txt") == nil)
    }

    @Test func mergeConflictResolution() async throws {
        let (dir, client) = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("c.txt")
        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        await sh(dir, "add", "."); await sh(dir, "commit", "-q", "-m", "base")
        await sh(dir, "switch", "-q", "-c", "other")
        try "theirs\n".write(to: file, atomically: true, encoding: .utf8)
        await sh(dir, "commit", "-q", "-am", "other")
        await sh(dir, "switch", "-q", "main")
        try "ours\n".write(to: file, atomically: true, encoding: .utf8)
        await sh(dir, "commit", "-q", "-am", "main")
        await sh(dir, "merge", "other")

        #expect(await client.isMerging())
        guard case .success(let status) = await client.status() else { Issue.record("status failed"); return }
        #expect(status.conflicts.map(\.path) == ["c.txt"])
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(ConflictParser.blocks(in: text).count == 1)

        guard case .success = await client.resolve(path: "c.txt", takingOurs: false) else { Issue.record("resolve failed"); return }
        #expect(try String(contentsOf: file, encoding: .utf8) == "theirs\n")
        guard case .success(let after) = await client.status() else { Issue.record("status failed"); return }
        #expect(after.conflicts.isEmpty)

        guard case .success = await client.abortMerge() else { Issue.record("abort failed"); return }
        #expect(await client.isMerging() == false)
    }
}
