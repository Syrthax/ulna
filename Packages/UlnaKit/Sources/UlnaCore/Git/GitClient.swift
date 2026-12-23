import Foundation

public enum GitFailure: Error, Sendable, Equatable {
    case gitNotInstalled
    case failed(String)

    public var message: String {
        switch self {
        case .gitNotInstalled: "Git is not installed. Install the Xcode Command Line Tools or Homebrew git."
        case .failed(let text): text
        }
    }
}

/// Thin wrapper over the `git` and `gh` command line tools for one repository. Never throws past its callers:
/// every call returns a `Result` so the UI can show the message.
public struct GitClient: Sendable {
    public let root: URL
    let git: URL
    let gh: URL?
    let environment: [String: String]

    /// The login-shell environment is expensive (spawns a shell), so it is resolved once per process.
    private static let sharedEnvironment = Task { await ShellEnvironment.resolve() }

    /// Finds git for a folder. `nil` root means the folder is not inside a repository (see `notARepository`).
    public enum Discovery: Sendable {
        case ready(GitClient)
        case noGit
        case notARepository(folder: URL)
    }

    public static func discover(folder: URL) async -> Discovery {
        var environment = await sharedEnvironment.value
        environment["LC_ALL"] = "C"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["NO_COLOR"] = "1"
        let path = environment["PATH"] ?? ""
        guard let git = ShellEnvironment.which("git", path: path) else { return .noGit }
        if git.path == "/usr/bin/git" {
            // The system shim pops an "install developer tools" dialog when they are missing.
            let probe = await ProcessRunner.run(
                URL(fileURLWithPath: "/usr/bin/xcode-select"), arguments: ["-p"], directory: nil, environment: nil, timeout: 5
            )
            guard probe?.succeeded == true else { return .noGit }
        }
        let gh = ShellEnvironment.which("gh", path: path)
        let probe = await ProcessRunner.run(
            git, arguments: ["rev-parse", "--show-toplevel"], directory: folder, environment: environment, timeout: 10
        )
        guard let probe, probe.succeeded else { return .notARepository(folder: folder) }
        let top = probe.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !top.isEmpty else { return .notARepository(folder: folder) }
        return .ready(GitClient(root: URL(fileURLWithPath: top), git: git, gh: gh, environment: environment))
    }

    /// `git init` in a folder, then discover it again.
    public static func initialize(folder: URL) async -> Result<Void, GitFailure> {
        var environment = await sharedEnvironment.value
        environment["LC_ALL"] = "C"
        guard let git = ShellEnvironment.which("git", path: environment["PATH"] ?? "") else { return .failure(.gitNotInstalled) }
        let result = await ProcessRunner.run(git, arguments: ["init"], directory: folder, environment: environment, timeout: 20)
        return Self.outcome(result).map { _ in }
    }

    public var hasGitHubCLI: Bool { gh != nil }

    // MARK: - Reading

