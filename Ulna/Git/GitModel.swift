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
            if case .success(let value) = newStatus, value != status { status = value }
            if newLog != commits { commits = newLog }
            if newBranches != branches { branches = newBranches }
            if newStashes != stashes { stashes = newStashes }
            let newRepo = remoteURL.flatMap { GitHubRepo.parse(remoteURL: $0) }
            if newRepo != repo { repo = newRepo }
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
