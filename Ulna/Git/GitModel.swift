import AppKit
import Observation
import UlnaCore

/// Git and GitHub state for one window's folder. All git work runs off the main thread in `GitClient`;
/// this class only holds results and serialises refreshes and operations.
@MainActor
@Observable
final class GitModel {
    enum Availability: Equatable {
        case noFolder, loading, noGit, notRepository, ready
    }

    enum GitHubState {
        case idle, loading
        case unavailable(String)
        case loaded(pullRequests: [GitHubPullRequest], issues: [GitHubIssue])
    }

    private(set) var availability = Availability.noFolder
    private(set) var status = GitStatus()
    private(set) var commits: [GitCommit] = []
    private(set) var branches: [GitBranch] = []
    private(set) var stashes: [GitStash] = []
    private(set) var repo: GitHubRepo?
    private(set) var github = GitHubState.idle
    /// Label of the running operation ("Pushing…"), `nil` when idle.
    private(set) var busy: String?
    /// Bumped after every refresh, so views showing diffs reload even when the status list looks the same.
    private(set) var revision = 0
    /// A merge is in progress (there is a `MERGE_HEAD`).
    private(set) var merging = false
    var commitMessage = ""
    /// Called with a message when an operation fails.
    @ObservationIgnored var onError: ((String) -> Void)?

    @ObservationIgnored private var client: GitClient?
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var needsRerun = false
    @ObservationIgnored private var generation = 0

    var repoRoot: URL? { client?.root }
    var changeCount: Int { status.changes.count }
    var hasUpstream: Bool { status.upstream != nil }

    // MARK: - Lifecycle

    func setFolder(_ url: URL?) {
        generation += 1
        folder = url
        client = nil
        status = GitStatus()
        commits = []
        branches = []
        stashes = []
        repo = nil
        github = .idle
        commitMessage = ""
        guard let url else { availability = .noFolder; return }
        availability = .loading
        let token = generation
        Task {
            let discovery = await GitClient.discover(folder: url)
            guard token == generation else { return }
            switch discovery {
            case .noGit: availability = .noGit
            case .notARepository: availability = .notRepository
            case .ready(let found):
                client = found
                availability = .ready
                await refresh(includeGitHub: true)
            }
        }
    }

    func initializeRepository() {
        guard let folder, busy == nil else { return }
        busy = "Initializing…"
        Task {
            let result = await GitClient.initialize(folder: folder)
            busy = nil
            if case .failure(let failure) = result { onError?(failure.message) }
            setFolder(folder)
        }
    }

    /// Reloads status, history, branches and stashes. Coalesces overlapping requests into one re-run.
    func refresh(includeGitHub: Bool = false) async {
        guard let client else { return }
        if isRefreshing {
            needsRerun = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        let token = generation
        repeat {
            needsRerun = false
            async let statusResult = client.status()
            async let logResult = client.log()
            async let branchResult = client.branches()
            async let stashResult = client.stashes()
            async let remote = client.remoteURL()
            let (newStatus, newLog, newBranches, newStashes, remoteURL) =
                await (statusResult, logResult, branchResult, stashResult, remote)
            guard token == generation else { return }
            // `revision` drives gutter markers and open diffs, so it only moves when git's state really changed.
            var changed = false
            if case .success(let value) = newStatus, value != status { status = value; changed = true }
            if newLog != commits { commits = newLog; changed = true }
            if newBranches != branches { branches = newBranches; changed = true }
            if newStashes != stashes { stashes = newStashes; changed = true }
            let newRepo = remoteURL.flatMap { GitHubRepo.parse(remoteURL: $0) }
            if newRepo != repo { repo = newRepo; changed = true }
            let isMerging = await client.isMerging()
            if isMerging != merging { merging = isMerging; changed = true }
            if changed { revision += 1 }
        } while needsRerun
        if includeGitHub { await refreshGitHub() }
    }

    func refreshGitHub() async {
        guard let client, repo != nil else { github = .idle; return }
        if case .loaded = github {} else { github = .loading }
        let token = generation
        let data = await client.gitHubData()
        guard token == generation else { return }
        switch data {
        case .unavailable(let message): github = .unavailable(message)
        case .loaded(let pulls, let issues): github = .loaded(pullRequests: pulls, issues: issues)
        }
    }

    // MARK: - Operations

    func stage(_ changes: [GitChange]) { run("Staging…") { await $0.stage(changes.map(\.path)) } }
    func stageAll() { run("Staging…") { await $0.stageAll() } }
    func unstage(_ changes: [GitChange]) { run("Unstaging…") { await $0.unstage(changes.map(\.path)) } }
    func unstageAll() { run("Unstaging…") { await $0.unstageAll() } }

    /// Discards work-tree edits. Tracked files are restored from the index, untracked files go to the Trash.
    func discard(_ changes: [GitChange]) {
        guard let root = repoRoot else { return }
        let untracked = changes.filter(\.isUntracked)
        let tracked = changes.filter { !$0.isUntracked }
        for change in untracked {
            let url = root.appendingPathComponent(change.path)
            do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } catch {
                onError?("Could not move “\(change.path)” to the Trash: \(error.localizedDescription)")
            }
        }
        if tracked.isEmpty {
            Task { await refresh() }
        } else {
            run("Discarding…") { await $0.discard(tracked.map(\.path)) }
        }
    }