    public func status() async -> Result<GitStatus, GitFailure> {
        await run(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=normal"], timeout: 30)
            .map { GitParsers.parseStatus($0) }
    }

    public func log(limit: Int = 50) async -> [GitCommit] {
        // Fails on a repository without commits: that is simply an empty history.
        guard case .success(let text) = await run(
            ["log", "-n", String(limit), "--decorate=short", "--format=\(GitParsers.logFormat)"], timeout: 20
        ) else { return [] }
        return GitParsers.parseLog(text)
    }

    public func branches() async -> [GitBranch] {
        guard case .success(let text) = await run(
            ["for-each-ref", "--sort=-committerdate", "--format=\(GitParsers.branchFormat)", "refs/heads"], timeout: 15
        ) else { return [] }
        return GitParsers.parseBranches(text)
    }

    public func stashes() async -> [GitStash] {
        guard case .success(let text) = await run(["stash", "list"], timeout: 15) else { return [] }
        return GitParsers.parseStashes(text)
    }

    public func remoteURL() async -> String? {
        guard case .success(let text) = await run(["remote", "get-url", "origin"], timeout: 10) else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    // MARK: - Diffs and merges

    /// One file's diff: work tree against the index, or (`staged`) the index against HEAD.
    public func diff(path: String, staged: Bool) async -> Result<FileDiff, GitFailure> {
        var arguments = ["diff", "--no-color", "--no-ext-diff", "--no-renames", "-U3"]
        if staged { arguments.append("--cached") }
        arguments += ["--", path]
        return await run(arguments, timeout: 30).map { UnifiedDiffParser.parse($0) }
    }

    /// The committed text of a file (for the editor gutter); nil when it isn't in HEAD.
    public func headContent(path: String) async -> String? {
        guard case .success(let text) = await run(["show", "HEAD:\(path)"], timeout: 15) else { return nil }
        return text
    }

    /// Who last changed one zero-based line. `contents` is the editor's text, so unsaved edits are accounted for.
    public func blame(path: String, line: Int, contents: URL) async -> GitBlameLine? {
        let number = line + 1
        guard case .success(let text) = await run(
            ["blame", "--porcelain", "-L", "\(number),\(number)", "--contents", contents.path, "--", path], timeout: 15
        ) else { return nil }
        return GitBlameParser.parse(text)
    }

    /// Applies a patch to the index (`cached`) or work tree; `reverse` undoes it. Used for stage, unstage and
    /// discard of single hunks.
    public func applyPatch(_ patch: String, cached: Bool, reverse: Bool) async -> Result<Void, GitFailure> {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-\(UUID().uuidString).patch")
        do { try patch.write(to: file, atomically: true, encoding: .utf8) } catch {
            return .failure(.failed("Couldn’t write the patch: \(error.localizedDescription)"))
        }
        defer { try? FileManager.default.removeItem(at: file) }
        var arguments = ["apply", "--recount", "--whitespace=nowarn"]
        if cached { arguments.append("--cached") }
        if reverse { arguments.append("-R") }
        arguments.append(file.path)
        return await run(arguments, timeout: 30).map { _ in }
    }

    /// Resolves a conflicted file by taking one side wholesale, then stages it.
    public func resolve(path: String, takingOurs: Bool) async -> Result<Void, GitFailure> {
        let checkout = await run(["checkout", takingOurs ? "--ours" : "--theirs", "--", path], timeout: 30)
        if case .failure(let failure) = checkout { return .failure(failure) }
        return await run(["add", "--", path], timeout: 30).map { _ in }
    }

    public func isMerging() async -> Bool {
        if case .success = await run(["rev-parse", "-q", "--verify", "MERGE_HEAD"], timeout: 10) { return true }
        return false
    }

    public func abortMerge() async -> Result<Void, GitFailure> {
        await run(["merge", "--abort"], timeout: 30).map { _ in }
    }

    // MARK: - Changing

    public func stage(_ paths: [String]) async -> Result<Void, GitFailure> {
        await run(["add", "--"] + paths, timeout: 60).map { _ in }
    }

    public func stageAll() async -> Result<Void, GitFailure> {
        await run(["add", "-A"], timeout: 60).map { _ in }
    }

    public func unstage(_ paths: [String]) async -> Result<Void, GitFailure> {
        let restored = await run(["restore", "--staged", "--"] + paths, timeout: 60)
        if case .success = restored { return .success(()) }
        // No commit yet, so there is no HEAD to restore from.
        return await run(["rm", "--cached", "-r", "-q", "--"] + paths, timeout: 60).map { _ in }
    }

    public func unstageAll() async -> Result<Void, GitFailure> {
        let restored = await run(["restore", "--staged", "."], timeout: 60)
        if case .success = restored { return .success(()) }
        return await run(["rm", "--cached", "-r", "-q", "."], timeout: 60).map { _ in }
    }

    /// Throws away work-tree edits of tracked files. Untracked files are the caller's business (trash them).
    public func discard(_ paths: [String]) async -> Result<Void, GitFailure> {
        await run(["restore", "--"] + paths, timeout: 60).map { _ in }
    }

    public func commit(message: String, amend: Bool = false) async -> Result<Void, GitFailure> {
        var arguments = ["commit", "-m", message]
        if amend { arguments.append("--amend") }
        return await run(arguments, timeout: 180).map { _ in }
    }

    public func fetch() async -> Result<Void, GitFailure> {
        await run(["fetch", "--prune", "--all"], timeout: 120).map { _ in }
    }

    public func pull() async -> Result<Void, GitFailure> {
        await run(["pull", "--ff-only"], timeout: 180).map { _ in }
    }

    public func push(setUpstream: Bool) async -> Result<Void, GitFailure> {
        await run(setUpstream ? ["push", "-u", "origin", "HEAD"] : ["push"], timeout: 180).map { _ in }
    }

    public func switchBranch(_ name: String) async -> Result<Void, GitFailure> {
        await run(["switch", name], timeout: 60).map { _ in }
    }

    public func createBranch(_ name: String) async -> Result<Void, GitFailure> {
        await run(["switch", "-c", name], timeout: 30).map { _ in }
    }

    public func stashPush() async -> Result<Void, GitFailure> {
        await run(["stash", "push", "--include-untracked"], timeout: 60).map { _ in }
    }

    public func stashPop(_ ref: String) async -> Result<Void, GitFailure> {
        await run(["stash", "pop", ref], timeout: 60).map { _ in }
    }

    // MARK: - GitHub (through the `gh` CLI)

    public enum GitHubData: Sendable {
        case unavailable(String)
        case loaded(pullRequests: [GitHubPullRequest], issues: [GitHubIssue])
    }

    public func gitHubData() async -> GitHubData {
        guard let gh else { return .unavailable("Install the GitHub CLI (brew install gh) to see pull requests and issues here.") }
        async let pulls = ghRun(gh, ["pr", "list", "--state", "open", "--limit", "20", "--json", "number,title,url,isDraft,headRefName,author"])
        async let issues = ghRun(gh, ["issue", "list", "--state", "open", "--limit", "20", "--json", "number,title,url"])
        let (pullResult, issueResult) = await (pulls, issues)
        switch pullResult {
        case .failure(let failure):
            let text = failure.message
            if text.contains("gh auth login") || text.contains("authentication") || text.contains("not logged") {
                return .unavailable("Sign in to GitHub with `gh auth login` in the terminal to see pull requests and issues.")
            }
            return .unavailable(text.isEmpty ? "GitHub CLI could not read this repository." : text)
        case .success(let pullText):
            let decoder = JSONDecoder()
            let pulls = (try? decoder.decode([GitHubPullRequest].self, from: Data(pullText.utf8))) ?? []
            var found: [GitHubIssue] = []
            if case .success(let issueText) = issueResult {
                found = (try? decoder.decode([GitHubIssue].self, from: Data(issueText.utf8))) ?? []
            }
            return .loaded(pullRequests: pulls, issues: found)
        }
    }

    // MARK: - Plumbing

    private func ghRun(_ executable: URL, _ arguments: [String]) async -> Result<String, GitFailure> {
        Self.outcome(await ProcessRunner.run(executable, arguments: arguments, directory: root, environment: environment, timeout: 30))
            .flatMap { .success($0.output) }
    }

    private func run(_ arguments: [String], timeout: TimeInterval) async -> Result<String, GitFailure> {
        let result = await ProcessRunner.run(git, arguments: arguments, directory: root, environment: environment, timeout: timeout)
        return Self.outcome(result).flatMap { .success($0.output) }
    }

    private static func outcome(_ result: ProcessResult?) -> Result<ProcessResult, GitFailure> {
        guard let result else { return .failure(.gitNotInstalled) }
        if result.timedOut { return .failure(.failed("The command took too long and was stopped.")) }
        guard result.status == 0 else {
            let text = (result.error.isEmpty ? result.output : result.error).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(.failed(text.isEmpty ? "git exited with status \(result.status)." : text))
        }
        return .success(result)
    }
}