    func commit() {
        let message = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, !status.staged.isEmpty else { return }
        run("Committing…", onSuccess: { self.commitMessage = "" }) { await $0.commit(message: message) }
    }

    func fetch() { run("Fetching…", includeGitHub: true) { await $0.fetch() } }
    func pull() { run("Pulling…", includeGitHub: true) { await $0.pull() } }
    func push() {
        let setUpstream = !hasUpstream
        run("Pushing…", includeGitHub: true) { await $0.push(setUpstream: setUpstream) }
    }
    func switchBranch(_ name: String) { run("Switching…", includeGitHub: true) { await $0.switchBranch(name) } }
    func createBranch(_ name: String) { run("Creating branch…", includeGitHub: true) { await $0.createBranch(name) } }
    func stash() { run("Stashing…") { await $0.stashPush() } }
    func popStash(_ stash: GitStash) { run("Applying stash…") { await $0.stashPop(stash.ref) } }

    // MARK: - Diffs and merges

    /// The path of a file relative to the repository root, `nil` when it lies outside.
    func relativePath(of url: URL) -> String? {
        guard let root = repoRoot?.resolvingSymlinksInPath().path else { return nil }
        let path = url.resolvingSymlinksInPath().path
        guard path.hasPrefix(root + "/") else { return nil }
        return String(path.dropFirst(root.count + 1))
    }

    /// The diff to show for a change. Untracked files are shown as entirely added.
    func diff(path: String, staged: Bool) async -> Result<FileDiff, GitFailure> {
        guard let client else { return .failure(.failed("No repository.")) }
        let untracked = status.changes.first { $0.path == path }?.isUntracked == true
        if untracked && !staged {
            let url = client.root.appendingPathComponent(path)
            guard let data = try? Data(contentsOf: url) else { return .failure(.failed("Couldn’t read the file.")) }
            guard let text = String(data: data, encoding: .utf8) else {
                return .success(UnifiedDiffParser.parse("Binary files /dev/null and b/\(path) differ\n"))
            }
            return .success(FileDiff.allAdded(text, path: path))
        }
        return await client.diff(path: path, staged: staged)
    }

    /// The committed text for the editor gutter. `nil` when the file isn't in HEAD.
    func committedText(of url: URL) async -> String? {
        guard let client, let path = relativePath(of: url) else { return nil }
        return await client.headContent(path: path)
    }

    /// Who last changed a zero-based line, judged against the editor's text (unsaved edits count as uncommitted).
    /// nil for untracked files and files outside the repository.
    func blame(_ url: URL, line: Int, text: String) async -> GitBlameLine? {
        guard let client, let path = relativePath(of: url), !isNewFile(url), text.utf16.count < 4_000_000 else { return nil }
        let buffer = FileManager.default.temporaryDirectory.appendingPathComponent("UlnaBlame-\(UUID().uuidString)")
        guard (try? text.write(to: buffer, atomically: false, encoding: .utf8)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: buffer) }
        return await client.blame(path: path, line: line, contents: buffer)
    }

    /// Whether git considers the file new (so every line counts as added).
    func isNewFile(_ url: URL) -> Bool {
        guard let path = relativePath(of: url), let change = status.changes.first(where: { $0.path == path }) else { return false }
        return change.isUntracked || change.index == .added
    }

    enum HunkAction { case stage, unstage, discard }

    func apply(_ hunk: DiffHunk, of diff: FileDiff, action: HunkAction) {
        let patch = diff.patch(for: hunk)
        switch action {
        case .stage: run("Staging…") { await $0.applyPatch(patch, cached: true, reverse: false) }
        case .unstage: run("Unstaging…") { await $0.applyPatch(patch, cached: true, reverse: true) }
        case .discard: run("Discarding…") { await $0.applyPatch(patch, cached: false, reverse: true) }
        }
    }

    /// Settles a conflicted file by taking one side whole, and stages it.
    func resolve(_ change: GitChange, takingOurs: Bool) {
        run(takingOurs ? "Keeping ours…" : "Keeping theirs…") { await $0.resolve(path: change.path, takingOurs: takingOurs) }
    }

    func abortMerge() { run("Aborting merge…") { await $0.abortMerge() } }

    func openOnGitHub(_ path: String = "") {
        guard var url = repo?.webURL else { return }
        if !path.isEmpty { url.append(path: path) }
        NSWorkspace.shared.open(url)
    }

    func open(urlString: String) {
        if let url = URL(string: urlString), url.scheme == "https" { NSWorkspace.shared.open(url) }
    }

    private func run(
        _ label: String, includeGitHub: Bool = false, onSuccess: (@MainActor () -> Void)? = nil,
        _ work: @escaping @Sendable (GitClient) async -> Result<Void, GitFailure>
    ) {
        guard let client, busy == nil else { return }
        busy = label
        let token = generation
        Task {
            let result = await work(client)
            guard token == generation else { return }
            busy = nil
            switch result {
            case .success: onSuccess?()
            case .failure(let failure): onError?(failure.message)
            }
            await refresh(includeGitHub: includeGitHub)
        }
    }
}
